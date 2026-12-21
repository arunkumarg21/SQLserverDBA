-- DBA Diaries #2: Oldest open transactions
SELECT
    s.session_id, s.login_name, s.host_name, s.program_name,
    t.transaction_begin_time,
    DATEDIFF(MINUTE, t.transaction_begin_time, SYSDATETIME()) AS AgeMinutes,
    DB_NAME(dt.database_id) AS DatabaseName,
    dt.database_transaction_log_bytes_used
FROM sys.dm_tran_active_transactions t
JOIN sys.dm_tran_session_transactions st ON st.transaction_id = t.transaction_id
JOIN sys.dm_exec_sessions s ON s.session_id = st.session_id
LEFT JOIN sys.dm_tran_database_transactions dt ON dt.transaction_id = t.transaction_id
ORDER BY t.transaction_begin_time;
