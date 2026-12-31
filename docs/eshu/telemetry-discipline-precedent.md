# Telemetry Discipline Rule (X1–X4)

This rule prevents **telemetry inventory drift** through four linked artifacts:
the coverage ledger (X1), the static verifier (X2), the CI gate (X3), and the
operator dashboard (X4). Read this when adding an `eshu_dp_*` metric, touching
`go/internal/telemetry/instruments.go`, or investigating a silent operator
signal.

## Failure Class

**Telemetry inventory drift** is any of:

- a metric defined in `go/internal/telemetry/instruments.go` but omitted from
  `docs/internal/observability/telemetry-coverage.md` (and its linked part
  pages `docs/internal/observability/telemetry-coverage-*.md`) or
  `docs/public/reference/telemetry/index.md`,
- a metric documented in the public contract (`docs/public/reference/telemetry/`
  in `eshu` core, or `docs/reference/telemetry.md` in satellite runtime and
  collector repos) but never registered in code, or
- a new pipeline stage emitting an undocumented counter (or no signal at all).

## Prevention Mechanism (X1–X4)

| Stage | Artifact | Role |
| --- | --- | --- |
| X1 | `docs/internal/observability/telemetry-coverage.md` + `telemetry-coverage-*.md` parts | Source of truth mapping every reducer / projector / collector / parser stage to a metric, span, log key, or `No-Observability-Change:` marker. |
| X2 | Go `ci-gates telemetry-coverage` (`go/tools/internal/devcmd/ci-gates/telemetrycov/`) + Go test suite | Static verifier checking X1 against `go/internal/telemetry/instruments.go`, newly added stage files, dangling rows, and unemitted instruments. |
| X3 | `"Verify telemetry coverage"` in `.github/workflows/static-contract-gates.yml` | Blocking CI gate running X2 on every PR and push to `main`. |
| X4 | `docs/dashboards/eshu-operator-overview.json` + generator (`scripts/generate-operator-dashboard.sh`) | Operator dashboard surfacing `eshu_dp_active_generations{age_bucket="stuck"}` and `eshu_dp_generation_liveness_failures_total` as the top-row alarm. |

Satellite runtime and collector repos bootstrap telemetry through
`github.com/eshu-hq/eshu-sdk/otel` (`BootstrapService` for long-running
services; `BootstrapCollector` with `ManualReader` ->
`collector.Result.Telemetry` delta relay for `--sdk-stdio` collectors),
document operator signals at `docs/reference/telemetry.md` (linked from root
`README.md`), and verify doc integrity with `eshu-hq/.github`'s reusable
`docs-check` workflow (`.github/workflows/docs-check.yml`).

## What X2 Catches (Diff And Tree Semantics)

The X2 verifier fails when any of the following holds:

1. **Doc over-promises:** X1 names a metric not registered in
   `go/internal/telemetry/instruments.go`.
2. **Code under-documents:** `instruments.go` registers an `eshu_dp_*` metric
   absent from X1.
3. **Uninstrumented new stage file:** a new `*.go` file added since the base ref
   under `go/internal/reducer/`, `go/internal/projector/`,
   `go/internal/correlation/`, or `go/internal/content/shape/` lacks an X1 row
   naming an `eshu_dp_*` metric or a `No-Observability-Change: <existing signals>`
   positive assertion (blank or `TODO` fails). Standalone `eshu-collector-*`
   repos enforce telemetry coverage via `eshu-sdk/otel` and
   `docs/reference/telemetry.md`.
4. **Stale X1 row:** an X1 stage row's file or glob no longer matches any file
   on disk (checked unconditionally against the whole tree).
5. **Registered-but-unemitted instrument:** a synchronous field on `Instruments`
   is never referenced outside `instruments.go` (observable instruments written
   via `RegisterCallback` are exempt).

## Contributor Runbook: How To Add A New Metric

1. **Decide the contract first:** name (`eshu_dp_<surface>_<noun>_<unit>`),
   instrument type, bounded-cardinality labels, unit suffix (`_total`,
   `_seconds`, `_bytes`), and category.
2. **Register in `go/internal/telemetry/instruments.go`:** add a typed field on
   `Instruments` and register it in `NewInstruments` via `meter.<Type>(...)`.
3. **Emit from the dispatcher:** call the instrument at the chokepoint owning
   the seam, not the leaves.
4. **Update the owning `docs/internal/observability/telemetry-coverage-*.md` part**
   (linked from `docs/internal/observability/telemetry-coverage.md`): add or
   update the row pointing at the dispatcher with the metric name, or
   `No-Observability-Change: <existing signal(s)>` when existing signals already
   diagnose the path. Note: `eshu-hq/.github`'s `scripts/check-no-tracker-leaks.sh`
   allowlists `no-observability-change:` only in
   `docs/internal/observability/telemetry-coverage*.md` ledgers (plus PR
   descriptions and commits) and rejects it in public Markdown and Go doc
   comments.
5. **Run the verifier locally:**

   ```bash
   cd go/tools && go test -race -count=1 ./internal/devcmd/ci-gates/telemetrycov/...
   cd go/tools && ESHU_TELEMETRY_COVERAGE_BASE=origin/main go run ./internal/devcmd/ci-gates telemetry-coverage --repo-root ../..
   ```

6. **Watch CI:** confirm `Static Contract Gates / Product Contract Gates`
   ("Verify telemetry coverage") passes.
7. **Update the operator dashboard (if operator-facing):** add the metric to
   `scripts/lib/operator-dashboard-metrics.sh` (and any template variable to
   `OPERATOR_DASHBOARD_METRIC_VARS`), update
   `scripts/lib/operator-dashboard-panels-*.json.tmpl`, and run
   `scripts/generate-operator-dashboard.sh`,
   `scripts/test-generate-operator-dashboard.sh`, and
   `scripts/verify-dashboard-metrics.sh`. Panel bodies stay data files
   read via `$(<file)` rather than shell heredocs to avoid the bash >= 5.1
   macOS pipe-buffer deadlock.

## Limitations Of The X2 Gate

X2 is static name/file analysis and does not replace human diff review. It does
not catch:

- A new pipeline stage added *inside* an existing Go file (`git diff --diff-filter=A`
  is file-level).
- Drift in a row's `:line` or function name while the target file still exists.
- A deleted stage covered by a broad glob (`dir/*.go`) while any other file
  still matches the glob; narrow globs to single files for full stale-row
  coverage.
- Pre-existing X1 gaps that predate X2, or dead/unreachable code references that
  satisfy emit checking without executing.
- Label cardinality explosions, missing dimensions, wrong unit suffixes, or
  third-party SDK metrics outside `go/internal/telemetry/`.

## Cross-References

- [agent-guide.md § Performance And Evidence](agent-guide.md#performance-and-evidence) —
  PR-level evidence markers policy: every PR touching runtime, queue, collector,
  or graph writes needs one benchmark marker (`Performance Evidence:`,
  `Benchmark Evidence:`, or `No-Regression Evidence:`) and one observability
  marker (`Observability Evidence:` or `No-Observability-Change:`) in the **PR
  description** (never in tracked repo files).
- `docs/public/reference/telemetry/index.md` (and `## Per-Endpoint Request Metrics`) —
  public operator telemetry reference.
- `go/internal/telemetry/instruments.go` — metric source of truth.
- `go/internal/telemetry/contract.go` and `go/internal/telemetry/contract/` — dimensions, span
  names, and log keys.
