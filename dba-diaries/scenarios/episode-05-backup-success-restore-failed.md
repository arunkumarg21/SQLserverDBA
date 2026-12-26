𝗗𝗕𝗔 𝗗𝗶𝗮𝗿𝗶𝗲𝘀 #5: SQL Server Backup Success, Restore Failed — A Backup Is Not Proven Until It Restores

"Backup job succeeded."
That message gives confidence. But it is not proof.

A backup is only proven when we can restore it — to the right point, on the right server, within the time business expects. Until then, we have a file and a hope.

One common scenario: data is deleted at 10:42 AM and business asks recovery to 10:40 AM. Full backup is valid, log backups are running, every file passes VERIFYONLY — but one required log backup in the sequence is missing. Restore stops before the promised point. Backup success was green, recovery still failed.

Scenarios I check:
1. Backup file is incomplete or unreadable — the job wrote it, but media, network share or copy problems mean the restore cannot read the full backup set
2. Restore chain is broken — full backup is there, but a differential base or one log backup in the sequence is missing, so we cannot reach the recovery point we promised
3. Restore target is not ready — not enough disk space, wrong file paths, or permissions on the destination server stop the restore before it starts
4. Encryption key is missing — for a TDE-encrypted database, restoring on another server needs access to the certificate or asymmetric key used to encrypt it

Recommended notes:
- RESTORE VERIFYONLY checks that the backup set is complete and readable, and checks checksum if present on the media — but Microsoft is clear it does not verify the structure of the data inside the backup. It is a useful check, not a restore test
- Take backups WITH CHECKSUM where possible, so backup checksum validation is available at restore time; without a backup checksum, restore proceeds without that verification
- Check the chain, not only the last file: msdb backup history (backupset) and RESTORE HEADERONLY show backup type, dates and first/last LSN — full, then differential if any, then log backups in sequence
- Use RESTORE FILELISTONLY before a real restore to confirm logical file names, sizes and where files will go with MOVE
- Schedule a real test restore on a separate server or instance, and time it. Recovery time is part of the promise, not only backup success

Thumb rule before any restore: STOP — Space, Time, Order, Proof.
Space: target disk and file paths ready. Time: recovery point confirmed with business. Order: full, differential, logs in LSN sequence, no gap. Proof: HEADERONLY, FILELISTONLY, VERIFYONLY done, and test restore timed before real need.
No chain, no recovery promise.

Tables / checks to look, easy way:
- msdb.dbo.backupset — one row per backup: database, type D/I/L, start/finish time, first_lsn, last_lsn, checksum flag. This is main table
- msdb.dbo.backupmediafamily — physical file path for that backup
- msdb.dbo.backupfile — logical files inside backup, sizes
- RESTORE HEADERONLY — confirm file details and LSN before restore
- RESTORE FILELISTONLY — confirm logical names, size, MOVE paths
- RESTORE VERIFYONLY — file readable/checksum only, not full proof
Easy understanding: full backup is base, differential is shortcut from full, log backups are chain links. One link missing, point-in-time restore stops there.

Example solution for the missing-log scenario:
1. First check backup chain in msdb backupset — full, differential, then every log in LSN sequence, no gap
2. Search missing log file in other backup locations, third-party tool, ad-hoc backup path; if found, restore full WITH NORECOVERY, then logs in order, last log WITH STOPAT to 10:40 AM and RECOVERY
3. If missing log not found, restore only to last complete log point and inform business data loss window clearly; do not promise 10:40
4. Prevent repeat: one backup tool only for log chain, alert on missing/failed log backup, retention check, and weekly test restore with timing

Lesson: A good DBA doesn't trust a green tick. He proves the restore — chain, checksum, space, keys and time — before business needs it.

Fellow DBAs, when did you last test-restore your most critical database — and did it restore in the time you expected?

Diagnostic script on GitHub: [link after Arun approves upload]
