USE [msdb];
GO

/*
    ============================================================================
    SQL Agent Job Template – Phase 1 RunID Framework
    ============================================================================

    Update these values before running:

    1.  @ScriptRoot    – full path to the deployed Phase1_RunID_Framework folder.
    2.  @PatchBatchId  – identifies the patch window, e.g. MAY2026-PROD-WAVE1.
    3.  @JobOwner      – replace with a dedicated low-privilege SQL login
                         (NOT sa).  Create the login first if it does not exist:

        CREATE LOGIN [svc_patchvalidation] WITH PASSWORD = '<strong_password>';
        USE [AdminDB];
        CREATE USER  [svc_patchvalidation] FOR LOGIN [svc_patchvalidation];
        GRANT EXECUTE ON SCHEMA::dbo TO [svc_patchvalidation];

    4.  @MailProfile / @Recipients – set to your environment values.

    This script creates two disabled jobs:
        SQL_health_checks_PRE_RunID
        SQL_health_checks_POST_RunID

    Enable and schedule them once tested.
    ============================================================================
*/

DECLARE
    @ScriptRoot    nvarchar(4000) = N'E:\OS_Patching_Validation\Phase1_RunID_Framework',
    @PatchBatchId  nvarchar(100)  = N'MAY2026-PROD-WAVE1',
    @JobOwner      sysname        = N'svc_patchvalidation',   -- NOT sa
    @ReturnCode    int            = 0,
    @jobId         binary(16),
    @preCommand    nvarchar(max),
    @postCommand   nvarchar(max),
    @reportCommand nvarchar(max);

SET @preCommand = N'PowerShell.exe -NoProfile -ExecutionPolicy Bypass'
    + N' -File "' + @ScriptRoot + N'\Scripts\Invoke-Validation.ps1"'
    + N' -Stage PRE'
    + N' -PatchBatchId "' + @PatchBatchId + N'"'
    + N' -ConfigPath "'  + @ScriptRoot + N'\settings.json"';

SET @postCommand = N'PowerShell.exe -NoProfile -ExecutionPolicy Bypass'
    + N' -File "' + @ScriptRoot + N'\Scripts\Invoke-Validation.ps1"'
    + N' -Stage POST'
    + N' -PatchBatchId "' + @PatchBatchId + N'"'
    + N' -ConfigPath "'  + @ScriptRoot + N'\settings.json"';

SET @reportCommand = N'
EXEC AdminDB.dbo.usp_PatchValidation_SummaryMail_RunID
    @PatchBatchId = ''' + @PatchBatchId + N''',
    @SendMail     = 1,
    @MailProfile  = ''Production Database Mail'',
    @Recipients   = ''dba-team@company.com'';';

-- ── Job category ──────────────────────────────────────────────────────────────
IF NOT EXISTS (
    SELECT 1 FROM msdb.dbo.syscategories
    WHERE name = N'DBA Validation' AND category_class = 1
)
BEGIN
    EXEC @ReturnCode = msdb.dbo.sp_add_category
        @class = N'JOB',
        @type  = N'LOCAL',
        @name  = N'DBA Validation';
END;

-- ── PRE job ───────────────────────────────────────────────────────────────────
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'SQL_health_checks_PRE_RunID')
BEGIN
    EXEC msdb.dbo.sp_delete_job @job_name = N'SQL_health_checks_PRE_RunID', @delete_unused_schedule = 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_job
    @job_name        = N'SQL_health_checks_PRE_RunID',
    @enabled         = 0,
    @description     = N'Run SQL patch PRE validation using RunID framework.',
    @category_name   = N'DBA Validation',
    @owner_login_name= @JobOwner,
    @job_id          = @jobId OUTPUT;

EXEC @ReturnCode = msdb.dbo.sp_add_jobstep
    @job_id          = @jobId,
    @step_name       = N'Run PRE validation',
    @subsystem       = N'CmdExec',
    @command         = @preCommand,
    @on_success_action = 1,   -- quit with success
    @on_fail_action    = 2;   -- quit with failure

EXEC @ReturnCode = msdb.dbo.sp_add_jobserver
    @job_id     = @jobId,
    @server_name= N'(local)';

SET @jobId = NULL;

-- ── POST job ──────────────────────────────────────────────────────────────────
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'SQL_health_checks_POST_RunID')
BEGIN
    EXEC msdb.dbo.sp_delete_job @job_name = N'SQL_health_checks_POST_RunID', @delete_unused_schedule = 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_job
    @job_name        = N'SQL_health_checks_POST_RunID',
    @enabled         = 0,
    @description     = N'Run SQL patch POST validation and send comparison report.',
    @category_name   = N'DBA Validation',
    @owner_login_name= @JobOwner,
    @job_id          = @jobId OUTPUT;

EXEC @ReturnCode = msdb.dbo.sp_add_jobstep
    @job_id          = @jobId,
    @step_name       = N'Run POST validation',
    @subsystem       = N'CmdExec',
    @command         = @postCommand,
    @on_success_action = 3,   -- go to next step
    @on_fail_action    = 2;   -- quit with failure

EXEC @ReturnCode = msdb.dbo.sp_add_jobstep
    @job_id          = @jobId,
    @step_name       = N'Send RunID patch validation report',
    @subsystem       = N'TSQL',
    @database_name   = N'AdminDB',
    @command         = @reportCommand,
    @on_success_action = 1,   -- quit with success
    @on_fail_action    = 2;   -- quit with failure

EXEC @ReturnCode = msdb.dbo.sp_add_jobserver
    @job_id     = @jobId,
    @server_name= N'(local)';
GO
