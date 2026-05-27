USE [AdminDB];
GO

-- ============================================================================
-- usp_PatchValidation_SummaryMail_RunID  v2.0
--
-- Changes from v1
-- ───────────────
-- • Full HTML redesign: metrics dashboard, color-coded status badges, modern CSS
-- • Per-type breakdown: Total | PASS | WARN | ERROR | INFO | Deviations
-- • Deviation table sorted by severity (ERROR → WARN → others)
-- • Status column added to deviation table with color badge
-- • Build-version changes highlighted with INFO badge
-- • NULL vs empty-string comparison fixed in usp_ValidationResult_Compare
-- • PostStatus filter updated: FAIL removed (v2.0 framework never writes FAIL)
-- • HTML built with string concatenation for full CSS-class control
--   (replaces FOR XML RAW which could XML-encode data values)
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.usp_PatchValidation_SummaryMail_RunID
    @PatchBatchId varchar(100) = NULL,
    @PreRunId     int          = NULL,
    @PostRunId    int          = NULL,
    @SendMail     bit          = 0,
    @MailProfile  sysname      = NULL,
    @Recipients   varchar(max) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- ── Resolve RunIds ────────────────────────────────────────────────────────
    IF @PatchBatchId IS NOT NULL AND (@PreRunId IS NULL OR @PostRunId IS NULL)
    BEGIN
        SELECT
            @PreRunId  = ISNULL(@PreRunId,  (SELECT TOP (1) RunId FROM dbo.ValidationRun
                                             WHERE PatchBatchId = @PatchBatchId AND Stage = 'PRE'
                                             ORDER BY RunId DESC)),
            @PostRunId = ISNULL(@PostRunId, (SELECT TOP (1) RunId FROM dbo.ValidationRun
                                             WHERE PatchBatchId = @PatchBatchId AND Stage = 'POST'
                                             ORDER BY RunId DESC));
    END;

    IF @PreRunId IS NULL OR @PostRunId IS NULL
        THROW 51000, 'PreRunId and PostRunId are required when PatchBatchId cannot resolve both runs.', 1;

    -- ── Run metadata ──────────────────────────────────────────────────────────
    DECLARE @preBy    nvarchar(256), @postBy   nvarchar(256),
            @preStart datetime2(0),  @postStart datetime2(0),
            @batch    varchar(100);

    SELECT @preBy = ExecutedBy, @preStart = StartTime, @batch = PatchBatchId
    FROM   dbo.ValidationRun WHERE RunId = @PreRunId;

    SELECT @postBy = ExecutedBy, @postStart = StartTime, @batch = ISNULL(@batch, PatchBatchId)
    FROM   dbo.ValidationRun WHERE RunId = @PostRunId;

    -- ── Compare PRE vs POST ───────────────────────────────────────────────────
    DECLARE @compare TABLE
    (
        ServerName      sysname,
        ValidationType  varchar(60),
        ResultName      nvarchar(256),
        ResultKey       nvarchar(512),
        PreStatus       varchar(20)   NULL,
        PostStatus      varchar(20)   NULL,
        PreActualValue  nvarchar(max) NULL,
        PostActualValue nvarchar(max) NULL,
        DeviationType   varchar(30),
        PreDetailsJson  nvarchar(max) NULL,
        PostDetailsJson nvarchar(max) NULL
    );

    INSERT @compare
    EXEC dbo.usp_ValidationResult_Compare @PreRunId = @PreRunId, @PostRunId = @PostRunId;

    -- ── Aggregate metrics ─────────────────────────────────────────────────────
    DECLARE @totalServers   int = 0, @totalChecks  int = 0,
            @passCount      int = 0, @warnCount    int = 0,
            @errorCount     int = 0, @infoCount    int = 0,
            @deviationCount int = 0;

    SELECT
        @totalServers   = COUNT(DISTINCT ServerName),
        @totalChecks    = COUNT(1),
        @passCount      = SUM(CASE WHEN PostStatus = 'PASS'  THEN 1 ELSE 0 END),
        @warnCount      = SUM(CASE WHEN PostStatus = 'WARN'  THEN 1 ELSE 0 END),
        @errorCount     = SUM(CASE WHEN PostStatus = 'ERROR' THEN 1 ELSE 0 END),
        @infoCount      = SUM(CASE WHEN PostStatus = 'INFO'  THEN 1 ELSE 0 END),
        @deviationCount = SUM(CASE WHEN DeviationType <> 'MATCHED' THEN 1 ELSE 0 END)
    FROM @compare;

    DECLARE @overallClass nvarchar(10) =
        CASE WHEN @errorCount > 0 THEN N'error'
             WHEN @warnCount  > 0 THEN N'warn'
             ELSE N'pass' END;

    DECLARE @overallText nvarchar(30) =
        CASE WHEN @errorCount > 0 THEN N'ERRORS FOUND'
             WHEN @warnCount  > 0 THEN N'WARNINGS FOUND'
             ELSE N'ALL CHECKS PASSED' END;

    -- ── Summary table rows ────────────────────────────────────────────────────
    DECLARE @summaryRows nvarchar(max) = N'';

    SELECT @summaryRows = @summaryRows + CONCAT(
        N'<tr>',
        N'<td class="lft">', ISNULL(ValidationType, N''), N'</td>',
        N'<td class="num">', CAST(TotalChecks AS nvarchar(10)), N'</td>',
        N'<td class="num">', CAST(PassCount AS nvarchar(10)), N'</td>',
        N'<td class="num">',
            CASE WHEN WarnCount > 0
                 THEN N'<span class="badge bdg-warn">' + CAST(WarnCount AS nvarchar(10)) + N'</span>'
                 ELSE CAST(WarnCount AS nvarchar(10)) END,
        N'</td>',
        N'<td class="num">',
            CASE WHEN ErrorCount > 0
                 THEN N'<span class="badge bdg-error">' + CAST(ErrorCount AS nvarchar(10)) + N'</span>'
                 ELSE CAST(ErrorCount AS nvarchar(10)) END,
        N'</td>',
        N'<td class="num"><span class="badge bdg-info">', CAST(InfoCount AS nvarchar(10)), N'</span></td>',
        N'<td class="num">',
            CASE WHEN DevCount > 0
                 THEN N'<span class="badge bdg-warn">' + CAST(DevCount AS nvarchar(10)) + N'</span>'
                 ELSE N'<span style="color:#9ca3af">0</span>' END,
        N'</td>',
        N'</tr>'
    )
    FROM (
        SELECT
            ValidationType,
            COUNT(1)                                                   AS TotalChecks,
            SUM(CASE WHEN PostStatus = 'PASS'  THEN 1 ELSE 0 END)    AS PassCount,
            SUM(CASE WHEN PostStatus = 'WARN'  THEN 1 ELSE 0 END)    AS WarnCount,
            SUM(CASE WHEN PostStatus = 'ERROR' THEN 1 ELSE 0 END)    AS ErrorCount,
            SUM(CASE WHEN PostStatus = 'INFO'  THEN 1 ELSE 0 END)    AS InfoCount,
            SUM(CASE WHEN DeviationType <> 'MATCHED' THEN 1 ELSE 0 END) AS DevCount
        FROM @compare
        GROUP BY ValidationType
    ) x
    ORDER BY ValidationType;

    -- ── Deviation detail rows (ERROR first, then WARN, then others) ───────────
    DECLARE @deviationRows nvarchar(max) = N'';

    SELECT @deviationRows = @deviationRows + CONCAT(
        N'<tr>',
        N'<td class="lft">', ISNULL(CAST(ServerName AS nvarchar(128)), N''), N'</td>',
        N'<td>', ISNULL(ValidationType, N''), N'</td>',
        N'<td>', ISNULL(CAST(ResultName AS nvarchar(256)), N''), N'</td>',
        N'<td>',
            N'<span class="badge ',
            CASE DeviationType
                WHEN 'NEW_IN_POST'     THEN N'bdg-info'
                WHEN 'MISSING_IN_POST' THEN N'bdg-warn'
                WHEN 'MATCHED'         THEN N'bdg-pass'
                ELSE                        N'bdg-warn'
            END,
            N'">', ISNULL(DeviationType, N''), N'</span>',
        N'</td>',
        N'<td class="val">', ISNULL(CAST(PreActualValue  AS nvarchar(512)), N''), N'</td>',
        N'<td class="val">', ISNULL(CAST(PostActualValue AS nvarchar(512)), N''), N'</td>',
        N'<td>',
            N'<span class="badge ',
            CASE ISNULL(PostStatus, N'INFO')
                WHEN N'PASS'  THEN N'bdg-pass'
                WHEN N'WARN'  THEN N'bdg-warn'
                WHEN N'ERROR' THEN N'bdg-error'
                ELSE               N'bdg-info'
            END,
            N'">', ISNULL(PostStatus, N'INFO'), N'</span>',
        N'</td>',
        N'</tr>'
    )
    FROM (
        SELECT TOP 500 *,
            CASE ISNULL(PostStatus,'INFO')
                WHEN 'ERROR' THEN 1
                WHEN 'WARN'  THEN 2
                ELSE              3
            END AS SortKey
        FROM @compare
        WHERE DeviationType <> 'MATCHED'
           OR PostStatus IN ('WARN','ERROR')
        ORDER BY SortKey, ServerName, ValidationType, ResultName
    ) x;

    -- ── Assemble HTML ─────────────────────────────────────────────────────────
    DECLARE @subject nvarchar(255) =
        CONCAT('SQL Patch Validation Report — ', @batch,
               ' — ', CONVERT(varchar(30), SYSDATETIME(), 109));

    DECLARE @body nvarchar(max) = CONCAT(
        N'<!DOCTYPE html><html><head><meta charset="utf-8">',
        N'<style>',
        N'*{box-sizing:border-box;margin:0;padding:0;}',
        N'body{font-family:"Segoe UI",Calibri,Arial,sans-serif;font-size:13px;background:#f1f5f9;color:#1e293b;}',

        -- Header
        N'.hdr{background:linear-gradient(135deg,#1e3a5f 0%,#2d5986 100%);color:#fff;padding:18px 24px 14px;}',
        N'.hdr h1{font-size:18px;font-weight:600;margin-bottom:6px;letter-spacing:.01em;}',
        N'.hdr .meta{font-size:11px;opacity:.82;line-height:1.6;}',

        -- Overall badge in header
        N'.ov-badge{display:inline-block;padding:4px 14px;border-radius:12px;font-weight:700;font-size:12px;vertical-align:middle;}',
        N'.ov-pass{background:#bbf7d0;color:#14532d;}',
        N'.ov-warn{background:#fef08a;color:#713f12;}',
        N'.ov-error{background:#fecaca;color:#7f1d1d;}',

        -- Metrics cards
        N'.metrics{display:flex;gap:10px;padding:14px 24px;background:#fff;border-bottom:1px solid #e2e8f0;flex-wrap:wrap;}',
        N'.mc{flex:1;min-width:90px;text-align:center;padding:12px 8px;border-radius:8px;background:#f8fafc;border:1px solid #e2e8f0;}',
        N'.mc .v{font-size:28px;font-weight:700;display:block;line-height:1.1;}',
        N'.mc .l{font-size:10px;text-transform:uppercase;letter-spacing:.06em;color:#64748b;margin-top:3px;}',
        N'.mc.pass{border-color:#86efac;background:#f0fdf4;}.mc.pass .v{color:#15803d;}',
        N'.mc.warn{border-color:#fde047;background:#fefce8;}.mc.warn .v{color:#a16207;}',
        N'.mc.error{border-color:#fca5a5;background:#fef2f2;}.mc.error .v{color:#b91c1c;}',
        N'.mc.info{border-color:#93c5fd;background:#eff6ff;}.mc.info .v{color:#1d4ed8;}',
        N'.mc.dev{border-color:#d8b4fe;background:#faf5ff;}.mc.dev .v{color:#7e22ce;}',

        -- Sections
        N'.sec{padding:18px 24px;}',
        N'.sec h2{font-size:13px;font-weight:600;color:#374151;margin-bottom:10px;',
        N'border-bottom:2px solid #e5e7eb;padding-bottom:5px;letter-spacing:.01em;text-transform:uppercase;}',

        -- Tables
        N'table{width:100%;border-collapse:collapse;background:#fff;border-radius:8px;',
        N'overflow:hidden;box-shadow:0 1px 4px rgba(0,0,0,.07);}',
        N'thead tr{background:#1e3a5f;color:#fff;}',
        N'thead th{padding:9px 12px;text-align:left;font-size:11px;font-weight:600;letter-spacing:.04em;}',
        N'thead th.num{text-align:center;}',
        N'tbody tr:nth-child(even){background:#f9fafb;}',
        N'tbody tr:hover{background:#eff6ff;}',
        N'td{padding:7px 12px;border-bottom:1px solid #e5e7eb;font-size:12px;vertical-align:top;}',
        N'td.lft{font-weight:500;}',
        N'td.num{text-align:center;}',
        N'td.val{font-family:Consolas,"Courier New",monospace;font-size:11px;max-width:220px;',
        N'word-break:break-word;color:#374151;}',

        -- Badges
        N'.badge{display:inline-block;padding:2px 8px;border-radius:4px;',
        N'font-size:10px;font-weight:700;letter-spacing:.02em;white-space:nowrap;}',
        N'.bdg-pass{background:#dcfce7;color:#15803d;}',
        N'.bdg-warn{background:#fef9c3;color:#92400e;}',
        N'.bdg-error{background:#fee2e2;color:#991b1b;}',
        N'.bdg-info{background:#dbeafe;color:#1e40af;}',

        -- No-deviation banner
        N'.ok-banner{background:#f0fdf4;border:1px solid #86efac;border-radius:8px;',
        N'padding:14px 20px;color:#15803d;font-weight:600;text-align:center;font-size:13px;}',
        N'</style></head><body>',

        -- ── Header ──
        N'<div class="hdr">',
        N'<div style="display:flex;justify-content:space-between;align-items:flex-start;">',
        N'<div>',
        N'<h1>&#x1F4CB;&nbsp;SQL Patch Validation Report</h1>',
        N'<div class="meta"><b>Batch:</b>&nbsp;', @batch,
        N'&nbsp;&nbsp;|&nbsp;&nbsp;<b>PRE Run:</b>&nbsp;', CAST(@PreRunId AS varchar(10)),
        N'&nbsp;(', CONVERT(varchar(19), @preStart, 120), N')',
        N'&nbsp;&nbsp;|&nbsp;&nbsp;<b>POST Run:</b>&nbsp;', CAST(@PostRunId AS varchar(10)),
        N'&nbsp;(', CONVERT(varchar(19), @postStart, 120), N')',
        N'</div>',
        N'<div class="meta"><b>PRE by:</b>&nbsp;', ISNULL(@preBy, N''),
        N'&nbsp;&nbsp;|&nbsp;&nbsp;<b>POST by:</b>&nbsp;', ISNULL(@postBy, N''),
        N'</div></div>',
        N'<div style="text-align:right;padding-top:4px;">',
        N'<div style="font-size:10px;opacity:.7;margin-bottom:4px;">OVERALL STATUS</div>',
        N'<span class="ov-badge ov-', @overallClass, N'">', @overallText, N'</span>',
        N'</div></div></div>',

        -- ── Metrics ──
        N'<div class="metrics">',
        N'<div class="mc"><span class="v">', CAST(@totalServers AS nvarchar(10)), N'</span><span class="l">Servers</span></div>',
        N'<div class="mc"><span class="v">', CAST(@totalChecks AS nvarchar(10)),  N'</span><span class="l">Checks</span></div>',
        N'<div class="mc pass"><span class="v">',  CAST(@passCount AS nvarchar(10)),      N'</span><span class="l">PASS</span></div>',
        N'<div class="mc warn"><span class="v">',  CAST(@warnCount AS nvarchar(10)),      N'</span><span class="l">WARN</span></div>',
        N'<div class="mc error"><span class="v">', CAST(@errorCount AS nvarchar(10)),     N'</span><span class="l">ERROR</span></div>',
        N'<div class="mc info"><span class="v">',  CAST(@infoCount AS nvarchar(10)),      N'</span><span class="l">INFO</span></div>',
        N'<div class="mc dev"><span class="v">',   CAST(@deviationCount AS nvarchar(10)), N'</span><span class="l">Deviations</span></div>',
        N'</div>',

        -- ── Summary table ──
        N'<div class="sec"><h2>Validation Summary</h2>',
        N'<table>',
        N'<thead><tr>',
        N'<th>Validation Type</th>',
        N'<th class="num">Total</th>',
        N'<th class="num">PASS</th>',
        N'<th class="num">WARN</th>',
        N'<th class="num">ERROR</th>',
        N'<th class="num">INFO</th>',
        N'<th class="num">Deviations</th>',
        N'</tr></thead><tbody>',
        ISNULL(@summaryRows, N''),
        N'</tbody></table></div>',

        -- ── Deviation detail ──
        N'<div class="sec"><h2>Deviation Detail</h2>',
        CASE WHEN NULLIF(@deviationRows, N'') IS NULL
             THEN N'<div class="ok-banner">&#x2705;&nbsp;No deviations found between PRE and POST runs.</div>'
             ELSE CONCAT(
                N'<table><thead><tr>',
                N'<th>Server</th><th>Validation Type</th><th>Result</th>',
                N'<th>Deviation</th><th>PRE Value</th><th>POST Value</th><th>Status</th>',
                N'</tr></thead><tbody>',
                @deviationRows,
                N'</tbody></table>')
        END,
        N'</div>',

        N'</body></html>'
    );

    -- ── Send or return ────────────────────────────────────────────────────────
    IF @SendMail = 1
    BEGIN
        EXEC msdb.dbo.sp_send_dbmail
            @profile_name = @MailProfile,
            @recipients   = @Recipients,
            @body         = @body,
            @subject      = @subject,
            @body_format  = 'HTML';
    END;

    SELECT Subject = @subject, HtmlBody = @body;
END;
GO
