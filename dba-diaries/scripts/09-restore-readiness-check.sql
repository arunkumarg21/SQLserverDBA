/*
DBA Diaries #5 - Restore readiness check
Diagnostic only. No restore is performed.

Set database and target restore time.
Example: yesterday 10:40 AM recovery point.
*/
DECLARE @DatabaseName sysname = N'YourDatabase';
DECLARE @RestorePoint datetime2 = DATEADD(DAY, -1, CAST(CAST(GETDATE() AS date) AS datetime2)) + CAST('10:40:00' AS time);
-- Or set exact: DECLARE @RestorePoint datetime2 = '2026-12-25T10:40:00';

DECLARE @FullFinish datetime2, @FullLastLsn numeric(25,0), @LastLogFinish datetime2, @LastLogLastLsn numeric(25,0);

SELECT TOP (1)
    @FullFinish = backup_finish_date,
    @FullLastLsn = last_lsn
FROM msdb.dbo.backupset
WHERE database_name = @DatabaseName
  AND type = 'D'                    -- D full
  AND is_copy_only = 0
  AND backup_finish_date <= @RestorePoint
ORDER BY backup_finish_date DESC;

SELECT
    @LastLogFinish = MAX(backup_finish_date),
    @LastLogLastLsn = MAX(last_lsn)
FROM msdb.dbo.backupset
WHERE database_name = @DatabaseName
  AND type = 'L'                    -- L log
  AND backup_finish_date >= @FullFinish;

-- Gap check: each log must start at or before previous log end LSN
;WITH logs AS (
    SELECT first_lsn, last_lsn, backup_finish_date,
           LAG(last_lsn) OVER (ORDER BY first_lsn, backup_finish_date) AS prev_last_lsn
    FROM msdb.dbo.backupset
    WHERE database_name = @DatabaseName
      AND type = 'L'
      AND backup_finish_date >= @FullFinish
      AND backup_start_date <= @RestorePoint
)
SELECT @DatabaseName AS DatabaseName,
       @RestorePoint AS RequestedRestorePoint,
       @FullFinish AS FullBackupFinish,
       @LastLogFinish AS LastAvailableLogFinish,
       CASE
         WHEN @FullFinish IS NULL THEN 'NOT READY: No full backup before restore point'
         WHEN EXISTS (SELECT 1 FROM logs WHERE prev_last_lsn IS NOT NULL AND first_lsn > prev_last_lsn)
              THEN 'NOT READY: Log chain gap found - missing log backup'
         WHEN @LastLogFinish IS NULL OR @LastLogFinish < @RestorePoint
              THEN 'NOT READY: Log backups do not reach restore point'
         ELSE 'READY: Backup chain available - restore should succeed to requested point, subject to file, space, path and TDE key checks'
       END AS RestoreReadiness;

-- Detail list to verify visually
SELECT bs.type AS backup_type, bs.backup_start_date, bs.backup_finish_date,
       bs.first_lsn, bs.last_lsn, bs.has_backup_checksums,
       bmf.physical_device_name
FROM msdb.dbo.backupset AS bs
JOIN msdb.dbo.backupmediafamily AS bmf ON bmf.media_set_id = bs.media_set_id
WHERE bs.database_name = @DatabaseName
  AND bs.backup_finish_date >= @FullFinish
  AND bs.backup_start_date <= @RestorePoint
ORDER BY bs.backup_finish_date;
/*
Limits: msdb history only. Does not prove files still exist on disk,
space/path/permissions, or TDE certificate availability.
Differential backup path not selected in this simple version.
Final proof is test restore.
*/
