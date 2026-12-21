-- DBA Diaries #2: Log space usage (run in target database)
SELECT
    DB_NAME() AS DatabaseName,
    total_log_size_in_bytes/1024/1024 AS TotalLogMB,
    used_log_space_in_bytes/1024/1024 AS UsedLogMB,
    used_log_space_in_percent AS UsedLogPercent
FROM sys.dm_db_log_space_usage;
-- Also: DBCC SQLPERF(LOGSPACE);
