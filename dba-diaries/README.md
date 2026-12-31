# DBA Diaries — SQL Server Scenarios & Useful Scripts

Real-world SQL Server DBA scenarios by Arunkumar Gunda, Database Engineer.
Each episode: conversation story, multiple scenarios, example solution, how to avoid, recommended notes, discussion question, diagnostic scripts.

## Episodes
- #1 The 2 AM Alert — database slow, first questions, blocking
- #2 Log growth despite log backups — Always On AG
- #3 Always On secondary redo queue
- #4 Blocking — Head Blocker
- #5 Backup Success, Restore Failed
- #6 Deadlock vs Blocking
- #7 Lock Escalation — 5K rule
- #8 RCSI — Readers Should Not Wait for Writers
- #9 Parameter Sniffing — Same Procedure, 10 Seconds and 4 Hours

## Scenarios
- scenarios/episode-02-log-growth-ag.md
- scenarios/episode-03-redo-queue.md
- scenarios/episode-04-blocking-head-blocker.md
- scenarios/episode-05-backup-success-restore-failed.md
- scenarios/episode-06-deadlock-vs-blocking.md
- scenarios/episode-07-lock-escalation.md
- scenarios/episode-08-rcsi.md
- scenarios/episode-09-parameter-sniffing.md

## Scripts
- scripts/01-log-reuse-wait.sql
- scripts/02-ag-send-redo-queues.sql
- scripts/03-oldest-open-transaction.sql
- scripts/04-blocking-head-blocker.sql
- scripts/05-log-space-usage.sql
- scripts/06-ag-redo-queue-trend.sql
- scripts/07-ag-blocked-redo.sql
- scripts/08-backup-chain-check.sql
- scripts/09-restore-readiness-check.sql
- scripts/10-blocking-chain-now.sql
- scripts/11-deadlock-graph-system-health.sql
- scripts/12-lock-escalation-check.sql
- scripts/13-lock-escalation-xe.sql
- scripts/14-rcsi-status-and-version-store.sql
- scripts/15-rcsi-oldest-transactions-holding-versions.sql
- scripts/16-parameter-sniffing-plan-cache-check.sql
- scripts/17-parameter-sniffing-query-store-check.sql

Diagnostic scripts only. Review before production. No server/customer names.
