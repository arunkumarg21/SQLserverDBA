# DBA Diaries #8: SQL Server RCSI — Readers Should Not Wait for Writers

## The call
Application team: "Application is slow since 20 minutes. Incident is open in queue. Can you please check and let me know?"

First check: are readers waiting for writers (R-W), or writers waiting for writers (W-W)?

## Thumb rule — R-W rule
- Reader-Writer blocking: RCSI helps.
- Writer-Writer blocking: RCSI does not fix.

## Mechanism
- `READ_COMMITTED_SNAPSHOT` is a database setting that changes READ COMMITTED reads to use row versions: statement-level consistency as of statement start, no shared-lock waiting for ordinary reads.
- SNAPSHOT isolation is transaction-level consistency as of first read; updating a row changed since can raise error 3960. RCSI does not raise 3960.
- Version store: tempdb, or the user database persistent version store (PVS) when Accelerated Database Recovery (ADR) is ON.
- Up to 14 extra bytes of versioning information on inserted/modified rows; page splits possible on full pages.
- Long open transactions prevent version cleanup; version store grows while writes continue.
- Writers still take X locks and block each other. NOLOCK still does dirty reads after RCSI is ON.
- Azure SQL Database: RCSI ON by default for new databases. On-premises SQL Server: OFF by default.
- Enabling: `ALTER DATABASE [YourDB] SET READ_COMMITTED_SNAPSHOT ON;` requires no other active connections to that database except the one running the command; single-user mode is not required. `WITH ROLLBACK IMMEDIATE` disconnects other sessions — deliberate use only, maintenance window, after sizing and application testing.
- Test read-then-write / queue logic that relied on blocking; it may need UPDLOCK / READPAST.

## Scenarios
1. Report SELECT blocked by long UPDATE — RCSI candidate.
2. UPDATE blocked by UPDATE — fix transaction/index/batch, not RCSI.
3. tempdb growing after RCSI — oldest open transaction holding versions.
4. Read-then-write/queue double-processing after RCSI — test, UPDLOCK/READPAST path.
5. NOLOCK everywhere — dirty reads; RCSI gives committed versions, remove hints deliberately.

## Scripts (diagnostic only, no KILL, no blind ALTER)
- `14-rcsi-status-and-version-store.sql` — sys.databases flags, sys.dm_tran_version_store_space_usage, tempdb file space.
- `15-rcsi-oldest-transactions-holding-versions.sql` — sys.dm_tran_active_snapshot_database_transactions joined to sys.dm_exec_sessions.

## How to avoid
1. Size version store and test the application before enabling; not a panic switch.
2. Short transactions, quick commits, no user wait inside a transaction.
3. Index UPDATE/DELETE predicates; touch only needed rows.
4. Batch large updates (e.g. 1,000 rows) to avoid lock escalation.
5. Remove NOLOCK; use committed versions.
6. Monitor version store size and oldest open transaction daily.

## Lesson
Remove reader-writer waiting. Do not use RCSI to hide a writer-writer problem.
