# Telemetry Discipline Precedent

This precedent ties the recurring **telemetry inventory drift** class to its
prevention: `docs/public/observability/telemetry-coverage.md` (X1),
`scripts/verify-telemetry-coverage.sh` (X2), the CI gate (X3), and the operator
dashboard (X4). Read this when adding an `eshu_dp_*` metric, touching
`go/internal/telemetry/instruments.go`, or investigating a silent operator
signal.

## Failure Class

**Telemetry inventory drift** is any of:

- a metric defined in `go/internal/telemetry/instruments.go` but omitted from
  `docs/public/observability/telemetry-coverage.md` or
  `docs/public/reference/telemetry/index.md`,
- a metric documented in the public contract but never registered in code, or
- a new pipeline stage emitting an undocumented counter (or no signal at all).

## Historical Incidents

| When | Where | What broke |
| --- | --- | --- |
| Pre-2026-06-23 | `docs/public/reference/telemetry/index.md`, `## Extraction-provenance drift gauges` | `eshu_dp_shared_acceptance_rows` and `eshu_dp_worker_pool_active` were defined-but-never-registered. |
| 2026-06-23 | [#3633](https://github.com/eshu-hq/eshu/issues/3633) (closed) | `eshu_dp_generation_liveness_*` counters were defined in code but missing from the telemetry README and public index. |
| 2026-06-24 (open) | [#3680](https://github.com/eshu-hq/eshu/issues/3680) | Per-collector telemetry adoption under the X1–X4 discipline. |

## Prevention Mechanism (Epic X)

| Stage | Artifact | Role |
| --- | --- | --- |
| X1 | `docs/public/observability/telemetry-coverage.md` ([#3689](https://github.com/eshu-hq/eshu/issues/3689), [PR #3715](https://github.com/eshu-hq/eshu/pull/3715)) | Source of truth mapping every reducer / projector / collector / parser stage to a metric, span, log key, or `No-Observability-Change:` marker. |
| X2 | `scripts/verify-telemetry-coverage.sh` + test mirror ([#3690](https://github.com/eshu-hq/eshu/issues/3690), [PR #3718](https://github.com/eshu-hq/eshu/pull/3718)) | Static verifier checking X1 against `go/internal/telemetry/instruments.go`, newly added stage files, dangling rows, and unemitted instruments. |
| X3 | `"Verify telemetry coverage gate"` in `.github/workflows/static-contract-gates.yml` ([#3691](https://github.com/eshu-hq/eshu/issues/3691), [PR #3720](https://github.com/eshu-hq/eshu/pull/3720)) | Blocking CI gate running X2 on every PR and push to `main` (consolidated by #4218). |
| X4 | `docs/public/observability/dashboards/eshu-operator-overview.json` + generator ([#3692](https://github.com/eshu-hq/eshu/issues/3692), [PR #3722](https://github.com/eshu-hq/eshu/pull/3722)) | Operator dashboard surfacing `eshu_dp_active_generations{age_bucket="stuck"}` and `eshu_dp_generation_liveness_failures_total` as the top-row alarm. |

## What X2 Catches (Diff And Tree Semantics)

The X2 verifier fails when any of the following holds:

1. **Doc over-promises:** X1 names a metric not registered in
   `go/internal/telemetry/instruments.go`.
2. **Code under-documents (#3633 class):** `instruments.go` registers an
   `eshu_dp_*` metric absent from X1.
3. **Uninstrumented new stage file:** a new `*.go` file added since the base ref
   under `go/internal/collector/`, `go/internal/reducer/`,
   `go/internal/projector/`, `go/internal/correlation/`,
   `go/internal/content/shape/`, or `go/cmd/collector-*/` lacks an X1 row naming
   an `eshu_dp_*` metric or a `No-Observability-Change: <existing signals>`
   positive assertion (blank or `TODO` fails).
4. **Stale X1 row (#5855):** an X1 stage row's file or glob no longer matches
   any file on disk (checked unconditionally against the whole tree).
5. **Registered-but-unemitted instrument (#5548):** a synchronous field on
   `Instruments` is never referenced outside `instruments.go` (observable
   instruments written via `RegisterCallback` are exempt).

## Contributor Runbook: How To Add A New Metric

1. **Decide the contract first:** name (`eshu_dp_<surface>_<noun>_<unit>`),
   instrument type, bounded-cardinality labels, unit suffix (`_total`,
   `_seconds`, `_bytes`), and category.
2. **Register in `go/internal/telemetry/instruments.go`:** add a typed field on
   `Instruments` and register it in `NewInstruments` via `meter.<Type>(...)`.
3. **Emit from the dispatcher:** call the instrument at the chokepoint owning
   the seam, not the leaves.
4. **Update `docs/public/observability/telemetry-coverage.md`:** add or update
   the row pointing at the dispatcher with the metric name, or
   `No-Observability-Change: <existing signal(s)>` when existing signals already
   diagnose the path.
5. **Run the verifier locally:**

   ```bash
   bash scripts/test-verify-telemetry-coverage.sh
   ESHU_TELEMETRY_COVERAGE_BASE=origin/main bash scripts/verify-telemetry-coverage.sh
   ```

6. **Watch CI:** confirm `Static Contract Gates / Verify telemetry coverage gate`
   passes.
7. **Update the operator dashboard (if operator-facing):** add the metric to
   `scripts/lib/operator-dashboard-metrics.sh` (and any template variable to
   `OPERATOR_DASHBOARD_METRIC_VARS`), update
   `scripts/lib/operator-dashboard-panels-{1,2}.json.tmpl`, and run
   `scripts/generate-operator-dashboard.sh` plus
   `scripts/test-generate-operator-dashboard.sh`. Panel bodies stay data files
   read via `$(<file)` rather than shell heredocs to avoid the bash >= 5.1
   macOS pipe-buffer deadlock (#5019).

## Limitations Of The X2 Gate

X2 is static name/file analysis and does not replace human diff review. It does
not catch:

- A new pipeline stage added *inside* an existing Go file (`git diff --diff-filter=A`
  is file-level).
- Drift in a row's `:line` or function name while the target file still exists.
- A deleted stage covered by a broad glob (`dir/*.go`) while any other file
  still matches the glob; narrow globs to single files for full #5855 coverage.
- Pre-existing X1 gaps that predate X2, or dead/unreachable code references that
  satisfy #5548 without executing.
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
- `go/internal/telemetry/contract.go` and `contract_*.go` — dimensions, span
  names, and log keys.
