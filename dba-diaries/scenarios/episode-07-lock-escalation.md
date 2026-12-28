# DBA Diaries #7: SQL Server Lock Escalation — When Row Locks Become a Table Lock

## Practical meaning

"Database is hung. Everyone is waiting."

Sometimes the database is not hung. One large statement took so many
row/page/key locks that SQL Server converted them into one table lock
(or a partition/HoBT lock where configured). Every other session that
needs that table now queues behind a single session.

Lock escalation is not a bug. Each lock consumes lock-manager memory.
Escalation trades many fine locks for one coarse lock, reducing system
overhead while increasing the chance of concurrency contention.

## Basic questions, answered

**What exactly escalates?**
The intent lock on the table converts to the corresponding full lock —
for example IX (intent exclusive) becomes X (exclusive), or IS becomes S.
Once escalation succeeds, the lower-granularity locks held by that
transaction on the heap/index are released.

**At what point?**
The 5K rule: a single Transact-SQL statement acquiring at least 5,000
locks on a single table or index triggers escalation. Escalation can
also trigger when total locks in the instance exceed memory or
configuration thresholds.

**Does crossing 5,000 always mean an instant table lock?**
No. If conflicting locks held by other transactions prevent escalation,
the engine retries after every additional 1,250 locks acquired. The
statement continues with fine locks in the meantime.

**Does it escalate row → page → table?**
No. Row and key-range locks escalate directly to table locks. There is
no page-level escalation step.

**Is an IX lock on the table proof of escalation?**
No. IX is a normal intent lock: it only says "I hold, or will hold,
exclusive locks below this level." Suspect escalation when the head
blocker holds an OBJECT-level lock in S or X mode — and even then,
confirm with the `lock_escalation` Extended Events event, because an
explicit table lock (for example TABLOCK) can look similar.

**Does the ROWLOCK hint prevent escalation?**
No. ROWLOCK influences the starting granularity; it does not disable
escalation.

**Is NOLOCK the fix for blocked readers?**
No. It trades blocking for dirty reads and possibly inconsistent
results. Fix the lock footprint instead.

## Scenarios

1. **Big purge in one statement.** A DELETE removing 100,000 old rows
   crosses 5,000 locks quickly, escalates to a table X lock, and blocks
   the application until it commits.
2. **UPDATE with no useful index.** The statement scans and locks far
   more rows than it finally changes. The real fix is the access path;
   batching alone still scans repeatedly.
3. **Escalation blocked by conflict.** Another session already holds a
   conflicting lock, so escalation fails and retries every 1,250 new
   locks. Blocking pattern looks different from a clean escalation.
4. **Partitioned table, whole table still blocked.** Default
   `LOCK_ESCALATION = TABLE` escalates to the table even when
   partitioned. `AUTO` escalates to the partition (HoBT) for
   partitioned tables — test the access pattern first, because
   partition-level escalation can introduce its own deadlocks.
5. **DISABLE used as a quick fix.** `LOCK_ESCALATION = DISABLE`
   prevents escalation in most cases for that table, but the lock
   manager must then track every fine lock. Memory pressure grows and
   error 1204 (cannot obtain a LOCK resource) becomes the risk.
   Stopgap for one measured table, not a server-wide design.

## Example solution

1. **Prove it before fixing it.** Check `sys.dm_tran_locks` for
   OBJECT-level S/X locks held by the head blocker
   (script `12-lock-escalation-check.sql`), and capture the
   `lock_escalation` Extended Events event during the blocking window
   (script `13-lock-escalation-xe.sql`). No escalation events at that
   time means escalation is not the cause — go back to head-blocker
   analysis (Episode #4 / script 10).
2. **Batch the large change.** Process in small batches, each its own
   transaction, well below 5,000 locks — for example 1,000 rows per
   batch. Locks release at every commit, and a failed batch is small
   to redo. The loop predicate must be falsified by the update/delete
   itself, or the loop never ends.
3. **Shrink the lock footprint.** Add or adjust indexes so the
   statement seeks the rows it changes instead of scanning. Keep
   transactions short; move non-database work outside the transaction.
4. **Tune LOCK_ESCALATION surgically, per table, after testing.**
   `TABLE` is the default. `AUTO` suits partitioned tables with
   partition-aligned work. `DISABLE` only where worst-case lock count
   and memory have been measured.

Batch pattern (illustrative — adapt table, predicate and batch size):

```sql
DECLARE @rows int = 1;

WHILE @rows > 0
BEGIN
    DELETE TOP (1000)
    FROM dbo.LogMessages
    WHERE LogDate < '20260101';

    SET @rows = @@ROWCOUNT;
END
```

Each iteration is its own transaction (autocommit), so locks are
released between batches. For UPDATE, the WHERE clause must exclude
rows already processed, for example `AND Status <> 'Archived'` with
`SET Status = 'Archived'`.

## Tables / DMVs to look at, explained simply

- `sys.dm_tran_locks` — every lock currently granted or waiting.
  `resource_type` tells the level (OBJECT = table, PAGE, KEY, RID,
  HOBT = partition). `request_mode` tells the mode (IX is normal
  intent; S/X at OBJECT level is the escalation suspect).
  `request_session_id` tells who holds it. This DMV can return a lot
  of rows on a busy instance — always aggregate or filter.
- `sys.dm_exec_requests` — who is blocked right now
  (`blocking_session_id <> 0`), joining back to the head blocker
  (Episode #6, script 10).
- `sys.tables.lock_escalation_desc` — the configured escalation
  setting per table in the current database: TABLE, AUTO or DISABLE.
  Check this before assuming defaults.
- Extended Events `sqlserver.lock_escalation` — the event that fires
  when escalation actually happens, with the reason (lock threshold
  vs memory threshold). This is evidence; DMVs alone are a snapshot.

## Recommended notes

- Microsoft's simplest and safest prevention: keep transactions short
  and reduce the lock footprint so thresholds are not exceeded.
- Batch below 5,000 locks per statement; leave headroom, do not aim
  exactly at the threshold — one statement can take more than one
  lock per row (table + indexes).
- Killing the head blocker rolls back the whole large transaction;
  rollback can take as long as the work did. It is a business decision.
- Do not disable escalation server-wide to stop blocking; you trade
  blocking for lock-memory failure (error 1204).
- Capture the escalation event before changing code, indexes or
  table settings. Evidence first.

## Thumb rule

**The 5K rule:** One statement, 5,000 locks on a single table or
index, whole-table risk. Batch below it.

## Discussion question

Fellow DBAs — in your environment, what caused escalation most:
purge jobs, missing index, or one big application update?

## Scripts

- `12-lock-escalation-check.sql` — lock counts by session/object,
  OBJECT-level S/X holders, and per-table LOCK_ESCALATION settings.
- `13-lock-escalation-xe.sql` — Extended Events session template to
  capture `lock_escalation` events and read them back.

## References (Microsoft)

- Lock Escalation (Database Engine) — thresholds, retry every 1,250
  locks, direct-to-table escalation, intent-to-full lock conversion.
- Resolve blocking problem caused by lock escalation (KB323630) —
  confirm with `lock_escalation` XE event; table-level S/X check;
  batching and indexing as prevention.
- sys.dm_tran_locks — resource types, request modes, permissions.
