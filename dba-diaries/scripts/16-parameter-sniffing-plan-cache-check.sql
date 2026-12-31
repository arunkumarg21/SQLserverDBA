/*
DBA Diaries #9 - Script 16: Parameter sniffing plan-cache check
Diagnostic only. No DBCC, no cache clear, no plan forcing.

What it proves:
- Cached statements where min vs max logical reads / elapsed time spread is huge.
  Same plan, very different cost per execution = parameter-sensitive suspect.

What it does NOT prove:
- It does not show which parameter value compiled the plan.
  For that, open the actual execution plan and compare
  Parameter Compiled Value vs Parameter Runtime Value.
- Plan cache only: after restart / eviction / recompile, history is gone.
  Use script 17 (Query Store) for durable history.

Notes:
- worker/elapsed times in sys.dm_exec_query_stats are microseconds.
- Run in the database context you want to inspect; results are instance-wide
  for cached plans, statement text shows the object where available.
*/

SELECT TOP (50)
    qs.execution_count,
    qs.creation_time,
    qs.last_execution_time,
    qs.min_logical_reads,
    qs.max_logical_reads,
    CAST(qs.total_logical_reads * 1.0 / NULLIF(qs.execution_count, 0) AS decimal(18,1)) AS avg_logical_reads,
    CASE WHEN qs.min_logical_reads > 0
         THEN CAST(qs.max_logical_reads * 1.0 / qs.min_logical_reads AS decimal(18,1))
    END AS max_to_min_reads_ratio,
    qs.min_elapsed_time / 1000 AS min_elapsed_ms,
    qs.max_elapsed_time / 1000 AS max_elapsed_ms,
    CAST(qs.total_elapsed_time * 1.0 / NULLIF(qs.execution_count, 0) / 1000 AS decimal(18,1)) AS avg_elapsed_ms,
    qs.min_worker_time / 1000 AS min_cpu_ms,
    qs.max_worker_time / 1000 AS max_cpu_ms,
    DB_NAME(st.dbid) AS database_name,
    OBJECT_NAME(st.objectid, st.dbid) AS object_name,
    SUBSTRING(
        st.text,
        (qs.statement_start_offset / 2) + 1,
        ((CASE qs.statement_end_offset
              WHEN -1 THEN DATALENGTH(st.text)
              ELSE qs.statement_end_offset
          END - qs.statement_start_offset) / 2) + 1
    ) AS statement_text,
    qp.query_plan
FROM sys.dm_exec_query_stats AS qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS st
CROSS APPLY sys.dm_exec_query_plan(qs.plan_handle) AS qp
WHERE qs.execution_count >= 10
  AND qs.max_logical_reads >= 10000
  AND qs.min_logical_reads > 0
  AND qs.max_logical_reads >= qs.min_logical_reads * 10
ORDER BY max_to_min_reads_ratio DESC, qs.max_logical_reads DESC;

/*
Next step for a suspect statement:
1. Execute the procedure with the slow parameter value, actual plan ON.
2. In plan properties / XML ParameterList, compare
   ParameterCompiledValue vs ParameterRuntimeValue.
3. Test the same slow value with OPTION (RECOMPILE) in a test copy.
   Fast again = parameter-sensitive cached plan proved.
4. Only then choose RECOMPILE / OPTIMIZE FOR / OPTIMIZE FOR UNKNOWN /
   Query Store forced plan / index-statistics root-cause fix.
*/
