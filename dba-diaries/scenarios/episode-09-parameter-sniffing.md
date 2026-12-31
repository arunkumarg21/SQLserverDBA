# DBA Diaries #9: SQL Server Parameter Sniffing — Same Procedure, 1 Second and 15 Minutes

Common scenario (not a claimed personal incident): application team reports the application is not responding for 15 minutes, incident open in queue, asks DBA to check. Same stored procedure ran in 1 second yesterday. No deployment, no index drop.

## Cheat code — P-A-R rule

- **P** = Parameter Compiled Value vs Parameter Runtime Value in the actual plan.
- **A** = Average hides the truth. Check min vs max logical reads / duration spread.
- **R** = RECOMPILE test with the same slow value. Fast again = parameter-sensitive plan proved.

Thumb rule: **First caller writes the plan for everyone.**

## Mechanism

1. Parameter sniffing is designed behaviour, not a bug. At compile time the optimizer uses the incoming parameter value with the statistics histogram to estimate rows, builds a plan and caches it for reuse.
2. Skew triggers pain: small value (10 orders) wants index seek + key lookup; big value (2,00,000 orders) wants scan + hash join. One cached plan cannot be right for both.
3. Memory grant follows the estimate: underestimate can spill to tempdb, overestimate wastes grant memory other queries wait for.
4. SSMS local-variable test uses density-based average estimate; procedure parameters are sniffed. Different estimate, different plan — SSMS fast does not prove application path fast. Plan-affecting SET options (commonly ARITHABORT) can also produce separate cached plans.
5. Clearing plan cache is not a fix: next first caller decides again and everything recompiles.
6. SQL Server 2022 / Azure SQL, compatibility level 160: Parameter Sensitive Plan (PSP) optimization can cache multiple plan variants for one parameterized statement. A dispatcher plan routes by cardinality range to query variants; up to 3 at-risk predicates are evaluated. Check eligibility and Query Store visibility; do not assume it fixed every case.

## Scenarios

1. Fast in SSMS, slow from application — compiled value + SET options first.
2. Fast all week, slow after restart / statistics update / failover — new first caller, new plan.
3. One big customer / month-end date slow, others fast — skew, seek plan reused.
4. Small values slow after fixing big value — problem flipped, not solved.
5. Query Store: same query_id, 2+ plans, huge spread — compare plans before fixing.

## Example solution — choose by workload

1. `OPTION (RECOMPILE)` — fresh plan for actual value each execution, plan not cached. Good for infrequent, wide-varying values. Cost: compile CPU every execution; risky for high-throughput procedures.
2. `OPTION (OPTIMIZE FOR (@CustomerId = typical_value))` — one representative value, stable plan for most calls.
3. `OPTION (OPTIMIZE FOR UNKNOWN)`, local-variable masking, or `USE HINT('DISABLE_PARAMETER_SNIFFING')` — average-density plan for all values. Only good if average plan also survives big values.
4. Query Store forced plan (`sys.sp_query_store_force_plan`) — emergency stopgap without code change. Review regularly; forced plan does not adapt as data grows, check `force_failure_count` / `last_force_failure_reason_desc`.
5. Root cause: index for big-value path, statistics maintenance, branch procedure for big vs small values.

## How to avoid

1. Release-test with small, typical and biggest parameter values.
2. Review Query Store high-variation / regressed queries weekly.
3. Never declare a procedure fast from a local-variable test alone.
4. Do not blanket-add RECOMPILE; compile CPU storm risk.
5. Watch first executions after statistics update, index rebuild, failover.

## Recommended notes

1. Prove first (RECOMPILE test + compiled vs runtime value), fix second.
2. Test both small and big values after every hint — fixes flip pain.
3. Uniform data: sniffing helps via plan reuse. Skew is what makes it hurt.

## Scripts

- `scripts/16-parameter-sniffing-plan-cache-check.sql` — diagnostic: cached statements with max/min logical-reads spread ≥10x. Does not show compiled parameter value; plan cache history is lost on restart/eviction.
- `scripts/17-parameter-sniffing-query-store-check.sql` — diagnostic: Query Store state + multi-plan queries with duration/reads spread. Multiple plans alone is not proof; compare plans first. Force-plan command shown commented only, never executed by the script.

## Personal lines

[Arun — your 1-2 personal lines here]

## Lesson

SQL Server did not become slow. It faithfully reused a plan built for somebody else's parameter.

## Microsoft validation sources

- Parameter Sensitive Plan optimization (SQL Server 2022+, dispatcher plan, query variants, up to 3 predicates): https://learn.microsoft.com/et-ee/sql/relational-databases/performance/parameter-sensitive-plan-optimization?view=sql-server-ver16
- Query hints — OPTIMIZE FOR / OPTIMIZE FOR UNKNOWN average selectivity, RECOMPILE: https://learn.microsoft.com/lt-lt/sql/t-sql/queries/hints-transact-sql-query?view=aps-pdw-2016-au7
- Parameter-sensitive plan workarounds and trade-offs (RECOMPILE CPU, OPTIMIZE FOR, UNKNOWN density, DISABLE_PARAMETER_SNIFFING, PSP compat 160): https://learn.microsoft.com/en-us/azure/azure-sql/database/identify-query-performance-issues
- sys.dm_exec_query_stats columns (execution_count, worker/elapsed microseconds, min/max logical reads, plan_handle): https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-query-stats-transact-sql?view=sql-server-ver17
