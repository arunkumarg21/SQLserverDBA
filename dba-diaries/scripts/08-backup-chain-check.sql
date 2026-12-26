/*
DBA Diaries #5 - Backup success, restore failed
Diagnostic only: last full / differential / log backup per database,
with checksum flag and physical device. No restore is performed.

Backup types in msdb.dbo.backupset: D = full, I = differential, L = log.
Review first_lsn / last_lsn with RESTORE HEADERONLY when planning a
restore sequence: full, then differential (if any), then logs in order.
*/
SELECT
    bs.database_name,
    bs.type AS backup_type,          -- D full, I differential, L log
    bs.backup_start_date,
    bs.backup_finish_date,
    bs.first_lsn,
    bs.last_lsn,
    bs.database_backup_lsn,
    bs.has_backup_checksums,
    bs.is_copy_only,
    bmf.physical_device_name
FROM msdb.dbo.backupset AS bs
JOIN msdb.dbo.backupmediafamily AS bmf
    ON bmf.media_set_id = bs.media_set_id
WHERE bs.backup_finish_date >= DATEADD(DAY, -7, SYSDATETIME())
ORDER BY bs.database_name, bs.backup_finish_date DESC;

/*
Before a real restore, also check (replace the path):
RESTORE HEADERONLY   FROM DISK = N'D:\Backups\YourDb.bak';
RESTORE FILELISTONLY FROM DISK = N'D:\Backups\YourDb.bak';
RESTORE VERIFYONLY   FROM DISK = N'D:\Backups\YourDb.bak' WITH CHECKSUM;
-- VERIFYONLY does not restore and does not verify data structure.
-- Only a test restore proves the backup.
*/
