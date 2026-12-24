-- DBA Diaries #3: Blocked redo on secondary replica
-- Run on the secondary replica.
SELECT
    session_id,
    command,
    blocking_session_id,
    wait_time,
    wait_type,
    wait_resource,
    DB_NAME(database_id) AS DatabaseName
FROM sys.dm_exec_requests
WHERE command = 'DB STARTUP'
   OR command LIKE '%REDO%';
