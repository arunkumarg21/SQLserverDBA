# DBA Diaries #6 — SQL Server Deadlock vs Blocking

Application team calls: "Application is not responding, can you please check from database standpoint?"

First question I ask: did anyone get error 1205?

**Cheat code:** 1205 = deadlock. No 1205, only waiting = blocking first check.
That is a practical first check, not final proof. Proof is the blocking chain for blocking, and the deadlock graph for deadlock.

## Practical meaning

- **Blocking is a queue.** One session holds a lock, others wait behind it. When the head blocker commits or rolls back, the queue moves. Find the head blocker, not the victims waiting behind it.
- **Deadlock is a circle.** Session A holds row 1 and wants row 2. Session B holds row 2 and wants row 1. Nobody can move. SQL Server detects the circle, chooses one victim, rolls it back with error 1205, and the other session continues.
- Deadlock is not a database hang. It is a circular wait, proven by error 1205 and the deadlock graph.
- Blocking is proven by `blocking_session_id` in `sys.dm_exec_requests`.

In my troubleshooting, first I do not kill blindly. I check 1205, blocking chain and deadlock graph, then only decide.

Consider this: evidence first, before kill or code change.

## Scenarios I check

1. Two modules update the same tables in opposite order — classic cycle.
2. Read-then-update the same row in two sessions — both try to upgrade their lock, deadlock.
3. Missing index — an update scans and locks many rows, collision chance is high.
4. Sleeping / long open transaction — that is blocking first, not automatically deadlock.
5. Frequent 1205 at the same time daily — capture the deadlock graph, do not guess.

## Example solution

### Blocking, happening now
Run `scripts/10-blocking-chain-now.sql`.

- Result set 1: blocked sessions, `blocking_session_id`, `wait_type`, wait seconds, `wait_resource`, SQL text.
- Result set 2: head blocker(s) — blocking others, not blocked themselves. A head blocker can be sleeping with an open transaction, so it may not appear in `sys.dm_exec_requests`. That is why the script also checks `sys.dm_exec_sessions`.

### Deadlock, already happened
Run `scripts/11-deadlock-graph-system-health.sql`.

- Reads `xml_deadlock_report` events from the `system_health` Extended Events ring buffer.
- Read `victim-list` (who was rolled back), `process-list` (sessions and queries), `resource-list` (who owned what, who waited for what).
- Ring buffer is limited and rolls over. For long retention, use a dedicated Extended Events session to a file.
- Azure SQL Database is different: `database_xml_deadlock_report` with database-scoped DMVs. Do not mix.

### Fix pattern
- Same access order in every module.
- Short transactions — do not hold locks while waiting for user input or another system.
- Proper / covering index, so updates touch only needed rows.
- `UPDLOCK` for read-then-update patterns, where suitable.
- Retry the whole transaction on error 1205 in the application, with a limit and small delay. Retry only where the operation is safe to repeat.

## Tables / DMVs explained

| DMV | What it tells you |
|---|---|
| `sys.dm_exec_requests` | Executing requests now. `blocking_session_id <> 0` means blocked now; `0` means not blocked. |
| `sys.dm_exec_sessions` | All sessions, including sleeping. `open_transaction_count` exposes a sleeping blocker. |
| `sys.dm_exec_connections` | Connection details and most recent SQL handle for a session. |
| `sys.dm_tran_locks` | Optional detail: lock mode, status and resource held or requested by a session. |
| `sys.dm_xe_sessions` / `sys.dm_xe_session_targets` | Extended Events sessions and targets, used here to read the `system_health` ring buffer. |

## Recommended notes

- KILL is not the first step for deadlock — SQL Server already chose a victim.
- For blocking, killing the head blocker is a business decision. Rollback cost and time matter.
- `DEADLOCK_PRIORITY` can protect a critical session from being chosen as victim, but it does not fix the cycle.
- RCSI can reduce reader-writer blocking. Test the impact. It is not magic for writer-writer deadlock.
- Capture the graph before changing code or indexes. Evidence first.

## WAIT rule

- **W** — Who waits for whom? (`blocking_session_id` / deadlock graph)
- **A** — Access order same everywhere?
- **I** — Index scope: only needed rows, or a scan locking many?
- **T** — Transaction short, and retry 1205 safely in the application?

## Basic questions, answered simply

**Deadlock means what?**
Two sessions waiting for each other in a circle. Nobody can move. SQL Server selects one victim, rolls it back with error 1205, the other continues.

**Blocking vs deadlock?**
Blocking is a queue — head blocker finishes, queue moves. Deadlock is a circle — one victim must be rolled back.

**Is KILL the solution?**
For deadlock, no — a victim is already selected. For blocking, killing the head blocker is a business decision because rollback takes time.

**Is retry safe?**
Retry the whole transaction only, with limited attempts and a small delay, and only where repeating the operation is safe.

**Does RCSI solve it?**
It reduces reader-writer blocking. Writer-writer deadlock is still possible.

## References

- Microsoft: Understand and resolve SQL Server blocking problems — https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/performance/understand-resolve-blocking
- Microsoft Learn: Identify and resolve blocking and deadlocks — https://learn.microsoft.com/en-us/training/modules/optimize-database-performance/06-identify-resolve-blocking-deadlocks

Fellow DBAs, in your environment which comes more — long blocking queue, or frequent 1205 deadlock? How do you prove it before acting?
