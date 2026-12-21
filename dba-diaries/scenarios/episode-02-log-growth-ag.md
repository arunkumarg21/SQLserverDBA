DBA Diaries #2

A resource called me with a strange challenge.

"Arun, log backups are running every 15 minutes. Still the transaction log is growing very fast. Why is it not shrinking?"

Good question. Most people think log backup = log space released. Not always.

This database was in Always On Availability Group, synchronous commit.

Scenario 1: Secondary is slow
Primary commits, but secondary is busy with reporting queries. Redo queue grows. Log cannot truncate.
Check: redo queue size, secondary CPU.

Scenario 2: Open transaction
One session opened a transaction and went idle. Log backup runs, but that portion cannot be reused.
Check: oldest open transaction, session status.

Scenario 3: Log reuse wait
log_reuse_wait_desc shows AVAILABILITY_REPLICA. Means AG is holding the log, not backup failure.
Check: log send queue, replica health, connection state.

Scenario 4: Large transaction
One big delete/update without batching fills log faster than backups can clear.
Check: top log-consuming transaction, batch size.

My recommended notes:
1. Don't shrink log file blindly — fix root cause first
2. Monitor send queue + redo queue daily, not only backup success
3. Keep readable secondary workload separate from critical AG
4. Alert on log % used + log reuse wait, not only disk full
5. Batch large DML operations

Lesson: Backups don't truncate what the Availability Group hasn't hardened yet. Your log is only as free as your slowest secondary.

Fellow DBAs, which scenario have you faced most?

#DBADiaries #SQLServer #AlwaysOn #DBA #Database
