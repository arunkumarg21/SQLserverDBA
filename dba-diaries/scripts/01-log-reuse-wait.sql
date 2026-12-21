-- DBA Diaries #2: What is holding the transaction log?
SELECT name, recovery_model_desc, log_reuse_wait_desc
FROM sys.databases
ORDER BY name;
