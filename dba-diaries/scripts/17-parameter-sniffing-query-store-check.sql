/*
DBA Diaries #9 - Script 17: Parameter sniffing Query Store check
Diagnostic only. No plan forcing, no hint changes.

What it proves:
- Queries with multiple plans in Query Store and large duration / reads
  spread between plans. Durable across restart, unlike plan cache.

What it does NOT prove:
- Multiple plans alone is not proof of parameter sniffing. Statistics,
  index, compatibility-level or SET-option changes also create new plans.
  Compare the plans and compiled vs runtime parameter values before fixing.
- Requires Query Store enabled and capturing in this database
  (SQL Server 2016+; on by default for new databases in SQL Server 2022
  and Azure SQL Database - check, do not assume).
*/

-- 1. Is Query Store actually capturing here?
SELECT
    actual_state_desc,
    desired_state_desc,
    readonly_reason,
    current_storage_size_mb,
    max_storage_size_mb,
    query_capture_mode_desc
FROM sys.database_query_store_options;

-- 2. Same query, multiple plans, big spread = investigate first
WITH plan_stats AS
(
    SELECT
        q.query_id,
        q.object_id,
        p.plan_id,
        p.is_forced_plan,
        p.force_failure_count,
        p.last_force_failure_reason_desc,
        SUM(rs.count_executions) AS executions,
        CAST(SUM(rs.avg_duration * rs.count_executions)
             / NULLIF(SUM(rs.count_executions), 0) / 1000.0 AS decimal(18,1)) AS avg_duration_ms,
        CAST(MIN(rs.min_duration) / 1000.0 AS decimal(18,1)) AS min_duration_ms,
        CAST(MAX(rs.max_duration) / 1000.0 AS decimal(18,1)) AS max_duration_ms,
        CAST(SUM(rs.avg_logical_io_reads * rs.count_executions)
             / NULLIF(SUM(rs.count_executions), 0) AS decimal(18,1)) AS avg_logical_reads,
        MAX(rs.max_logical_io_reads) AS max_logical_reads
    FROM sys.query_store_query AS q
    JOIN sys.query_store_plan AS p
        ON p.query_id = q.query_id
    JOIN sys.query_store_runtime_stats AS rs
        ON rs.plan_id = p.plan_id
    GROUP BY
        q.query_id, q.object_id, p.plan_id, p.is_forced_plan,
        p.force_failure_count, p.last_force_failure_reason_desc
)
, counted AS
(
    SELECT *, COUNT(*) OVER (PARTITION BY query_id) AS plan_count_for_query
    FROM plan_stats
)
SELECT TOP (50)
    ps.query_id,
    OBJECT_NAME(ps.object_id) AS object_name,
    ps.plan_count_for_query,
    ps.plan_id,
    ps.is_forced_plan,
    ps.force_failure_count,
    ps.last_force_failure_reason_desc,
    ps.executions,
    ps.avg_duration_ms,
    ps.min_duration_ms,
    ps.max_duration_ms,
    ps.avg_logical_reads,
    ps.max_logical_reads,
    qt.query_sql_text
FROM counted AS ps
JOIN sys.query_store_query AS q
    ON q.query_id = ps.query_id
JOIN sys.query_store_query_text AS qt
    ON qt.query_text_id = q.query_text_id
WHERE ps.plan_count_for_query > 1
ORDER BY ps.query_id, ps.avg_duration_ms DESC;

/*
Emergency option only, after comparing plans - NOT executed by this script:
EXEC sys.sp_query_store_force_plan @query_id = <query_id>, @plan_id = <good_plan_id>;
Review forced plans regularly. A forced plan does not adapt as data grows,
and forcing can flip pain from big parameter values to small ones.
Unforce with sys.sp_query_store_unforce_plan when the root-cause fix ships.
*/
