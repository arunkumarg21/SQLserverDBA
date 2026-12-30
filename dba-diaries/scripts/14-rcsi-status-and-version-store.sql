/* DBA Diaries #8 - Script 14
   SQL Server RCSI: status + version store size
   Diagnostic only. No ALTER, no KILL.
   Run in master / any database context for sections 1-2.
   Section 3 reads tempdb file space. */

-- 1) Is RCSI / SNAPSHOT / ADR on, per database?
SELECT
    name,
    is_read_committed_snapshot_on,
    snapshot_isolation_state_desc,
    is_accelerated_database_recovery_on,
    compatibility_level
FROM sys.databases
WHERE database_id > 4
ORDER BY name;

-- 2) Version store reserved space by database (tempdb version store)
SELECT
    DB_NAME(database_id) AS database_name,
    reserved_space_kb,
    reserved_space_kb / 1024.0 AS reserved_mb
FROM sys.dm_tran_version_store_space_usage
ORDER BY reserved_space_kb DESC;

-- 3) How much of tempdb is version store right now?
SELECT
    SUM(version_store_reserved_page_count) * 8 / 1024.0 AS version_store_mb,
    SUM(unallocated_extent_page_count) * 8 / 1024.0 AS free_mb,
    SUM(total_page_count) * 8 / 1024.0 AS tempdb_total_mb
FROM tempdb.sys.dm_db_file_space_usage;

/* Enabling RCSI (do NOT run casually - maintenance window + testing first):
   ALTER DATABASE [YourDB] SET READ_COMMITTED_SNAPSHOT ON;
   Microsoft: no other active connections to that database except yours
   while this runs. Single-user mode is not required.
   WITH ROLLBACK IMMEDIATE disconnects other sessions - deliberate use only.
   With ADR ON, row versions live in the user database persistent
   version store (PVS), not tempdb - monitor that database's growth too. */
