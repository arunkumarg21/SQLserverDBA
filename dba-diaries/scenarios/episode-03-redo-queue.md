# DBA Diaries #3: Always On Secondary Falling Behind — 18 GB Redo Queue

A DBA scenario came for analysis. Primary replica is fine, Always On secondary replica is falling behind: send queue only 120 KB, redo queue 18 GB. Log is reaching the secondary, but redo cannot apply the hardened log fast enough.

This is scenario analysis, not a claim about a specific production incident.

## Scenarios to check

1. Long-running readable-secondary query blocking redo when DDL needs a schema-modification lock, or reporting workload competing for CPU/IO
2. Secondary CPU/storage unable to keep redo rate with log generation
3. Large transaction, ETL, or index rebuild on primary generating log faster than secondary redo can apply it
4. Limited or single-threaded redo, depending on SQL Server version and parallel-redo thread availability

## Recommended notes

- Send queue = log not yet sent from primary; redo queue = hardened log on secondary not yet applied
- Check send queue, redo queue, and redo rate together — trend matters, not one snapshot
- Check redo waits, blocked redo, secondary CPU/disk latency, and long-running readable queries
- Large redo queue can extend failover time and RTO, even when send queue is small

## Scripts

- `scripts/02-ag-send-redo-queues.sql` — send/redo queues and rates
- `scripts/06-ag-redo-queue-trend.sql` — redo queue + secondary lag snapshot; repeat to see trend (`secondary_lag_seconds` is SQL Server 2016 and later, and shows 0 when data movement is suspended)
- `scripts/07-ag-blocked-redo.sql` — blocked redo on the secondary; diagnostic only, no KILL

Review scripts before running in production.
