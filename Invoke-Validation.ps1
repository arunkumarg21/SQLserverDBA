<#
.SYNOPSIS
    SQL Patch Validation Framework v2.0 — Orchestrator and worker.

.DESCRIPTION
    ORCHESTRATOR MODE (default):
      Reads config, creates a ValidationRun, then for each server launches all
      configured validation types as concurrent child processes.  Each child has
      a hard timeout.  After all children for a server finish, the framework moves
      to the next server.  On completion the run is marked SUCCESS or
      COMPLETED_WITH_WARNINGS based on the ERROR row count in AdminDB.

    WORKER MODE (-Worker):
      Runs a single validation type for a single server and writes results
      directly to AdminDB.  Called by the orchestrator child-process launcher.

.NOTES
    v2.0 changes
    ────────────
    • Type-parallel child processes per server — all 14 types start concurrently
      for each server; wall-clock time per server ≈ slowest single check.
    • Deadlock-safe stdout/stderr: ReadToEndAsync() drains pipes before WaitForExit.
    • All data-finding statuses changed to WARN (never FAIL) — advisory only.
    • Get-WimObject → Get-CimInstance everywhere (WinRM, PS 6+ safe).
    • Get-HotFix → Get-CimInstance Win32_QuickFixEngineering.
    • WindowsServices: single CimInstance call instead of one per service.
    • AG validation: single combined query (3 round-trips → 1).
    • LogShipping: checks PRIMARY monitor table as well as secondary.
    • xp_readerrorlog: time-scoped scan + compressed LIKE patterns.
    • Get-WinEvent: "no events found" caught gracefully (no spurious retries).
    • Complete-ValidationRun: queries ERROR count post-run for correct status.
    • Invoke-ProductionPreflight: settings.fast.json no longer mutated.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('PRE','POST')]
    [string]$Stage,

    [Parameter(Mandatory)]
    [string]$PatchBatchId,

    [string]$ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath '..\settings.json'),

    [int]$RunId,

    [string[]]$ValidationTypes,

    [string]$ServerName,   # worker mode: single server

    [switch]$Worker,        # run as child worker process

    [switch]$DisableIsolation,

    [int]$ValidationTimeoutSeconds = 0
)

$ErrorActionPreference = 'Stop'

$moduleRoot = Join-Path -Path $PSScriptRoot -ChildPath '..\Modules'
Import-Module (Join-Path -Path $moduleRoot -ChildPath 'Logging.psm1') -Force
Import-Module (Join-Path -Path $moduleRoot -ChildPath 'Common.psm1')  -Force

if (-not (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue)) {
    Import-Module SqlServer -ErrorAction Stop
}

# ─────────────────────────────────────────────────────────────────────────────
# Child-process launcher (orchestrator only)
# ─────────────────────────────────────────────────────────────────────────────

function Start-IsolatedValidation {
    param(
        [int]$CurrentRunId,
        [string]$CurrentServerName,
        [string]$CurrentValidationType,
        [int]$TimeoutSec
    )

    $exe = Join-Path $PSHOME 'powershell.exe'
    if (-not (Test-Path $exe -PathType Leaf)) { $exe = 'PowerShell.exe' }

    $q = { param($v) '"' + ($v -replace '"', '\"') + '"' }

    $args = '-NoProfile -ExecutionPolicy Bypass -File {0} -Stage {1} -PatchBatchId {2} -ConfigPath {3} -RunId {4} -ServerName {5} -ValidationTypes {6} -Worker -ValidationTimeoutSeconds {7}' -f `
        (& $q $PSCommandPath), $Stage, (& $q $PatchBatchId), (& $q $ConfigPath),
        $CurrentRunId, (& $q $CurrentServerName), (& $q $CurrentValidationType), $TimeoutSec

    $si = New-Object System.Diagnostics.ProcessStartInfo
    $si.FileName               = $exe
    $si.Arguments              = $args
    $si.UseShellExecute        = $false
    $si.RedirectStandardOutput = $true
    $si.RedirectStandardError  = $true
    $si.CreateNoWindow         = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $si
    [void]$proc.Start()

    # ReadToEndAsync drains the pipe on background threads — prevents deadlock
    # even if the child writes large amounts of output.
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask  = $proc.StandardError.ReadToEndAsync()

    return @{
        Process        = $proc
        ServerName     = $CurrentServerName
        ValidationType = $CurrentValidationType
        TimeoutSec     = $TimeoutSec
        StartedAt      = [datetime]::UtcNow
        StdoutTask     = $stdoutTask
        StderrTask      = $stderrTask
    }
}

function Wait-IsolatedValidation {
    param($Job, $Config, [int]$CurrentRunId)

    $proc   = $Job.Process
    $server = $Job.ServerName
    $vtype  = $Job.ValidationType

    $exited = $proc.WaitForExit($Job.TimeoutSec * 1000)
    if ($exited) { $proc.WaitForExit() }  # flush async reads

    $stdout = try { $Job.StdoutTask.Result } catch { '' }
    $stderr  = try { $Job.StderrTask.Result  } catch { '' }

    if (-not $exited) {
        try { $proc.Kill() } catch { }
        Write-ValidationLog -Level ERROR -Message "Timed out after $($Job.TimeoutSec)s — process killed." `
            -ServerName $server -ValidationType $vtype
        Write-ValidationResult -Config $Config -RunId $CurrentRunId `
            -ServerName $server -ValidationType $vtype `
            -ResultName 'ValidationTimeout' -ResultKey "$vtype|ValidationTimeout" `
            -ExpectedValue "Complete within $($Job.TimeoutSec) seconds" `
            -ActualValue   'Timed out — process terminated' `
            -ValidationStatus 'ERROR' `
            -Details @{ TimeoutSeconds = $Job.TimeoutSec; ElapsedUTC = [datetime]::UtcNow }
        return
    }

    if ($stdout) {
        Write-ValidationLog -Level DEBUG -Message $stdout.Trim() -ServerName $server -ValidationType $vtype
    }

    if ($proc.ExitCode -ne 0) {
        $errText = if ($stderr.Trim()) { $stderr.Trim() } else { "Child exit code $($proc.ExitCode)" }
        Write-ValidationLog -Level ERROR -Message $errText -ServerName $server -ValidationType $vtype
        Write-ValidationResult -Config $Config -RunId $CurrentRunId `
            -ServerName $server -ValidationType $vtype `
            -ResultName 'ValidationProcessFailure' -ResultKey "$vtype|ValidationProcessFailure" `
            -ExpectedValue 'Exit code 0' -ActualValue $errText `
            -ValidationStatus 'ERROR' `
            -Details @{ ExitCode = $proc.ExitCode; Stderr = $stderr }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
# Validation functions (worker mode)
# Policy: data-finding statuses are WARN only — framework is advisory.
# ERROR is reserved for collector infrastructure failures (cannot connect, etc.)
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-ServerStatusValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $online = Test-Connection -ComputerName $ServerName -BufferSize 32 -Count 1 -Quiet -ErrorAction SilentlyContinue
    $actual = if ($online) { 'Online'  } else { 'Offline' }
    $status = if ($online) { 'PASS' } else { 'WARN' }   # WARN not FAIL — advisory only

    Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
        -ValidationType 'ServerStatus' -ResultName 'PingStatus' -ResultKey 'ServerStatus|PingStatus' `
        -ExpectedValue 'Online' -ActualValue $actual -ValidationStatus $status `
        -Details @{ ComputerName = $ServerName; Check = 'ICMP ping' }
}

function Invoke-SQLServicesValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    # Single CimInstance call (WinRM) — targeted WQL filter replaces Get-WmiObject + Where-Object
    $filter   = "Name LIKE 'MSSQL%' OR Name LIKE 'SQLAGENT%' OR Name = 'SQLSERVERAGENT' OR Name = 'SQLBrowser' OR Name LIKE 'MSSQLFDLauncher%'"
    $services = Get-CimInstance -ClassName Win32_Service -ComputerName $ServerName -Filter $filter -ErrorAction Stop

    foreach ($svc in $services) {
        $expected = if ($svc.StartMode -eq 'Disabled') { 'Stopped' } else { 'Running' }
        $status   = if ($svc.StartMode -eq 'Disabled' -or $svc.State -eq 'Running') { 'PASS' } else { 'WARN' }
        $key      = 'SQLServices|{0}' -f $svc.Name

        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'SQLServices' -ResultName $svc.Name -ResultKey $key `
            -ExpectedValue $expected -ActualValue $svc.State -ValidationStatus $status `
            -Details @{ Name = $svc.Name; StartMode = $svc.StartMode; State = $svc.State }
    }
}

function Invoke-DatabaseStatusValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $query = 'SELECT @@SERVERNAME AS ServerName, name AS DatabaseName, state_desc AS Status FROM sys.databases;'
    $rows  = Invoke-TargetQuery -ServerInstance $ServerName -Query $query `
                 -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                 -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                 -TrustServerCertificate $Config.TrustServerCertificate

    foreach ($row in $rows) {
        $status = if ($row.Status -eq 'ONLINE') { 'PASS' } else { 'WARN' }
        $key    = 'DatabaseStatus|{0}' -f $row.DatabaseName

        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'DatabaseStatus' -ResultName $row.DatabaseName -ResultKey $key `
            -ExpectedValue 'ONLINE' -ActualValue $row.Status -ValidationStatus $status `
            -Details @{ DatabaseName = $row.DatabaseName; State = $row.Status }
    }
}

function Invoke-FailedAgentJobsValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $lookback = if ($Config.AgentJobFailureLookbackMinutes) { [int]$Config.AgentJobFailureLookbackMinutes } else { 30 }
    $query = @"
DECLARE @Since datetime = DATEADD(MINUTE, -$lookback, GETDATE());
WITH JobHistory AS
(
    SELECT j.name AS JobName,
           msdb.dbo.agent_datetime(h.run_date, h.run_time) AS RunDateTime,
           h.run_status, h.message
    FROM msdb.dbo.sysjobhistory h
    INNER JOIN msdb.dbo.sysjobs j ON j.job_id = h.job_id
    WHERE h.step_id = 0
      AND h.run_status = 0
      AND msdb.dbo.agent_datetime(h.run_date, h.run_time) >= @Since
)
SELECT @@SERVERNAME AS ServerName, JobName, RunDateTime, message
FROM JobHistory ORDER BY RunDateTime DESC;
"@

    $rows = Invoke-TargetQuery -ServerInstance $ServerName -DatabaseName 'msdb' -Query $query `
                -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                -TrustServerCertificate $Config.TrustServerCertificate

    if (-not $rows) {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'FailedAgentJobs' -ResultName 'Last30Minutes' `
            -ResultKey 'FailedAgentJobs|Last30Minutes' `
            -ExpectedValue '0 failed jobs' -ActualValue '0 failed jobs' -ValidationStatus 'PASS' `
            -Details @{ LookbackMinutes = $lookback }
        return
    }

    foreach ($row in $rows) {
        $key = 'FailedAgentJobs|{0}|{1:yyyyMMddHHmmss}' -f $row.JobName, $row.RunDateTime
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'FailedAgentJobs' -ResultName $row.JobName -ResultKey $key `
            -ExpectedValue 'No failed jobs' -ActualValue $row.message -ValidationStatus 'WARN' `
            -Details $row
    }
}

function Invoke-MirroringStatusValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $query = @"
SELECT @@SERVERNAME AS ServerName, d.name AS DatabaseName,
    ISNULL(dm.mirroring_state_desc,       'NOT_MIRRORED') AS mirroring_state_desc,
    ISNULL(dm.mirroring_role_desc,        'NOT_MIRRORED') AS mirroring_role_desc,
    ISNULL(dm.mirroring_partner_instance, '')              AS mirroring_partner_instance
FROM sys.databases d
LEFT JOIN sys.database_mirroring dm ON d.database_id = dm.database_id
WHERE dm.mirroring_guid IS NOT NULL;
"@

    $rows = Invoke-TargetQuery -ServerInstance $ServerName -Query $query `
                -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                -TrustServerCertificate $Config.TrustServerCertificate

    if (-not $rows) {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'MirroringStatus' -ResultName 'MirroringNotConfigured' `
            -ResultKey 'MirroringStatus|NotConfigured' `
            -ExpectedValue 'Optional feature' -ActualValue 'No mirrored databases found' `
            -ValidationStatus 'INFO' -Details @{ FeatureConfigured = $false }
        return
    }

    foreach ($row in $rows) {
        $status = if ($row.mirroring_state_desc -eq 'SYNCHRONIZED') { 'PASS' } else { 'WARN' }
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'MirroringStatus' -ResultName $row.DatabaseName `
            -ResultKey ('MirroringStatus|{0}' -f $row.DatabaseName) `
            -ExpectedValue 'SYNCHRONIZED' -ActualValue $row.mirroring_state_desc `
            -ValidationStatus $status `
            -Details @{
                DatabaseName    = $row.DatabaseName
                MirroringState  = $row.mirroring_state_desc
                MirroringRole   = $row.mirroring_role_desc
                PartnerInstance = $row.mirroring_partner_instance
            }
    }
}

function Invoke-LogShippingStatusValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    # v2.0: checks BOTH primary and secondary monitor tables.
    # Invoke-Sqlcmd returns rows from both IF blocks as a flat array.
    $query = @"
IF OBJECT_ID('msdb.dbo.log_shipping_monitor_primary') IS NOT NULL
BEGIN
    SELECT 'PRIMARY' AS LSRole, @@SERVERNAME AS ServerName,
        primary_server, primary_database,
        last_backup_date  AS LastActivityDate,
        last_backup_file  AS LastFile,
        monitor_server,
        backup_source_directory AS ActivityDirectory
    FROM msdb.dbo.log_shipping_monitor_primary;
END

IF OBJECT_ID('msdb.dbo.log_shipping_monitor_secondary') IS NOT NULL
BEGIN
    SELECT 'SECONDARY' AS LSRole, @@SERVERNAME AS ServerName,
        primary_server, primary_database,
        last_restored_date           AS LastActivityDate,
        last_restored_file           AS LastFile,
        monitor_server,
        backup_destination_directory AS ActivityDirectory
    FROM msdb.dbo.log_shipping_monitor_secondary;
END
"@

    $rows = Invoke-TargetQuery -ServerInstance $ServerName -DatabaseName 'msdb' -Query $query `
                -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                -TrustServerCertificate $Config.TrustServerCertificate

    if (-not $rows) {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'LogShippingStatus' -ResultName 'LogShippingNotConfigured' `
            -ResultKey 'LogShippingStatus|NotConfigured' `
            -ExpectedValue 'Optional feature' -ActualValue 'No log shipping configuration found' `
            -ValidationStatus 'INFO' -Details @{ FeatureConfigured = $false }
        return
    }

    foreach ($row in $rows) {
        $key = 'LogShippingStatus|{0}|{1}|{2}' -f $row.LSRole, $row.primary_server, $row.primary_database
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'LogShippingStatus' -ResultName $row.primary_database -ResultKey $key `
            -ExpectedValue 'No POST deviation from PRE' `
            -ActualValue   ('Role={0}; LastActivity={1}' -f $row.LSRole, $row.LastActivityDate) `
            -ValidationStatus 'INFO' -Details $row
    }
}

function Invoke-ReplicationJobsValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $query = @"
SELECT @@SERVERNAME AS ServerName, j.name AS JobName,
    ISNULL(c.name,'') AS CategoryName,
    CASE
        WHEN ja.start_execution_date IS NOT NULL AND ja.stop_execution_date IS NULL THEN 'Running'
        WHEN h.run_status = 0 THEN 'Failed'
        WHEN h.run_status = 1 THEN 'Succeeded'
        WHEN h.run_status = 3 THEN 'Cancelled'
        ELSE 'Unknown'
    END AS JobState,
    msdb.dbo.agent_datetime(h.run_date, h.run_time) AS LastRunTime,
    h.message AS LastRunMessage
FROM msdb.dbo.sysjobs j
LEFT JOIN msdb.dbo.syscategories c ON c.category_id = j.category_id
LEFT JOIN msdb.dbo.sysjobactivity ja
    ON  ja.job_id = j.job_id
    AND ja.session_id = (SELECT MAX(session_id) FROM msdb.dbo.syssessions)
OUTER APPLY (
    SELECT TOP (1) h.* FROM msdb.dbo.sysjobhistory h
    WHERE h.job_id = j.job_id AND h.step_id = 0
    ORDER BY h.instance_id DESC
) h
WHERE c.name LIKE 'REPL%' OR j.name LIKE 'REPL-%'
   OR j.name LIKE '%Log Reader Agent%'
   OR j.name LIKE '%Distribution Agent%'
   OR j.name LIKE '%Snapshot Agent%'
   OR j.name LIKE '%Merge Agent%';
"@

    $rows = Invoke-TargetQuery -ServerInstance $ServerName -DatabaseName 'msdb' -Query $query `
                -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                -TrustServerCertificate $Config.TrustServerCertificate

    if (-not $rows) {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'ReplicationJobs' -ResultName 'ReplicationJobs' `
            -ResultKey 'ReplicationJobs|NoneFound' `
            -ExpectedValue 'No failed replication jobs' -ActualValue 'No replication jobs found' `
            -ValidationStatus 'INFO' -Details @{ ServerName = $ServerName }
        return
    }

    foreach ($row in $rows) {
        $status = if ($row.JobState -eq 'Failed') { 'WARN' } else { 'PASS' }  # WARN not FAIL
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'ReplicationJobs' -ResultName $row.JobName `
            -ResultKey ('ReplicationJobs|{0}' -f $row.JobName) `
            -ExpectedValue 'Not Failed' -ActualValue $row.JobState -ValidationStatus $status `
            -Details $row
    }
}

function Invoke-AvailabilityGroupStatusValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    # v2.0: single combined query — reduces 3 round-trips to 1.
    $combinedQuery = @"
IF SERVERPROPERTY('IsHadrEnabled') = 1
BEGIN
    SELECT 'ROLE' AS QueryType, @@SERVERNAME AS ServerName,
        AGC.name AS AG_Name,
        ISNULL(l.dns_name, @@SERVERNAME) + ':' + CAST(ISNULL(l.port,0) AS varchar(8)) AS Listener,
        ISNULL(lip.state_desc,'') AS ListenerState,
        ISNULL(lip.ip_address,'') AS ListenerIP,
        ARS.role_desc AS RoleDesc,
        RCS.replica_server_name AS ReplicaServerName,
        NULL AS DatabaseName, NULL AS SynchronizationState,
        NULL AS SynchronizationHealth, NULL AS DatabaseState, NULL AS IsFailoverReady
    FROM sys.availability_groups_cluster AGC
    INNER JOIN sys.dm_hadr_availability_replica_cluster_states RCS ON RCS.group_id = AGC.group_id
    INNER JOIN sys.dm_hadr_availability_replica_states ARS ON ARS.replica_id = RCS.replica_id
    LEFT  JOIN sys.availability_group_listeners l ON l.group_id = ARS.group_id
    LEFT  JOIN sys.availability_group_listener_ip_addresses lip ON lip.listener_id = l.listener_id
    WHERE RCS.replica_server_name = CONVERT(sysname, SERVERPROPERTY('ServerName'))

    UNION ALL

    SELECT 'SYNC' AS QueryType, @@SERVERNAME AS ServerName,
        ag.name AS AG_Name, NULL, NULL, NULL,
        ars.role_desc AS RoleDesc, NULL,
        DB_NAME(drs.database_id) AS DatabaseName,
        drs.synchronization_state_desc  AS SynchronizationState,
        drs.synchronization_health_desc AS SynchronizationHealth,
        drs.database_state_desc         AS DatabaseState,
        CAST(drs.is_failover_ready AS varchar(5)) AS IsFailoverReady
    FROM sys.dm_hadr_database_replica_states drs
    INNER JOIN sys.availability_groups ag ON ag.group_id = drs.group_id
    INNER JOIN sys.dm_hadr_availability_replica_states ars
        ON ars.replica_id = drs.replica_id AND ars.group_id = drs.group_id
    WHERE drs.is_local = 1;
END
"@

    $allRows = Invoke-TargetQuery -ServerInstance $ServerName -Query $combinedQuery `
                   -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                   -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                   -TrustServerCertificate $Config.TrustServerCertificate

    if (-not $allRows) {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'AvailabilityGroupStatus' -ResultName 'AGNotConfigured' `
            -ResultKey 'AvailabilityGroupStatus|NotConfigured' `
            -ExpectedValue 'Optional feature' `
            -ActualValue   'HADR not enabled or no local AG replica' `
            -ValidationStatus 'INFO' -Details @{ ServerName = $ServerName }
        return
    }

    $roleRows = @($allRows | Where-Object { $_.QueryType -eq 'ROLE' })
    $syncRows  = @($allRows | Where-Object { $_.QueryType -eq 'SYNC' })

    foreach ($row in $roleRows) {
        $key = 'AvailabilityGroupStatus|Role|{0}|{1}' -f $row.AG_Name, $row.Listener
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'AvailabilityGroupStatus' -ResultName ('Role|{0}' -f $row.AG_Name) -ResultKey $key `
            -ExpectedValue 'No POST deviation from PRE' -ActualValue $row.RoleDesc `
            -ValidationStatus 'INFO' -Details $row
    }

    foreach ($row in $syncRows) {
        $status = if ($row.SynchronizationHealth -eq 'HEALTHY') { 'PASS' } else { 'WARN' }
        $actual = 'Sync={0}; Health={1}; Role={2}' -f $row.SynchronizationState, $row.SynchronizationHealth, $row.RoleDesc
        $key    = 'AvailabilityGroupStatus|Sync|{0}|{1}' -f $row.AG_Name, $row.DatabaseName
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'AvailabilityGroupStatus' -ResultName ('Sync|{0}|{1}' -f $row.AG_Name, $row.DatabaseName) -ResultKey $key `
            -ExpectedValue 'HEALTHY' -ActualValue $actual -ValidationStatus $status -Details $row
    }
}

function Invoke-WindowsClusterStatusValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $clusterSvc = Get-CimInstance -ClassName Win32_Service -ComputerName $ServerName `
                      -Filter "Name='ClusSvc'" -ErrorAction Stop

    if (-not $clusterSvc -or $clusterSvc.State -ne 'Running') {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsClusterStatus' -ResultName 'ClusterNotConfigured' `
            -ResultKey 'WindowsClusterStatus|NotConfigured' `
            -ExpectedValue 'Optional feature' -ActualValue 'Cluster service not present or not running' `
            -ValidationStatus 'INFO' `
            -Details @{ FeatureConfigured = $false; ClusSvcState = if ($clusterSvc) { $clusterSvc.State } else { 'NotFound' } }
        return
    }

    try   { Import-Module FailoverClusters -ErrorAction Stop }
    catch {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsClusterStatus' -ResultName 'FailoverClustersModuleMissing' `
            -ResultKey 'WindowsClusterStatus|ModuleMissing' `
            -ExpectedValue 'FailoverClusters module available' `
            -ActualValue   'Module not available on execution host' `
            -ValidationStatus 'INFO' -Details @{ Error = $_.Exception.Message }
        return
    }

    foreach ($node in (Get-ClusterNode -Cluster $ServerName -ErrorAction Stop)) {
        $status = if ($node.State -eq 'Up') { 'PASS' } else { 'WARN' }  # WARN not FAIL
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsClusterStatus' -ResultName $node.Name `
            -ResultKey ('WindowsClusterStatus|Node|{0}' -f $node.Name) `
            -ExpectedValue 'Up' -ActualValue $node.State -ValidationStatus $status `
            -Details @{ ObjectType = 'Node'; Name = $node.Name; State = $node.State }
    }

    foreach ($group in (Get-ClusterGroup -Cluster $ServerName -ErrorAction Stop)) {
        $status = if ($group.State -eq 'Online') { 'PASS' } else { 'WARN' }
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsClusterStatus' -ResultName $group.Name `
            -ResultKey ('WindowsClusterStatus|Group|{0}' -f $group.Name) `
            -ExpectedValue 'Online' `
            -ActualValue   ('{0}; Owner={1}' -f $group.State, $group.OwnerNode.Name) `
            -ValidationStatus $status `
            -Details @{ ObjectType = 'Group'; Name = $group.Name; State = $group.State; OwnerNode = $group.OwnerNode.Name }
    }
}

function Invoke-WindowsServicesValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $serviceNames = @($Config.WindowsServices)
    if ($serviceNames.Count -eq 0) { return }

    # v2.0: single CimInstance call for ALL configured services (not one per service)
    $wqlFilter  = ($serviceNames | ForEach-Object { "Name='$_'" }) -join ' OR '
    $allServices = Get-CimInstance -ClassName Win32_Service -ComputerName $ServerName `
                       -Filter $wqlFilter -ErrorAction Stop
    $found = @{}
    foreach ($svc in $allServices) { $found[$svc.Name] = $svc }

    foreach ($name in $serviceNames) {
        $svc = $found[$name]
        if (-not $svc) {
            Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
                -ValidationType 'WindowsServices' -ResultName $name `
                -ResultKey "WindowsServices|$name" `
                -ExpectedValue 'Service present' -ActualValue 'Not found' `
                -ValidationStatus 'INFO' -Details @{ Name = $name }
            continue
        }
        $expected = if ($svc.StartMode -eq 'Disabled') { 'Stopped' } else { 'Running' }
        $status   = if ($svc.StartMode -eq 'Disabled' -or $svc.State -eq 'Running') { 'PASS' } else { 'WARN' }
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsServices' -ResultName $svc.Name `
            -ResultKey "WindowsServices|$($svc.Name)" `
            -ExpectedValue $expected -ActualValue $svc.State -ValidationStatus $status `
            -Details @{ Name = $svc.Name; DisplayName = $svc.DisplayName; StartMode = $svc.StartMode; State = $svc.State }
    }
}

function Invoke-SqlErrorLogSeverityValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    # v2.0: time-scoped xp_readerrorlog + compressed LIKE patterns (9 ORs → 2)
    $hrs = if ($Config.ErrorLogLookbackHours) { [int]$Config.ErrorLogLookbackHours } else { 24 }
    $query = @"
DECLARE @errorlog TABLE (LogDate datetime, ProcessInfo nvarchar(100), [Text] nvarchar(max));
DECLARE @Since nvarchar(25) = CONVERT(nvarchar(25), DATEADD(HOUR, -$hrs, GETDATE()), 120);

INSERT @errorlog EXEC master.dbo.xp_readerrorlog 0, 1, NULL, NULL, @Since, NULL;

SELECT TOP (10) @@SERVERNAME AS ServerName, LogDate, ProcessInfo, [Text]
FROM @errorlog
WHERE [Text] LIKE '%Severity: 1[789]%'
   OR [Text] LIKE '%Severity: 2[0-5]%'
ORDER BY LogDate DESC;
"@

    $rows = Invoke-TargetQuery -ServerInstance $ServerName -Query $query `
                -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                -TrustServerCertificate $Config.TrustServerCertificate

    if (-not $rows) {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'SqlErrorLogSeverity' -ResultName 'Severity17Plus' `
            -ResultKey 'SqlErrorLogSeverity|Severity17Plus' `
            -ExpectedValue 'No severity 17+ entries' -ActualValue 'No severity 17+ entries found' `
            -ValidationStatus 'PASS' -Details @{ LookbackHours = $hrs }
        return
    }

    foreach ($row in $rows) {
        $key = 'SqlErrorLogSeverity|{0:yyyyMMddHHmmss}|{1}' -f $row.LogDate, $row.ProcessInfo
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'SqlErrorLogSeverity' -ResultName $row.ProcessInfo -ResultKey $key `
            -ExpectedValue 'No severity 17+ entries' -ActualValue $row.Text `
            -ValidationStatus 'WARN' -Details $row
    }
}

function Invoke-WindowsEventLogValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $lookback  = if ($Config.WindowsEventLogLookbackMinutes) { [int]$Config.WindowsEventLogLookbackMinutes } else { 60 }
    $startTime = (Get-Date).AddMinutes(-1 * $lookback)

    # v2.0: catch "no events found" gracefully — prevents spurious retries
    $events = $null
    try {
        $events = Get-WinEvent -ComputerName $ServerName `
                      -FilterHashtable @{ LogName = 'System'; Level = 1,2; StartTime = $startTime } `
                      -ErrorAction Stop |
                  Select-Object -First 50 TimeCreated, Id, ProviderName, LevelDisplayName, Message
    }
    catch [System.Exception] {
        if ($_.Exception.Message -like '*No events were found*') {
            $events = @()  # clean result — not an error
        }
        else { throw }
    }

    if (-not $events) {
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsEventLog' -ResultName 'SystemCriticalError' `
            -ResultKey 'WindowsEventLog|SystemCriticalError' `
            -ExpectedValue 'No Critical/Error events' -ActualValue 'No Critical/Error events found' `
            -ValidationStatus 'PASS' -Details @{ LookbackMinutes = $lookback }
        return
    }

    foreach ($evt in $events) {
        $key = 'WindowsEventLog|{0}|{1:yyyyMMddHHmmss}' -f $evt.Id, $evt.TimeCreated
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsEventLog' -ResultName $evt.ProviderName -ResultKey $key `
            -ExpectedValue 'No Critical/Error events' -ActualValue $evt.LevelDisplayName `
            -ValidationStatus 'WARN' -Details $evt
    }
}

function Invoke-SQLBuildVersionValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $query = @"
SELECT @@SERVERNAME AS ServerName,
    CAST(SERVERPROPERTY('ProductVersion')     AS varchar(50))  AS ProductVersion,
    CAST(SERVERPROPERTY('ProductLevel')       AS varchar(50))  AS ProductLevel,
    CAST(SERVERPROPERTY('ProductUpdateLevel') AS varchar(50))  AS ProductUpdateLevel,
    CAST(SERVERPROPERTY('Edition')            AS varchar(200)) AS Edition,
    @@VERSION AS FullVersion;
"@

    $rows = Invoke-TargetQuery -ServerInstance $ServerName -Query $query `
                -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
                -ConnectionTimeoutSeconds $Config.SqlConnectionTimeoutSeconds `
                -TrustServerCertificate $Config.TrustServerCertificate

    foreach ($row in $rows) {
        $actual = '{0} {1} {2}' -f $row.ProductVersion, $row.ProductLevel, $row.ProductUpdateLevel
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'SQLBuildVersion' -ResultName 'SQLBuild' `
            -ResultKey 'SQLBuildVersion|SQLBuild' `
            -ExpectedValue 'Capture build for PRE/POST comparison' -ActualValue $actual `
            -ValidationStatus 'INFO' -Details $row
    }
}

function Invoke-WindowsPatchHistoryValidation {
    param([int]$CurrentRunId, [string]$ServerName, $Config)

    $count   = if ($Config.WindowsPatchHistoryCount) { [int]$Config.WindowsPatchHistoryCount } else { 5 }
    # v2.0: Get-CimInstance replaces deprecated Get-HotFix
    $patches = Get-CimInstance -ClassName Win32_QuickFixEngineering -ComputerName $ServerName -ErrorAction Stop |
               Sort-Object InstalledOn -Descending |
               Select-Object -First $count HotFixID, Description, InstalledBy, InstalledOn

    foreach ($patch in $patches) {
        $key = 'WindowsPatchHistory|{0}' -f $patch.HotFixID
        Write-ValidationResult -Config $Config -RunId $CurrentRunId -ServerName $ServerName `
            -ValidationType 'WindowsPatchHistory' -ResultName $patch.HotFixID -ResultKey $key `
            -ExpectedValue 'Capture latest KBs for PRE/POST comparison' `
            -ActualValue   $patch.Description -ValidationStatus 'INFO' -Details $patch
    }
}

# ─────────────────────────────────────────────────────────────────────────────
# Main entry point
# ─────────────────────────────────────────────────────────────────────────────

$config = Get-ValidationConfig -Path $ConfigPath
$effectiveTimeout = if ($ValidationTimeoutSeconds -gt 0) { $ValidationTimeoutSeconds }
                    elseif ($config.ValidationTimeoutSeconds) { [int]$config.ValidationTimeoutSeconds }
                    else { 90 }

$logFile = Initialize-ValidationLog -LogRoot $config.LogRoot -Stage $Stage -PatchBatchId $PatchBatchId
Write-ValidationLog -Message "SQL patch validation v2.0 started. Stage=$Stage PatchBatchId=$PatchBatchId LogFile=$logFile"

try {
    if ($Worker -and (-not $RunId))      { throw 'Worker mode requires -RunId.' }
    if ($Worker -and (-not $ServerName)) { throw 'Worker mode requires -ServerName.' }

    $servers = if ($ServerName) { @($ServerName) }
               else             { @(Get-ValidationServers -ServerListFile $config.ServerListFile) }

    if (-not $ValidationTypes -or $ValidationTypes.Count -eq 0) {
        $ValidationTypes = @($config.ValidationTypes)
    }

    if (-not $RunId) {
        $RunId = New-ValidationRun -Config $config -Stage $Stage `
                     -PatchBatchId $PatchBatchId -TotalServers $servers.Count
    }

    Write-ValidationLog -Message "ValidationRun created. RunId=$RunId TotalServers=$($servers.Count) ValidationTypes=$($ValidationTypes.Count)"

    foreach ($server in $servers) {

        if (-not $Worker -and -not $DisableIsolation) {
            # ── ORCHESTRATOR: start all types concurrently, then wait ──────────
            Write-ValidationLog -Message "Launching $($ValidationTypes.Count) concurrent child processes." -ServerName $server

            $activeJobs = @(
                $ValidationTypes | ForEach-Object {
                    Write-ValidationLog -Message 'Starting isolated check.' -ServerName $server -ValidationType $_
                    Start-IsolatedValidation -CurrentRunId $RunId -CurrentServerName $server `
                        -CurrentValidationType $_ -TimeoutSec $effectiveTimeout
                }
            )

            foreach ($job in $activeJobs) {
                Wait-IsolatedValidation -Job $job -Config $config -CurrentRunId $RunId
            }

            $elapsed = [int]([datetime]::UtcNow - $activeJobs[0].StartedAt).TotalSeconds
            Write-ValidationLog -Message "All checks complete. ElapsedSeconds~$elapsed" -ServerName $server
        }
        else {
            # ── WORKER / ISOLATION DISABLED: direct sequential execution ────────
            foreach ($validationType in $ValidationTypes) {
                Write-ValidationLog -Message 'Starting validation.' -ServerName $server -ValidationType $validationType
                try {
                    Invoke-WithRetry -RetryCount $config.RetryCount `
                                     -RetryDelaySeconds $config.RetryDelaySeconds `
                                     -OperationName "$validationType on $server" -ScriptBlock {
                        switch ($validationType) {
                            'ServerStatus'            { Invoke-ServerStatusValidation            -CurrentRunId $RunId -ServerName $server -Config $config }
                            'SQLServices'             { Invoke-SQLServicesValidation             -CurrentRunId $RunId -ServerName $server -Config $config }
                            'WindowsServices'         { Invoke-WindowsServicesValidation         -CurrentRunId $RunId -ServerName $server -Config $config }
                            'DatabaseStatus'          { Invoke-DatabaseStatusValidation          -CurrentRunId $RunId -ServerName $server -Config $config }
                            'FailedAgentJobs'         { Invoke-FailedAgentJobsValidation         -CurrentRunId $RunId -ServerName $server -Config $config }
                            'MirroringStatus'         { Invoke-MirroringStatusValidation         -CurrentRunId $RunId -ServerName $server -Config $config }
                            'LogShippingStatus'       { Invoke-LogShippingStatusValidation       -CurrentRunId $RunId -ServerName $server -Config $config }
                            'ReplicationJobs'         { Invoke-ReplicationJobsValidation         -CurrentRunId $RunId -ServerName $server -Config $config }
                            'AvailabilityGroupStatus' { Invoke-AvailabilityGroupStatusValidation -CurrentRunId $RunId -ServerName $server -Config $config }
                            'WindowsClusterStatus'    { Invoke-WindowsClusterStatusValidation    -CurrentRunId $RunId -ServerName $server -Config $config }
                            'SqlErrorLogSeverity'     { Invoke-SqlErrorLogSeverityValidation     -CurrentRunId $RunId -ServerName $server -Config $config }
                            'WindowsEventLog'         { Invoke-WindowsEventLogValidation         -CurrentRunId $RunId -ServerName $server -Config $config }
                            'SQLBuildVersion'         { Invoke-SQLBuildVersionValidation         -CurrentRunId $RunId -ServerName $server -Config $config }
                            'WindowsPatchHistory'     { Invoke-WindowsPatchHistoryValidation     -CurrentRunId $RunId -ServerName $server -Config $config }
                            default { throw "Unknown validation type: $validationType" }
                        }
                    }
                }
                catch {
                    Write-ValidationLog -Level ERROR -Message 'Validation failed.' `
                        -ServerName $server -ValidationType $validationType -Exception $_.Exception
                    Write-ValidationResult -Config $config -RunId $RunId `
                        -ServerName $server -ValidationType $validationType `
                        -ResultName 'CollectorFailure' -ResultKey "$validationType|CollectorFailure" `
                        -ExpectedValue 'Success' -ActualValue $_.Exception.Message `
                        -ValidationStatus 'ERROR' `
                        -Details @{ Error = $_.Exception.Message; Stage = $Stage }
                }
            }
        }
    }

    if (-not $Worker) {
        # v2.0: query ERROR count to determine final status (not always SUCCESS)
        $errorCount = [int](Invoke-RepositoryScalar `
            -ServerInstance        $config.RepositoryServer `
            -DatabaseName          $config.RepositoryDatabase `
            -CommandTimeoutSeconds $config.CommandTimeoutSeconds `
            -CommandText "SELECT COUNT(1) FROM dbo.ValidationResult WHERE RunId = @RunId AND ValidationStatus = 'ERROR'" `
            -Parameters @{ '@RunId' = $RunId })

        $finalStatus = if ($errorCount -gt 0) { 'COMPLETED_WITH_WARNINGS' } else { 'SUCCESS' }
        $finalMsg    = "Validation completed. RunId=$RunId CollectorErrors=$errorCount Stage=$Stage"

        Complete-ValidationRun -Config $config -RunId $RunId -Status $finalStatus -Message $finalMsg
        Write-ValidationLog -Message "SQL patch validation v2.0 completed. RunId=$RunId Status=$finalStatus CollectorErrors=$errorCount"
        Write-Output $RunId
    }
}
catch {
    Write-ValidationLog -Level ERROR -Message 'SQL patch validation failed.' -Exception $_.Exception
    if ($RunId -and -not $Worker) {
        Complete-ValidationRun -Config $config -RunId $RunId -Status 'FAILED' -Message $_.Exception.Message
    }
    throw
}
