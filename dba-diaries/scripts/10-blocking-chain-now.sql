/*
    DBA Diaries #6 - 10-blocking-chain-now.sql
    SQL Server: who is blocking whom, right now?

    Diagnostic only. This script does not KILL any session.
    Permission needed: VIEW SERVER STATE (VIEW DATABASE STATE on Azure SQL Database).

    How to read it:
    1. Result set 1 = blocked sessions (the queue).
    2. Result set 2 = head blocker(s) - blocking others, not blocked themselves.
       A head blocker can be "sleeping" with an open transaction,
       so it may not appear in sys.dm_exec_requests at all.
       That is why result set 2 starts from sys.dm_exec_sessions.
*/

-- 1) Blocked sessions now ---------------------------------------------------
SELECT
    r.session_id            AS blocked_session_id,
    r.blocking_session_id   AS blocked_by_session_id,
    r.wait_type,
    r.wait_time / 1000.0    AS wait_seconds,
    r.wait_resource,
    DB_NAME(r.database_id)  AS database_name,
    r.command,
    s.login_name,
    s.host_name,
    s.program_name,
    s.open_transaction_count,
    t.text                  AS sql_text
FROM sys.dm_exec_requests AS r
JOIN sys.dm_exec_sessions AS s
    ON s.session_id = r.session_id
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) AS t
WHERE r.blocking_session_id <> 0
ORDER BY r.wait_time DESC;

-- 2) Head blocker(s): blocking others, not blocked themselves ---------------
SELECT
    s.session_id            AS head_blocker_session_id,
    s.status,               -- running / runnable / sleeping
    s.login_name,
    s.host_name,
    s.program_name,
    s.open_transaction_count,
    s.last_request_start_time,
    s.last_request_end_time,
    ib.event_info           AS last_input_buffer,
    t.text                  AS most_recent_sql_text
FROM sys.dm_exec_sessions AS s
LEFT JOIN sys.dm_exec_requests AS r
    ON r.session_id = s.session_id
LEFT JOIN sys.dm_exec_connections AS c
    ON c.session_id = s.session_id
OUTER APPLY sys.dm_exec_sql_text(c.most_recent_sql_handle) AS t
OUTER APPLY sys.dm_exec_input_buffer(s.session_id, NULL) AS ib
WHERE s.session_id IN (
        SELECT blocking_session_id
        FROM sys.dm_exec_requests
        WHERE blocking_session_id <> 0
      )
  AND (r.blocking_session_id IS NULL OR r.blocking_session_id = 0);

-- Notes:
-- * blocking_session_id = 0 means that request is not blocked.
-- * sys.dm_exec_requests shows executing requests only.
--   sys.dm_exec_sessions shows all sessions, including sleeping ones.
-- * Killing a head blocker is a business decision: its transaction
--   will roll back, and rollback can take time. Check first, then decide.
