-- DBA Diaries #3: Always On redo queue + secondary lag snapshot
-- Run on primary or secondary. Repeat to see trend.
-- secondary_lag_seconds: SQL Server 2016 and later.
SELECT
    SYSDATETIME() AS SampleTime,
    ag.name AS AGName,
    ar.replica_server_name,
    ars.role_desc,
    DB_NAME(drs.database_id) AS DatabaseName,
    drs.synchronization_state_desc,
    drs.log_send_queue_size AS SendQueueKB,
    drs.redo_queue_size AS RedoQueueKB,
    drs.log_send_rate AS SendRateKBps,
    drs.redo_rate AS RedoRateKBps,
    drs.secondary_lag_seconds AS SecondaryLagSeconds,
    drs.last_hardened_time,
    drs.last_redone_time,
    drs.last_commit_time
FROM sys.dm_hadr_database_replica_states drs
JOIN sys.availability_groups ag ON ag.group_id = drs.group_id
JOIN sys.availability_replicas ar ON ar.replica_id = drs.replica_id
JOIN sys.dm_hadr_availability_replica_states ars ON ars.replica_id = drs.replica_id
ORDER BY ag.name, DatabaseName, ar.replica_server_name;
