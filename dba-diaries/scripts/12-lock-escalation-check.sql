/*
    DBA Diaries #7 - 12-lock-escalation-check.sql
    SQL Server: is lock escalation happening, and who holds table locks?

    Diagnostic only. This script changes nothing and kills nothing.
    Permission needed: VIEW SERVER STATE
    (VIEW SERVER PERFORMANCE STATE on SQL Server 2022 and later;
     database-scoped equivalents apply on Azure SQL Database).

    How to read it:
    1. Result set 1 = lock counts by session and resource type.
       A session with thousands of KEY/RID/PAGE locks on one object is
       heading toward the 5,000-lock escalation threshold.
    2. Result set 2 = OBJECT-level (table) locks in S or X mode.
       These are escalation suspects. IX/IS intent locks are normal
       and are deliberately excluded. Note: an explicit TABLOCK can
       also appear here - confirm with the lock_escalation XE event
       (script 13) before calling it escalation.
    3. Result set 3 = LOCK_ESCALATION setting per table in the
       current database (TABLE = default, AUTO, DISABLE).

    Caution: sys.dm_tran_locks can return many rows on a busy
    instance. This script aggregates first; do not SELECT * from it
    in production during an incident.
*/

-- 1) Lock counts by session / database / resource type ---------------------
SELECT
    request_session_id              AS session_id,
    DB_NAME(resource_database_id)   AS database_name,
    resource_type,
    request_mode,
    request_status,
    COUNT(*)                        AS lock_count
FROM sys.dm_tran_locks
WHERE request_session_id > 50          -- user sessions only
GROUP BY
    request_session_id,
    resource_database_id,
    resource_type,
    request_mode,
    request_status
HAVING COUNT(*) >= 100                 -- hide noise; lower if needed
ORDER BY lock_count DESC;

-- 2) Table-level S / X locks (escalation suspects) --------------------------
SELECT
    l.request_session_id            AS session_id,
    DB_NAME(l.resource_database_id) AS database_name,
    OBJECT_NAME(l.resource_associated_entity_id,
                l.resource_database_id) AS table_name,
    l.request_mode,                 -- S or X at OBJECT level
    l.request_status,               -- GRANT / WAIT / CONVERT
    s.login_name,
    s.host_name,
    s.program_name,
    s.open_transaction_count
FROM sys.dm_tran_locks AS l
LEFT JOIN sys.dm_exec_sessions AS s
    ON s.session_id = l.request_session_id
WHERE l.resource_type = 'OBJECT'
  AND l.request_mode IN ('S', 'X')  -- IX / IS intent locks are normal
  AND l.request_session_id > 50
ORDER BY l.request_session_id;

-- 3) LOCK_ESCALATION setting per table (current database) -------------------
SELECT
    SCHEMA_NAME(schema_id) AS schema_name,
    name                   AS table_name,
    lock_escalation_desc   -- TABLE (default) / AUTO / DISABLE
FROM sys.tables
WHERE lock_escalation_desc <> 'TABLE'   -- only non-default settings
ORDER BY schema_name, table_name;

-- Notes:
-- * Escalation threshold: a single statement acquiring at least
--   5,000 locks on a single table or index. If conflicting locks
--   prevent escalation, the engine retries every 1,250 new locks.
-- * Row/key locks escalate directly to a table lock (or partition /
--   HoBT with LOCK_ESCALATION = AUTO on a partitioned table).
--   There is no page-level escalation.
-- * One statement can hold more than one lock per row (table plus
--   each index), so batch well below 5,000 rows, not exactly at it.
-- * LOCK_ESCALATION = DISABLE prevents escalation in most cases but
--   keeps every fine lock in memory - watch for error 1204.
