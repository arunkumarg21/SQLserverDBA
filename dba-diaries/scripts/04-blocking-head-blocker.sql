-- DBA Diaries #1: Blocking / head blocker
SELECT
    r.session_id, r.blocking_session_id, r.wait_type, r.wait_time,
    r.status, DB_NAME(r.database_id) AS DatabaseName,
    s.login_name, s.host_name, s.program_name,
    SUBSTRING(t.text, (r.statement_start_offset/2)+1,
        ((CASE r.statement_end_offset WHEN -1 THEN DATALENGTH(t.text)
          ELSE r.statement_end_offset END - r.statement_start_offset)/2)+1) AS RunningSQL
FROM sys.dm_exec_requests r
JOIN sys.dm_exec_sessions s ON s.session_id = r.session_id
CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) t
WHERE r.session_id > 50
ORDER BY r.blocking_session_id DESC, r.wait_time DESC;
