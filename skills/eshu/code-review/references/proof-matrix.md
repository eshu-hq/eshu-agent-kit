# Proof Matrix: Required Proof Per Touched Surface

A change owes one proof row per touched surface; satisfying one row discharges no other. The IDs below match `proof_gate_rules.py` and `reviewd`'s `packet/proof.md` so local verdicts and `reviewd` reconcile line by line. Compute triggered rows with `bash .agents/skills/code-review/scripts/review-context.sh --base <base>` (or `git diff --name-only <base>..<head>`), record evidence files (including empty lists as "none"), and assign every triggered row a status: `satisfied`, `missing`, `skipped`, or `not_applicable`.

## Requirement table

| Requirement | Trigger (any changed path matches) | Evidence that discharges it |
| --- | --- | --- |
| `focused-tests` | Any source or test file, or behavior-bearing Markdown (below) | Focused tests for changed packages passed after the last edit, and new/changed tests fail on the behavior they guard |
| `race` | Queue/claim/lease/reducer/projector or concurrent paths (`poller`, `worker`, `concurr`) | Changed packages pass under `-race` with shared state exercised concurrently |
| `live-postgres` | `postgres`, `migration`, or `.sql` paths; in Eshu also live graph-backend dialect/planner/schema/index behavior | Live tests ran against the real database or graph backend on this head without skipping (see CI enrollment trap below) |
| `contention` | `queue`, `claim`, `lease`, `reducer`, or `projector` paths | Real-dependency contention proof at the [at-scale shape](#the-at-scale-shape-for-queue-and-producer-consumer-rows) |
| `producer-consumer` | `enqueue`, `reducer`, `projector`, `ingester`, or `projection` paths | Producer-to-consumer proof at the at-scale shape: re-emitted input converges to consumer-visible truth and quiesces |
| `scaled-perf` | `reducer`, `projector`, `materializ`, `cypher`, `queryplan`, `storage/`, or `ingester` paths | Before/after on identical corpus, topology, and start/end events at production-like cardinality, with budget and provenance |
| `contract-golden` | `openapi`, `schema`, `golden`, `snapshot`, `serial`, behavior-bearing Markdown, or API surface (`mcp`, `httpapi`, `api/`, `routes/`, `query`/`api`/`http` handlers; not reducer work handlers) | Committed contract/golden assertions pin exact output shape, or row cites the existing contract entry covering the surface |
| `ui-runtime` | UI files (`.tsx`, `.jsx`, `.vue`, `.svelte`, `.astro`, `.css`, `.scss`, `.sass`, `.less`, or `.ts`/`.js`/`.mjs`/`.html` under `components/`, `pages/`, `views/`, `screens/`, `layouts/`, `widgets/`, excluding tests/docs) | Real-browser runtime or accessibility verification (`playwright`, `cypress`, screenshot/a11y check) on this head |
| `flow-diagram` | `queue`, `reducer`, `projector`, `ingester`, `pipeline`, or `.github/workflows/` paths | Updated owning diagram/architecture record if flow topology changed (below), else concrete reason topology is unchanged |

Documentation-only diffs owe no rows except **behavior-bearing Markdown** (embedded prompts, templates, skills, agent-rule files, `/modules/`), which owes `focused-tests` and `contract-golden`.

**Flow topology** changes when a pipeline stage is added, removed, or reordered; a queue, store, claim/lease, retry, or dead-letter edge changes; an ownership boundary moves; or a producer/consumer pair changes who emits or reads. Work inside one stage is not topology.

## Row statuses and traps

- `satisfied`: cites the command/check, result, and proof it postdates the last edit. Confirm tests were selected and did not skip; a scheduled-only lane on `main` never satisfies a PR head.
- `skipped` (for example, DSN- or credential-gated live test): **counts as `missing`**. Name what would run it.
- `missing`: no proof ran or exists.
- `not_run` in a PR body's `## Proof`: write `<requirement>: not_run (<what stopped it and where it runs instead>)`. The PR-body gate accepts it with a reason and rejects it without one. Use it for proof that cannot exist before the change is deployed (live data, a browser run, scaled load). Never invent proof, and never mark a surface `not_applicable` to get past the gate. `reviewd` lists a `not_run` row as "proof not shown"; it does not fail the `reviewd` status for it, but it does withhold the thumbs-up.
- `not_applicable`: concrete reason the surface is untouched ("small change" is not valid).

**`live-postgres` CI trap:** local runs alone do not satisfy `reviewd` unless the live test is also enrolled in a **PR-triggered** CI job (`postgres-scheduled` via `scripts/lib/postgres_scheduled_inventory.d/*.json` and `specs/ci-pr-workflows.d/postgres-scheduled-live.yml`) that runs on `HEAD` without skipping. In `readiness.json` tests, never check `os.Getenv("ESHU_POSTGRES_DISPOSABLE")` directly (`.github/actions/postgres-scheduled-storage/action.yml`'s `Run readiness proofs` leaves it unset, silently skipping); use `reducerFairnessProofOptIn` or `ESHU_REDUCER_FAIRNESS_PROOF_DISPOSABLE`.

## Severity of an undischarged row

A triggered row left `missing` or `skipped` is anchored on the nearest changed line of that surface:

- **P1** by default ("required proof tier not run").
- **P0** when the unproven path can ship wrong stored/projected truth, a re-ingestion loop, deadlock, data loss, or private data.

Undischarged rows cannot be deferred to a follow-up issue or scheduled gate under [merge-bar.md](merge-bar.md). Pre-existing missing coverage on untouched code is a separate P2; a test that passes on unfixed code is `false-green` and does not satisfy a row.

## The at-scale shape for queue and producer-consumer rows

`contention` and `producer-consumer` require all five conditions:

1. **Re-ingestion in input:** replayed/rescanned/re-pended facts proving idempotency and quiescence.
2. **Real backlog:** enough queued work that claim ordering, fairness, batch rank, and lease expiry contend.
3. **Hot key or high cardinality:** input shape that exposes mass scans.
4. **Real dependencies under concurrency:** multiple workers against real Postgres or graph backend (fakes/pure replay cannot discharge this row).
5. **Consumer-side budget:** final state equality plus a wall-clock or throughput bound.

Done when the verdict row cites the run carrying all five, or names the unproven condition and grades the row above.
