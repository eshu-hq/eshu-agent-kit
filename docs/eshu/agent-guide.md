# Agent Engineering Guide

Expands the mandatory root `AGENTS.md` rules (the only root canon — there is no
`CLAUDE.md`). Read only the sections relevant to the surface you touch.

## Operating Standard

Talk to the repo owner like a peer: direct, plain, and specific. Lead with the
result, numbers, and caveats. For runtime work, the priority order is fixed:

1. **Accuracy:** persisted facts, graph truth, API/MCP/CLI truth, and fixture
   intent agree.
2. **Performance:** the correct path has a before/after or no-regression
   measurement on the same input shape.
3. **Concurrency:** idempotency, retry boundaries, claim ordering, transaction
   scope, conflict keys, and dead-letter behavior hold under intended worker
   counts.

Load the project skill matching the touched surface
([skills/registry.md](../../skills/registry.md)) and follow
[Naming](naming.md) for everything you create.

## Ownership Boundaries

Do not collapse package ownership casually. Handlers depend on ports
(`GraphQuery`, `GraphWrite`, `ContentStore`), not concrete backend drivers;
backend-specific behavior belongs only in documented seams (schema DDL, runtime
settings, retry classification, query builders, measured adapters).

| Area | Owns |
| --- | --- |
| Standalone `eshu-collector-*` repos | Source collection, discovery, snapshotting, parsing inputs (verified via `eshu-sdk/collector/conformance`) |
| `go/internal/parser/` | Parser registry, adapters, language behavior, SCIP support |
| `go/internal/facts/` | Durable fact models and queue contracts |
| `go/internal/storage/postgres/` | Facts, queue, status, content, recovery, decisions |
| `go/internal/storage/cypher/` | Backend-neutral Cypher writes, canonical writers, edge helpers, instrumentation |
| `go/internal/storage/neo4j/` | Neo4j-specific graph adapters |
| `go/internal/projector/` | Source-local projection stages |
| `go/internal/reducer/` | Cross-domain materialization and shared projection |
| `go/internal/relationships/` | Terraform, Helm, Kustomize, Argo extraction |
| `go/internal/query/` | HTTP handlers, OpenAPI, query/read surfaces |
| `go/internal/runtime/` | Admin, status, probes, retry policy, lifecycle |
| `go/internal/status/` | Pipeline and request lifecycle reporting |
| `go/internal/telemetry/` | Core telemetry wiring via `eshu-sdk/otel` (`v0.2.0`), shared contracts, and domain-owned `metric.Meter` instrument sets |
| `go/internal/truth/` | Canonical truth contracts |

## Runtime Contract

| Runtime | Responsibility | Command |
| --- | --- | --- |
| API (`eshu-api` satellite repo) | HTTP API, admin/query reads | Helm: `eshu api start`; direct: `/usr/local/bin/eshu-api` |
| MCP Server (`eshu-mcp` satellite repo) | MCP tool server | Helm: `eshu mcp start --transport http`; Compose/direct: `/usr/local/bin/eshu-mcp-server` |
| Ingester | Repo sync, parsing, fact emission | `/usr/local/bin/eshu-ingester` |
| Reducer | Queue drain, graph projection, repair flows | `/usr/local/bin/eshu-reducer` |
| Bootstrap Index | One-shot initial indexing | `/usr/local/bin/eshu-bootstrap-index` |

Before local runtime validation that executes Eshu binaries, rebuild first so
`eshu graph start` finds fresh helper binaries on `PATH`:

```bash
./scripts/install-local-binaries.sh
export PATH="$(go env GOPATH)/bin:$PATH"
```

## Code Change Workflow

For bugs, follow TDD: write the failing regression test, confirm the expected
failure, fix the right ownership boundary, rerun the test, add edge-case
coverage (retries, ordering, idempotency, concurrency, rollback), and run the
smallest package or integration gate that proves the contract.

For unknown causes: gather evidence, form hypotheses, prove or disprove likely
causes, fix the actual failure mode, and add regression coverage plus telemetry
when runtime behavior changed. For git, worktree, rebase, and merge rules, see
[Agent Git And Worktree Hygiene](agent-git-hygiene.md).

## Performance And Evidence

Performance work needs a written impact declaration before implementation:
stage, cardinality, hot path, baseline timing, proof ladder, and stop threshold.
For full-corpus and remote proof, report collector stream complete, projection
or bootstrap complete, and queue-zero separately.

Hot-path changes (Cypher, graph writes, reducers, projectors, queues, workers,
leases, batching, runtime stages, collectors, Compose, Helm, pprof, NornicDB
knobs) must include one benchmark marker (`Performance Evidence:`,
`Benchmark Evidence:`, or `No-Regression Evidence:`) and one observability
marker (`Observability Evidence:` or `No-Observability-Change:`) in the **PR
description** — never in public Markdown, `go/**/README.md`, or Go doc comments
(`eshu-hq/.github`'s `check-no-tracker-leaks.sh` allowlists
`no-observability-change:` only in
`docs/internal/observability/telemetry-coverage*.md` ledgers, PR descriptions,
and commits). Record
exact commands, measurements, and commit SHAs in the PR body (raw logs or
`EXPLAIN` plans in CI artifacts, not git). Every Eshu service and collector
(`eshu` core, `eshu-api`, `eshu-workflow`, `eshu-mcp`, `eshu-extension-host`,
`eshu-scanner-worker`, and standalone collectors) bootstraps OTEL, Prometheus,
and JSON logging exclusively through `github.com/eshu-hq/eshu-sdk/otel`
(`v0.2.0`) and `github.com/eshu-hq/eshu-sdk/runtimecontract/telemetrycontract`
(`v0.8.0`) with domain-owned `metric.Meter` instrument sets (enforced by
`depguard`, OTEL boundary tests, and, in `eshu` core, non-test `*.go`-only
emission checks in `ci-gates telemetry-coverage`). For the X1–X4 telemetry contract and instrument
conventions, see
[Telemetry Discipline Precedent](telemetry-discipline-precedent.md) and load
`telemetry-coverage-discipline`.

### Prove The Theory First

Before writing or dispatching a hot-path Cypher/graph, Postgres SQL, DDL/index,
reducer, queue/lease, or repo-scale performance change, prove the theory with
the cheapest possible shim against representative (ideally worst-case) data:

- Show OLD versus NEW measured on the same data (`EXPLAIN ANALYZE`, `PROFILE`
  db-hits, or benchmark ns/op).
- **Output-preserving changes:** also prove exact equivalence (0/0 symmetric
  set-difference, matching row counts, or identical output).
- **Behavior changes:** prove the intended delta with a failing-then-green
  regression test or explicit expected-diff.

A disproven theory is a saved implementation, not a failure. Do not open, push,
or merge a change in this class without the commands run, before/after numbers,
and equivalence or expected-delta proof.

### Diagnosis Is A Theory Too

- State a cause only alongside the observation that establishes it; label an
  unproven cause as unproven in the same sentence, and re-label it if repeated.
- Never put an unproven hypothesis into a subagent's prompt — hand it the
  symptom and raw observations so it does not confirm your framing.
- Check evidence already on disk (logs, prior gate runs) before theorizing.
- One passing sample is not proof of an intermittent behavior: sample until the
  rate is known and report the rate.
- Evidence docs asserting a cause carry `Root-Cause Evidence:` naming the
  observation (`scripts/verify-root-cause-evidence.sh`).

### Evidence Must Come From The Failing Run

Never reason about a failure using state from a different run, even on the same
commit. When a harness tears down state on exit, capture what you need during
the failing run (`--keep`, poller, dump) and confirm which run produced every
cited artifact.

### Do Not Defer, And Verify The Wiring

Fix known defects now or name what blocks them. A passing unit test on an
uncalled function does not prove wiring — verify the full build and caller path.

## Delegate Undecided Design

Establish ownership, design intent, performance contract, and verification
requirements from the task and evidence. Route what evidence cannot settle —
including product or business trade-offs — to `arbiter-eshu`
([Agent Orchestration Model](agent-orchestration.md#roles-models-and-tools)),
not to the owner. Act on its verdict and record it in the goal file or PR.
Investigate remaining technical uncertainty directly or with a bounded
specialist handed only the symptom and raw observations.

### Verification And Capture Pitfalls

- **Test filters fail silently:** `-run` is case-sensitive and exits 0 on zero
  matches; always count executed tests.
- **Diff-scoped gates default to `HEAD~1`:** export
  `ESHU_{PARSER_RELATIONSHIP_KIT,PERFORMANCE_EVIDENCE,MEASUREMENT_CITATIONS}_BASE=origin/main`
  on multi-commit branches (the last two false-PASS silently otherwise).
- **Capture exit codes directly:** run `cmd >out.txt 2>&1; echo $?`, never
  `cmd | tail; echo $?` (which reports `tail`'s status).
- **Proof must postdate the last edit:** re-run the full selected verification
  set after the final change; earlier results are not evidence.

### Live-Gate Serialization And Contention

Two concurrent Docker/live-gate runs contend for CPU and Docker I/O even on
disjoint ports, producing false drain failures (`fact_work_items_residual`) that
mimic reducer bugs. The End-to-End Integration Suite runner holds a per-clone
mutex (`scripts/lib/live-gate-lock.sh`), and `guard-live-gate.sh` /
`command-deny.sh` block overlapping runs, but a second clone has its own lock —
serialize live gates explicitly across any fleet.

Before calling an intermittent failure a flake, rule out contention
(`pgrep -f 'make pre-pr|e2e-integration'` and host load). Load causes false
failures; re-running unchanged is not evidence. Wall-time gates must own the
host (load1 under half CPU count at start, end, and peak), run a control canary,
and keep `t.Context()` out of `t.Cleanup` teardown I/O
([Timing Proof Rules](timing-proof-rules.md)). For merge rules and CI checks,
see [When a PR may merge](agent-git-hygiene.md#when-a-pr-may-merge).

### Duplicate-Work And Formatter-Drift Guards

- Check open PRs and recent commits for the same root cause before starting a
  newly filed issue.
- When touching files with pre-existing formatter drift, commit the pure
  reformat first (verifiable with `--list-different`), then the real change on
  top.

## API, MCP, And Query Reads

Potentially expensive reads must be scoped, cancellable, observable, and cheap
to fail: resolve canonical scope first; require `limit`, timeout, deterministic
ordering, and `truncated`; run a cheap local MCP preflight before graph-backed
calls; prefer summary/count/handles before full payloads; keep high-volume
metadata out of graph hot paths unless measured; classify slow calls before
retrying; require explicit opt-in for runtime modes with different performance
profiles.

## Concurrency

Before changing workers, leases, retries, queues, transactions, or shared graph
writes, state: shared state and conflict domains, lock/claim ordering,
transaction scope, retry scope, idempotency keys, starvation/write-amplification
risks, and dead-letter behavior. Do not ship serialization (lower worker count,
single-threaded drain, batch size 1) as a concurrency fix without architecture
approval and tracked evidence that the serial path meets the performance
contract.

## Bootstrap And Correlation Truth

The bootstrap-index orchestrator runs four phases: (1) collection + first-pass
reduction, (2) backfill relationship evidence, (3) reopen `deployment_mapping`,
(4) second-pass consumers of `resolved_relationships`. Any domain consuming
`resolved_relationships` needs a post-Phase-3 reopen or re-trigger mechanism.

Correlation and materialization changes must prove the full chain (raw evidence
-> candidate -> admission -> projection row -> graph write -> query surface),
positive/negative/ambiguous cases, materialized vs provenance-only split,
multi-unit repo shapes, and a fresh rebuild/restart before blaming timing.
Namespace, folder, or repo-name heuristics must not invent environment or
platform truth without explicit aliases or deployment evidence.

## Cypher And NornicDB

Read the current NornicDB hot-path cookbook, failing query shapes, and relevant
`pkg/cypher/*hotpath*_test.go` before proposing non-trivial Cypher changes, and
state which production executor fast path the change engages. Check upstream
NornicDB source before guessing on incompatibilities: fix Eshu if NornicDB
supports it, use a documented seam for a workaround, or land an evidence-backed
fork patch and pin the binary. Revert speculative throughput patches.

## Package Docs And Remote Build Hygiene

Every changed Go package under `go/internal` or `go/cmd` carries `doc.go`,
`README.md`, and scoped `AGENTS.md`; load `folder-doc-keeper` for doc drift and
gates. Over non-interactive SSH, do not assume `PATH` carries `go` — check
`command -v go` and absolute paths, and keep hostnames, IPs, private key paths,
and machine-specific paths out of open-source docs.
