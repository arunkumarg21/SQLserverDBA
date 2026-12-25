# DBA Diaries #4: SQL Server Blocking — Find the Head Blocker, Not the Victims

"Database is slow. Many sessions are waiting."
My first question is not "Which query is slow?"
It is "Who is at the head of the blocking chain?"

In SQL Server, blocking happens when one session holds a lock and another session needs a conflicting lock on the same resource. The waiting sessions are often victims. The session blocking others, but not blocked itself, is the head blocker.

In complex environments, the same application runs from multiple Windows hosts and VMs, all connecting to one database and working on the same data. One session can complete its work but still hold locks, while the next session waits for the same rows. Business time is valuable — every second of blocking is application delay for users. Business does not accept locking and blocking delays — it costs time and money. That is where a DBA must act smartly, not react blindly.

One pattern I have faced: a session receives the data it needs, but its transaction is still open. The session goes to sleep waiting for the next application request on the same session, while its locks still hold the record, page or object other sessions need. If that next request never comes, or comes late, the open transaction ages and blocking continues. As DBAs, we need to identify these aged sleeping transactions, confirm the owner and impact, and close them safely.

## Scenarios I check

### Scenario 1: Sleeping session with an open transaction
The statement finished, but the transaction was never committed or rolled back, so its locks are still held. This session may not appear in `sys.dm_exec_requests` at all, because it has no active request.
Check: `sys.dm_exec_sessions` — `status`, `open_transaction_count`, `last_request_end_time`, login, host and program.

### Scenario 2: Long-running query or large update/delete
One active request holds locks while other sessions wait behind it.
Check: `sys.dm_exec_requests` — `blocking_session_id`, `wait_type`, `wait_time`, `wait_resource`, and the running statement.

### Scenario 3: Application behaviour inside a transaction
The application does not fetch all result rows, or waits for user input inside a transaction, keeping locks open longer than the business work needs.
Check: session status and open transaction count, plus which host/program the session comes from. Note that `host_name` is supplied by the client application and can be inaccurate.

### Scenario 4: Missing index or poor plan
The query touches many more rows than needed, so locks are held longer and wider, and more sessions collide on the same data.
Check: the blocking statement and its plan; fix the cause with indexes/plans that touch fewer rows.

## Recommended notes

- Start with `sys.dm_exec_requests`: `blocking_session_id`, `wait_type`, `wait_time` and `wait_resource` show who is waiting and on what. A `blocking_session_id` of 0 or NULL means the request is not blocked (or the blocker cannot be identified); negative values are special cases, not session IDs.
- `LCK_M_*` wait types point to lock waits — check which lock mode is being requested.
- The head blocker may not appear in `sys.dm_exec_requests` if it is sleeping; check `sys.dm_exec_sessions` for status, `open_transaction_count`, login, host and program.
- Do not rush to KILL. KILL ends the session and rolls back its transaction; a long rollback can take time and blocking can continue until rollback completes. Confirm the head blocker and impact first, and involve the application owner where possible.
- Fix the cause, not only the chain: shorter transactions, commit/rollback discipline, and indexes/plans that touch fewer rows.

## Diagnostic script

[`scripts/04-blocking-head-blocker.sql`](../scripts/04-blocking-head-blocker.sql)

Diagnostic only — it does not KILL any session or change any state. It lists every blocked request together with the blocking sessions, flags the head blocker (`IsHeadBlocker = 1`), counts how many sessions each blocker holds up, and still shows a sleeping head blocker with its open transaction count and last request end time. For a sleeping session, the SQL shown is the most recent batch on the connection; the statement that took the locks may have run earlier in the same open transaction.

## Lesson

A good DBA doesn't react fast. He responds smart — find the head blocker, understand why it holds locks, then act.

Fellow DBAs, what is the first thing you check when you see a blocking chain — the longest waiter, or the head blocker?
