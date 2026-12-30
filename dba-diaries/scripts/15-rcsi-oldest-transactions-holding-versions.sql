/* DBA Diaries #8 - Script 15
   SQL Server RCSI: oldest transactions holding row versions
   Diagnostic only. No KILL. Identify first, decide with the app team.
   A long open transaction stops version-store cleanup, so tempdb
   (or the ADR persistent version store) keeps growing while writes continue. */

SELECT TOP (20)
    t.session_id,
    t.transaction_id,
    t.elapsed_time_seconds,
    t.is_snapshot,
    t.max_version_chain_traversed,
    t.average_version_chain_traversed,
    s.login_name,
    s.host_name,
    s.program_name,
    s.status,
    s.open_transaction_count,
    s.last_request_start_time,
    s.last_request_end_time
FROM sys.dm_tran_active_snapshot_database_transactions AS t
LEFT JOIN sys.dm_exec_sessions AS s
    ON s.session_id = t.session_id
ORDER BY t.elapsed_time_seconds DESC;

/* How to read it:
   - Longest elapsed_time_seconds = prime suspect for version-store growth.
   - Sleeping session + open_transaction_count > 0 = open transaction
     waiting for the application. That still holds versions.
   - is_snapshot = 1 is SNAPSHOT isolation; RCSI transactions also appear.
   Do not scan sys.dm_tran_version_store on a busy server - it returns
   a row per version record. Use script 14 for size instead. */
