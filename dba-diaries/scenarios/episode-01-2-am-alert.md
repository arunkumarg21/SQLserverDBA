# DBA Diaries #1: The 2 AM Alert — Lessons From the Database Trenches

Application slow alert. First questions before action: who is waiting, blocking chain, head blocker, open transaction, recent change.

Lesson: A good DBA doesn't react fast. He responds smart — check queues, trend and waits, then act.

Scripts: 03-oldest-open-transaction.sql, 04-blocking-head-blocker.sql, 10-blocking-chain-now.sql
