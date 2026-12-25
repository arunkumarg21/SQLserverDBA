-- DBA Diaries #4: SQL Server Blocking - Find the Head Blocker, Not the Victims
-- Diagnostic only. This script does not KILL any session or change any state.
-- Review before running in production.
--
-- What it shows:
--   * Every currently blocked request (blocking_session_id <> 0)
--   * The blocking sessions behind them, including a sleeping head blocker
--     that has no active request and therefore no row in sys.dm_exec_requests
--   * IsHeadBlocker = 1 for a session that blocks others but is not blocked itself
--
-- Notes:
--   * blocking_session_id 0 or NULL means the request is not blocked (or the
--     blocking session cannot be identified). Negative values are special
--     cases documented by Microsoft (for example -2 = orphaned distributed
--     transaction, -3 = deferred recovery transaction); they are not session
--     IDs, so no session row is joined for them.
--   * host_name is supplied by the client application and can be inaccurate.
--   * For a sleeping session, SqlText is the most recent batch on the
--     connection; the statement that took the locks may have run earlier in
--     the same open transaction.
--   * Seeing all sessions requires VIEW SERVER STATE (SQL Server 2019 and
--     earlier) or VIEW SERVER PERFORMANCE STATE (SQL Server 2022 and later).

WITH BlockedRequests AS
(
    SELECT
        r.session_id,
        r.blocking_session_id,
        r.status AS request_status,
        r.wait_type,
        r.wait_time,
        r.wait_resource,
        r.database_id,
        r.sql_handle,
        r.statement_start_offset,
        r.statement_end_offset
    FROM sys.dm_exec_requests AS r
    WHERE r.blocking_session_id <> 0
),
BlockerCounts AS
(
    SELECT
        b.blocking_session_id AS session_id,
        COUNT(*) AS blocked_session_count
    FROM BlockedRequests AS b
    WHERE b.blocking_session_id > 0
    GROUP BY b.blocking_session_id
),
InvolvedSessions AS
(
    SELECT session_id FROM BlockedRequests
    UNION
    SELECT session_id FROM BlockerCounts
)
SELECT
    i.session_id,
    CASE
        WHEN bc.session_id IS NOT NULL
         AND ISNULL(br.blocking_session_id, 0) = 0
        THEN 1 ELSE 0
    END AS IsHeadBlocker,
    ISNULL(bc.blocked_session_count, 0) AS BlockedSessionCount,
    br.blocking_session_id AS BlockingSessionId,
    s.status AS SessionStatus,
    br.request_status AS RequestStatus,
    br.wait_type AS WaitType,
    br.wait_time AS WaitTimeMs,
    br.wait_resource AS WaitResource,
    DB_NAME(COALESCE(br.database_id, s.database_id)) AS DatabaseName,
    s.login_name AS LoginName,
    s.host_name AS HostName,
    s.program_name AS ProgramName,
    s.open_transaction_count AS OpenTransactionCount,
    s.last_request_end_time AS LastRequestEndTime,
    CASE
        WHEN br.sql_handle IS NOT NULL AND t.text IS NOT NULL THEN
            SUBSTRING(
                t.text,
                (br.statement_start_offset / 2) + 1,
                ((CASE br.statement_end_offset
                      WHEN -1 THEN DATALENGTH(t.text)
                      ELSE br.statement_end_offset
                  END - br.statement_start_offset) / 2) + 1
            )
        ELSE t.text
    END AS SqlText
FROM InvolvedSessions AS i
LEFT JOIN sys.dm_exec_sessions AS s
    ON s.session_id = i.session_id
LEFT JOIN BlockedRequests AS br
    ON br.session_id = i.session_id
LEFT JOIN BlockerCounts AS bc
    ON bc.session_id = i.session_id
OUTER APPLY
(
    SELECT TOP (1) c.most_recent_sql_handle
    FROM sys.dm_exec_connections AS c
    WHERE c.session_id = i.session_id
    ORDER BY c.connect_time DESC
) AS conn
OUTER APPLY sys.dm_exec_sql_text(
    COALESCE(br.sql_handle, conn.most_recent_sql_handle)
) AS t
ORDER BY
    IsHeadBlocker DESC,
    BlockedSessionCount DESC,
    WaitTimeMs DESC;
