# PostgreSQL 18 Traps And Hard Architectural Guardrails

Use this reference alongside [postgres-rigor](../SKILL.md) whenever touching hot
tables, schema migrations, queue claim SQL, triggers, or background backfills.

## Step Back And Delete Complexity

Before adding another index, CTE, trigger, or backfill loop, inspect recent
git history for the owning file
(`git log --oneline --since='30 days ago' -n 10 -- <file>`) and check whether
removing obsolete machinery solves the root problem:

- Drop unused indexes (`pg_stat_user_indexes.idx_scan = 0` over an observation
  window) before adding a replacement.
- Move readiness or eligibility checks upstream to enqueue/commit time instead
  of appending another `NOT EXISTS` gate to the hot claim query.
- Replace row-level triggers with one generation-level event per commit.
- Retire completed backfill loops, legacy cursor tables, and fallback branches
  in the epic's Deletion Leaf instead of leaving permanent dual-paths.

## Hot-Table Index Cap And Freeze

- **Zero new JSONB expression or trigram indexes on `fact_records`:** do not add
  new `payload->>` expression or `gin_trgm_ops` indexes on `fact_records`.
- **15-index ceiling:** on any table with more than 15 indexes, every PR that
  adds an index must either keep the table's index count net-zero/net-negative
  (dropping an unused index proven via `pg_stat_user_indexes`) or move the read
  to a typed read model with a linked sunset issue for the old index.

## Claim-Path Ceiling

- Do not add new CTEs, `NOT EXISTS` gates, or `nonCountingReducerRetryFailureClasses`
  entries to `claimReducerWorkBatchQuery` without proving why the gate cannot
  move upstream to enqueue or generation-commit time.
- Never issue runtime `LOCK TABLE ... IN EXCLUSIVE MODE` in application,
  reducer, or queue code.

## Row-Trigger Ban

- Do not add new row-level triggers on `fact_records`, `fact_work_items`, or
  `ingestion_scopes`; emit one generation-level event per commit instead.
- If a temporary cutover trigger is unavoidable (for example a shadow-table
  delta capture trigger), gate its attachment so it does not fire while its
  consumer defaults to `false` or while pre-cutover rows would violate the
  trigger target's constraints.

## No Ad-Hoc Maintenance Loops

- Every background maintenance or backfill loop MUST wire `StableKeyFillProbe`
  (`go/internal/storage/postgres/supply_chain_impact_stable_key_fill_pause.go`
  in the consuming `eshu` checkout: replica lag,
  `pg_stat_progress_create_index`, WAL budget, mandatory `statement_timeout`,
  and bounded shutdown).
- Adding a new standalone goroutine, dedicated advisory-lock connection pool,
  or bespoke cursor/progress table is banned unless the PR body links a tracked
  waiver issue naming the loop's sunset trigger and deletion leaf.

## PostgreSQL 18 And Partial-Migration Traps

1. **`NOT VALID NOT NULL` still rejects MVCC `UPDATE` on untouched columns (`SQLSTATE 23502`):**
   PostgreSQL 18 `ExecConstraints` evaluates `NOT VALID` named `NOT NULL`
   constraints on every newly created MVCC tuple — even when an `UPDATE` or
   `INSERT ... ON CONFLICT DO UPDATE` only modifies `ingested_at` or `payload`
   without touching the constrained column. If legacy `NULL` rows still exist
   and any production `ON CONFLICT DO UPDATE` writer omits assigning the column
   (or lacks an `UPDATE (<col>)` column grant), defer the `NOT VALID` migration
   atomically until the backfill completes.
2. **Partial / deferred migration DML and reader proof:** whenever a PR pauses
   or defers a migration or constraint mid-sequence (for example, for an online
   backfill):
   - Enumerate every live production DML writer (`INSERT`,
     `ON CONFLICT DO UPDATE`, `UPDATE`, `DELETE`), every least-privilege role
     grant, and every live production reader or retention query (`SELECT`,
     `WHERE`, `NOT EXISTS`, pruning or cleanup `DELETE`) across the entire repo
     (`go/` and `sdk/`) touching the affected column. Confirm that no reader or
     retention query filters unconditionally on that column (`col = ...`,
     `col IN (...)`, `col <> ...`, `IS NOT DISTINCT FROM`) while unbackfilled
     `NULL` rows can still exist.
   - Prove both writer DML and reader/retention queries in the paused state in
     a live PG18 test against a **mixed `NULL` + populated** table, not a
     freshly seeded 100%-populated schema (fresh-schema tests miss silent empty
     results and false or missed retention deletes on unbackfilled `NULL`
     rows).
3. **Dual unique indexes under `ON CONFLICT` raise `SQLSTATE 23505`:**
   PostgreSQL checks the `ON CONFLICT (...)` arbiter index with
   `UNIQUE_CHECK_PARTIAL` but every non-arbiter unique index with
   `UNIQUE_CHECK_YES`. Two coexisting unique indexes covering overlapping keys
   abort concurrent first-inserts of the same key with `23505`. Keep one unique
   arbiter per live table; introduce a replacement key on a shadow table at
   cutover.
4. **`security_invoker = true` views check the caller's column grants:**
   referencing a newly added column in a `security_invoker = true` view's SQL
   (`SELECT`, `WHERE`, or `JOIN`) raises `SQLSTATE 42501` unless every reader
   role already has explicit `GRANT SELECT (<col>)` on the underlying table
   (merely adding an unreferenced column to the table is safe).
5. **Qualify `to_regclass(...)` with `current_schema()`:** never call
   unqualified `to_regclass('table_name')` in migrations, bootstrap probes, or
   live tests. Under `SET search_path TO isolated_schema, public`, an unqualified
   call falls back to `public` and causes false positives/negatives in shared
   databases. Use `to_regclass(format('%I.table_name', current_schema()))`.
