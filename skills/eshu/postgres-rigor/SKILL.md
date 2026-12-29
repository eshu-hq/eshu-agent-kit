---
name: postgres-rigor
description: Use when editing storage/postgres/, *.sql, or internal/queue/, or reviewing Eshu Postgres SQL, schema DDL, transactions, locks, or fact_work_items queue claims, leases, and dead letters. Covers EXPLAIN/pg_stat evidence and index doctrine.
---

# Postgres Rigor

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths, `eshu-*` skill names (all renamed by now; see `skills/registry.md`), and eshu repo tooling (`scripts/`, `specs/`, `make`, `ci-gates`) resolve in the consuming repo checkout; adapter placeholders map in `templates/repo-overlay/eshu-adapter.md` (and the consumer repo overlay).

Use this skill for Eshu's relational truth: facts, queues, leases, status,
content, recovery, decisions, and schema. Postgres evidence must explain the
exact slow layer before any SQL, index, or transaction change.

Add `performance-rigor` for any measured SQL/index optimization or
before/after latency, throughput, bootstrap, or drain claim.

For a covered query family, follow `docs/internal/query-engineering.md` (kit mirror: `docs/eshu/query-engineering.md`).
Update its executable contract and run the linked production evidence runner.

## Required Classification

**Pre-Edit Checklist:** separate Postgres wait from app/graph work first; capture schema, existing indexes, and `EXPLAIN (ANALYZE, BUFFERS)`; prove query/lock semantics against live Postgres, not mocks.

Before proposing a fix, classify the symptom as one or more of:

- wrong SQL predicate or lifecycle semantics
- queue wait, lease contention, retry loop, or stale recovery state
- lock wait, blocked transaction, long transaction, or dead tuple pressure
- active query plan, broad scan, sort/hash spill, or poor cardinality estimate
- missing, duplicate, or write-amplifying index
- write amplification from high-churn status rows
- app/graph/Cypher/backend work outside Postgres selection and acknowledgement

Do not call a path "Postgres slow" until selection, claim, lock wait, handler
work, graph write, and completion/ack time are separated.

## Evidence To Gather

Capture only public-safe snippets when reporting outside the private session.

- owner flow, transaction boundary, retry boundary, and idempotency invariant
- exact SQL text or builder, predicates, ordering, limits, and expected row count
- `pg_stat_activity` grouped by state, wait event, age, and sanitized query
- blocking PIDs from `pg_blocking_pids`, plus ungranted `pg_locks`
- schema and existing indexes for every table in the predicate or join
- relation size, live/dead tuple estimates, seq/idx scan counters, vacuum state
- `EXPLAIN (ANALYZE, BUFFERS)` for read-only or safe bounded statements
- for mutating statements, use a fixture database; use `BEGIN`/`ROLLBACK`
  only for single-statement, trigger-free writes whose triggers and rules
  you have already read

If `pg_stat_statements` is unavailable, say so and use logs, focused timing, or
instrumentation instead of guessing.

## Hard Architectural Guardrails (Stop Rules)

Before adding a new index, CTE, trigger, or maintenance loop, **step back and
delete complexity** first (full details in
[pg18-and-guardrails.md](references/pg18-and-guardrails.md)):

- **Hot-table index cap:** ban new JSONB `payload->>` expression or trigram
  indexes on `fact_records`; on any table with `>15` indexes, keep the index
  count net-zero/net-negative (drop an unused index proven via
  `pg_stat_user_indexes`) or move the read to a typed read model.
- **Claim-path ceiling:** ban new CTEs, `NOT EXISTS` gates, or
  `nonCountingReducerRetryFailureClasses` entries in `claimReducerWorkBatchQuery`
  without proving why the gate cannot move upstream to enqueue/commit time.
  Explicitly ban runtime `LOCK TABLE ... IN EXCLUSIVE MODE`.
- **Row-trigger ban:** ban new row-level triggers on `fact_records`,
  `fact_work_items`, and `ingestion_scopes` (prefer one generation-level event
  per commit); any unavoidable cutover trigger must stay gated when its consumer
  defaults to `false`.
- **No ad-hoc maintenance loops:** every background backfill/repair loop MUST
  wire `StableKeyFillProbe`
  (`go/internal/storage/postgres/supply_chain_impact_stable_key_fill_pause.go`
  in the consuming `eshu` checkout: replica lag, `pg_stat_progress_create_index`,
  WAL budget, `statement_timeout`, bounded shutdown); adding a new standalone
  goroutine, dedicated lock pool, or bespoke cursor table requires a tracked
  waiver issue linked in the PR body naming its sunset trigger.
- **PG18 & partial-migration traps:**
  - `NOT VALID NOT NULL` still aborts MVCC `UPDATE` / `ON CONFLICT DO UPDATE`
    touching untouched columns on legacy `NULL` rows with `SQLSTATE 23502`
    (`ExecConstraints`). Any PR pausing/deferring a migration or constraint
    mid-sequence MUST enumerate every live DML writer (`INSERT`,
    `ON CONFLICT DO UPDATE`, `UPDATE`, `DELETE`), least-privilege role grant,
    and every repo-wide reader or retention query (`SELECT`, `WHERE`,
    `NOT EXISTS`, pruning/cleanup `DELETE` across `go/` and `sdk/`) touching
    the affected column, confirm no reader/retention query unconditionally
    filters out `NULL` rows while unbackfilled `NULL` rows can exist, and prove
    both writers and readers against a mixed `NULL` + populated table in the
    paused state on live PG18.
  - Dual unique indexes under `ON CONFLICT` abort concurrent inserts with
    `SQLSTATE 23505`.
  - `security_invoker = true` views enforce the caller's column grants.
  - Qualify `to_regclass(format('%I.<table>', current_schema()))` so
    `search_path` fallback to `public` never leaks tables in shared DBs.

## Index Doctrine

Add an index only when evidence shows the query is hot enough and the predicate
shape can use it.

- Prefer partial indexes for status/terminal-state queues when predicates match.
- Match equality columns, range/order columns, and `LIMIT` order deliberately.
- Use covering `INCLUDE` columns only when they avoid measured heap reads.
- Check existing prefix/overlap indexes before adding another.
- Account for insert/update churn, autovacuum pressure, and migration cost.
- Avoid indexes on low-cardinality status/boolean columns alone.
- Avoid broad JSONB indexes without an operator, selectivity, and row-count case.
- Do not use an index to fix wrong lifecycle semantics or retry behavior.
- See [index-patterns.md](references/index-patterns.md) for good and bad
  shapes before inventing one.

## Queue And Recovery SQL

For `fact_work_items`, reducer/shared projection queues, and liveness queries:

- preserve `FOR UPDATE SKIP LOCKED`, lease fencing, status transitions, and
  retry/dead-letter behavior
- prove duplicate delivery, idempotency, ordering, and stale lease behavior
- distinguish source-local projection completion from downstream shared backlog
- prevent recovery loops from consuming attempt budgets while a recovery row is
  already pending, claimed, running, retrying, or successfully completed
- never serialize workers or reduce batch size as the fix; see
  `docs/eshu/agent-guide.md`, Live-Gate Serialization And Contention
  for the only accepted exceptions and their proof bar

## Postgres Versus Graph Time

Eshu projection logs often include Postgres queue work and graph/Cypher work in
one cycle. Split timings before attributing slowness:

- queue selection and lease claim
- fact/content reads from Postgres
- Cypher generation
- graph write or retract duration
- Postgres mark-complete/update duration

Long graph retract logs are not Postgres evidence unless the measured slow span
is a Postgres read, claim, lock, or completion statement.

## Tests And Gates

1. **Write failing storage tests first (TDD).** Add focused storage tests for
   predicate and lifecycle fixes, and integration or fixture-plan evidence for
   query-plan or index changes. Done when the test fails on the bug and passes
   with the fix.
2. **Guard query-shape and differential contracts.** `AS MATERIALIZED` is
   load-bearing only when measured query shape shows an inlinable CTE would
   duplicate expensive work or otherwise change the intended plan. In PostgreSQL
   12 and newer, side-effect-free CTEs referenced more than once are
   materialized by default; single-reference side-effect-free CTEs are normally
   folded unless explicitly marked materialized. Assert explicit materialization
   in a query-shape test only when the measured shape makes that marker part of
   the contract. Freeze a differential's expected query by DERIVING it from the
   shipped query constant (truncate at a stable boundary marker, append a
   read-only tail), never by hand-copying — a hand-frozen copy drifts and goes
   false-green. Add a hermetic prefix guard asserting the derived string is a
   byte-prefix of production. Done when prefix and shape guards pass.
3. **Run affected storage tests and evidence checks.** Run affected
   `go/internal/storage/postgres` tests and `git diff --check`; follow
   `performance-rigor` for hot-path evidence markers and verify scripts:

   ```bash
   (cd go && go test ./internal/storage/postgres/... -count=1)
   git diff --check
   ```

   Done when the storage tests and diff check exit 0, and the report states the
   exact slow or wrong layer, the evidence used, the rejected hypotheses, and
   why any SQL/index/transaction change is justified.
