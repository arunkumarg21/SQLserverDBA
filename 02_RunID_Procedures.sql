USE [AdminDB];
GO

-- ============================================================================
-- usp_ValidationRun_Start
-- Called by PowerShell at the start of every PRE/POST run.
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.usp_ValidationRun_Start
    @PatchBatchId   varchar(100),
    @Stage          varchar(10),
    @ExecutedBy     nvarchar(256),
    @ExecutionHost  nvarchar(128),
    @TotalServers   int
AS
BEGIN
    SET NOCOUNT ON;

    INSERT dbo.ValidationRun
    (
        PatchBatchId,
        Stage,
        ExecutedBy,
        ExecutionHost,
        TotalServers,
        OverallStatus
    )
    VALUES
    (
        @PatchBatchId,
        @Stage,
        @ExecutedBy,
        @ExecutionHost,
        @TotalServers,
        'RUNNING'
    );

    SELECT CONVERT(int, SCOPE_IDENTITY()) AS RunId;
END;
GO

-- ============================================================================
-- usp_ValidationRun_Complete
-- Called by PowerShell after the parallel loop finishes.
-- Valid @Status values: SUCCESS | COMPLETED_WITH_WARNINGS | FAILED
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.usp_ValidationRun_Complete
    @RunId   int,
    @Status  varchar(30),
    @Message nvarchar(max) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE dbo.ValidationRun
    SET EndTime       = sysdatetime(),
        OverallStatus = @Status,
        Message       = @Message
    WHERE RunId = @RunId;
END;
GO

-- ============================================================================
-- usp_ValidationResult_Insert
-- Kept for any legacy or ad-hoc single-row inserts.
-- The main PowerShell path now uses SqlBulkCopy directly.
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.usp_ValidationResult_Insert
    @RunId           int,
    @ServerName      sysname,
    @ValidationType  varchar(60),
    @ResultName      nvarchar(256),
    @ResultKey       nvarchar(512),
    @ExpectedValue   nvarchar(max) = NULL,
    @ActualValue     nvarchar(max) = NULL,
    @ValidationStatus varchar(20),
    @DetailsJson     nvarchar(max) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    INSERT dbo.ValidationResult
    (
        RunId, ServerName, ValidationType, ResultName, ResultKey,
        ExpectedValue, ActualValue, ValidationStatus, DetailsJson
    )
    VALUES
    (
        @RunId, @ServerName, @ValidationType, @ResultName, @ResultKey,
        @ExpectedValue, @ActualValue, @ValidationStatus, @DetailsJson
    );
END;
GO

-- ============================================================================
-- usp_ValidationRun_GetLatestPair
-- Utility for ad-hoc DBA queries and manual verification.
-- Not called by the PowerShell framework.
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.usp_ValidationRun_GetLatestPair
    @PatchBatchId varchar(100)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        PreRunId  = (SELECT TOP (1) RunId FROM dbo.ValidationRun
                     WHERE PatchBatchId = @PatchBatchId AND Stage = 'PRE'
                     ORDER BY RunId DESC),
        PostRunId = (SELECT TOP (1) RunId FROM dbo.ValidationRun
                     WHERE PatchBatchId = @PatchBatchId AND Stage = 'POST'
                     ORDER BY RunId DESC);
END;
GO

-- ============================================================================
-- usp_ValidationResult_Compare
--
-- FIX: NULL vs empty-string comparison.
-- The original used ISNULL(x,'') <> ISNULL(y,'') which treated NULL and ''
-- as equal, silently swallowing changes where one side was NULL and the other
-- was an empty string.
--
-- SQL Server 2019 and below: explicit IS NULL + equality check.
-- SQL Server 2022+:           replace with  x IS DISTINCT FROM y
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.usp_ValidationResult_Compare
    @PreRunId  int,
    @PostRunId int
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        ServerName     = COALESCE(postr.ServerName,     prer.ServerName),
        ValidationType = COALESCE(postr.ValidationType, prer.ValidationType),
        ResultName     = COALESCE(postr.ResultName,     prer.ResultName),
        ResultKey      = COALESCE(postr.ResultKey,      prer.ResultKey),
        PreStatus      = prer.ValidationStatus,
        PostStatus     = postr.ValidationStatus,
        PreActualValue = prer.ActualValue,
        PostActualValue= postr.ActualValue,
        DeviationType  =
            CASE
                WHEN prer.ResultId  IS NULL THEN 'NEW_IN_POST'
                WHEN postr.ResultId IS NULL THEN 'MISSING_IN_POST'

                WHEN (    prer.ValidationStatus IS NULL
                      AND postr.ValidationStatus IS NOT NULL)
                  OR (    prer.ValidationStatus IS NOT NULL
                      AND postr.ValidationStatus IS NULL)
                  OR (    prer.ValidationStatus IS NOT NULL
                      AND postr.ValidationStatus IS NOT NULL
                      AND prer.ValidationStatus <> postr.ValidationStatus)
                    THEN 'STATUS_CHANGED'

                WHEN (    prer.ActualValue IS NULL
                      AND postr.ActualValue IS NOT NULL)
                  OR (    prer.ActualValue IS NOT NULL
                      AND postr.ActualValue IS NULL)
                  OR (    prer.ActualValue IS NOT NULL
                      AND postr.ActualValue IS NOT NULL
                      AND prer.ActualValue <> postr.ActualValue)
                    THEN 'VALUE_CHANGED'

                WHEN (    prer.DetailsJson IS NULL
                      AND postr.DetailsJson IS NOT NULL)
                  OR (    prer.DetailsJson IS NOT NULL
                      AND postr.DetailsJson IS NULL)
                  OR (    prer.DetailsJson IS NOT NULL
                      AND postr.DetailsJson IS NOT NULL
                      AND prer.DetailsJson <> postr.DetailsJson)
                    THEN 'DETAIL_CHANGED'

                ELSE 'MATCHED'
            END,
        PreDetailsJson  = prer.DetailsJson,
        PostDetailsJson = postr.DetailsJson
    FROM
    (
        SELECT * FROM dbo.ValidationResult WHERE RunId = @PreRunId
    ) prer
    FULL OUTER JOIN
    (
        SELECT * FROM dbo.ValidationResult WHERE RunId = @PostRunId
    ) postr
        ON  postr.ServerName     = prer.ServerName
        AND postr.ValidationType = prer.ValidationType
        AND postr.ResultKey      = prer.ResultKey;
END;
GO

-- ============================================================================
-- usp_ValidationResult_Purge
-- Deletes ValidationResult and ValidationRun rows older than @RetentionDays.
-- Schedule as a nightly SQL Agent job to prevent unbounded table growth.
-- Default matches the RetentionDays key in settings.json (90 days).
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.usp_ValidationResult_Purge
    @RetentionDays int = 90,
    @VerboseOutput bit = 0
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE
        @CutoffDate    datetime2(0) = DATEADD(DAY, -@RetentionDays, SYSDATETIME()),
        @ResultsDeleted int = 0,
        @RunsDeleted    int = 0;

    -- Delete child rows first to satisfy the FK constraint.
    DELETE r
    FROM dbo.ValidationResult r
    INNER JOIN dbo.ValidationRun vr ON vr.RunId = r.RunId
    WHERE vr.StartTime < @CutoffDate;

    SET @ResultsDeleted = @@ROWCOUNT;

    DELETE FROM dbo.ValidationRun
    WHERE StartTime < @CutoffDate;

    SET @RunsDeleted = @@ROWCOUNT;

    IF @VerboseOutput = 1
    BEGIN
        SELECT
            CutoffDate     = @CutoffDate,
            ResultsDeleted = @ResultsDeleted,
            RunsDeleted    = @RunsDeleted;
    END;
END;
GO

-- ============================================================================
-- NOTE: usp_PatchValidation_SummaryMail_RunID has been moved to
--       04_Report_Procedure.sql exclusively.
--       Run 04 after 02 to deploy the report procedure.
-- ============================================================================
