-- DBA Diaries #2: AG send / redo queues
SELECT
    ag.name AS AGName,
    ar.replica_server_name,
    ars.role_desc,
    ars.synchronization_health_desc,
    DB_NAME(drs.database_id) AS DatabaseName,
    drs.synchronization_state_desc,
    drs.log_send_queue_size,
    drs.redo_queue_size,
    drs.log_send_rate,
    drs.redo_rate,
    drs.last_commit_time
FROM sys.dm_hadr_database_replica_states drs
JOIN sys.availability_groups ag ON ag.group_id = drs.group_id
JOIN sys.availability_replicas ar ON ar.replica_id = drs.replica_id
JOIN sys.dm_hadr_availability_replica_states ars ON ars.replica_id = drs.replica_id
ORDER BY ag.name, DatabaseName, ar.replica_server_name;
