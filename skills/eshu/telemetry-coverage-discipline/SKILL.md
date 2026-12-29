---
name: telemetry-coverage-discipline
description: Use when editing go/internal/telemetry/, eshu-sdk/otel, observability/, docs/reference/telemetry.md, eshu-operator-overview.json, or ci-gates telemetry-coverage, or adding metrics, spans, log keys, or pipeline stages.
---

# Telemetry coverage discipline

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths and repo
tooling (`scripts/`, `specs/`, `go/tools/`, CI gates) resolve in the consuming
repo checkout (see `skills/registry.md`).

Keep operator signals consistent across `eshu` core and every runtime or
collector satellite repo. Paths are relative to the consuming repository root.

**Pre-Flight Checklist:** register metrics in `go/internal/telemetry/instruments.go`
(or wire `github.com/eshu-hq/eshu-sdk/otel` in satellite repos); update the
owning telemetry doc (`docs/reference/telemetry.md` in satellites,
`docs/public/reference/telemetry/` + `docs/internal/observability/telemetry-coverage*.md`
in `eshu` core); run Go `ci-gates telemetry-coverage` (or `eshu-hq/.github`
`docs-check` in satellites) before handoff.

## Multi-repo observability doc standard

| Repo class | Operator telemetry doc | Verification gate |
| --- | --- | --- |
| Runtime services & collectors (satellite repos) | `docs/reference/telemetry.md` (linked from root `README.md`) documenting metrics, spans, log keys, `/metrics` or stdio delta surface, and env vars. | `eshu-hq/.github` reusable `docs-check` workflow (`.github/workflows/docs-check.yml` / `scripts/docs-check.sh`) enforces `README.md`, `AGENTS.md`, `docs/reference/telemetry.md`, `doc.go`, relative links, and `manifest.yaml` (`telemetry.metricsPrefix`). |
| `eshu` core (host & data plane) | `docs/public/reference/telemetry/` (`index.md` plus domain pages) documenting live core/host signals and linking out to satellite `docs/reference/telemetry.md` pages. | `ci-gates telemetry-coverage` (`go/tools/internal/devcmd/ci-gates/telemetrycov/`) checks `docs/internal/observability/telemetry-coverage*.md` against `go/internal/telemetry/instruments.go` and newly added stage files; `operator-dashboard` checks `docs/dashboards/eshu-operator-overview.json`. |

## `eshu-sdk/otel` bootstrap contract (services and collectors)

Use `github.com/eshu-hq/eshu-sdk/otel` for live OpenTelemetry, Prometheus, W3C
propagation, and canonical JSON logging outside `eshu` core (keeping
`runtimecontract` and `collector` lean):

- **Long-running services (`BootstrapService`):** creates a private
  `prometheus.NewRegistry()` `/metrics` handler (`MetricsHandler()`), wires
  optional OTLP gRPC or HTTP metric/trace export when
  `OTEL_EXPORTER_OTLP_ENDPOINT` (or `ServiceConfig.OTLPEndpoint`) is set (no-op
  otherwise), installs global W3C `TraceContext` + `Baggage` propagation, and
  returns a `ServiceRuntime` with `telemetrycontract.NewLogger`, `Meter(...)`,
  `Tracer(...)`, and idempotent `Shutdown(ctx)`. Use `WrapHTTPHandler`,
  `NewHTTPTransport`, `NewHTTPClient`, `InjectTraceContext`, and
  `ExtractTraceContext` on HTTP boundaries.
- **Short-lived `--sdk-stdio` collectors (`BootstrapCollector`):** extracts W3C
  `traceparent`/`tracestate` from `collector.Request.TraceContext` (falling
  back to `TRACEPARENT`/`TRACESTATE` env vars via `ExtractTraceContextFromEnv`),
  records in-process metrics with `sdkmetric.ManualReader` and serializes them
  via `CollectTelemetry(ctx)` into validated `*collector.Telemetry` deltas on
  `collector.Result.Telemetry` (or `stream.Terminal.Telemetry`), wires optional
  OTLP spans with a bounded non-fatal shutdown timeout (default `500ms`), and
  emits canonical JSON logs via `telemetrycontract.NewLogger` to `stderr`.

## `eshu` core coverage artifacts (X1–X4)

| Artifact | Contract |
| --- | --- |
| Coverage ledger (X1) | `docs/internal/observability/telemetry-coverage.md` and its linked part pages `docs/internal/observability/telemetry-coverage-*.md`: each stage names a real signal or a justified marker. |
| Verifier (X2) | Go `ci-gates telemetry-coverage` (`go/tools/internal/devcmd/ci-gates/telemetrycov/`) and its Go test suite compare X1 ledgers, instrument registrations, and added stage-owner files. |
| CI gate (X3) | `telemetry-coverage` (blocking, `specs/ci-gates.v1.yaml`), step "Verify telemetry coverage" in `.github/workflows/static-contract-gates.yml`, enforces X2. |
| Dashboard (X4) | `docs/dashboards/eshu-operator-overview.json` and `scripts/generate-operator-dashboard.sh` expose operator-facing signals, gated by `operator-dashboard` and `scripts/verify-dashboard-metrics.sh` in the same workflow. |

In `eshu` core, metrics are registered in `go/internal/telemetry/instruments.go`;
dimensions, span names, and log keys live in `contract.go` and
`go/internal/telemetry/contract/` (including `observability/` and `thirdparty/`).
Keep names and instrument types intentional, labels closed and bounded (never
put repo/file paths, IDs, or UUIDs in Prometheus metric labels — use spans or
logs), and emission at the owning dispatcher.

## `No-Observability-Change:` marker policy

When existing signals diagnose a new `eshu` core stage, record this positive
assertion in its X1 ledger row (or in a PR description / commit message) naming
at least one registered metric:

```text
No-Observability-Change: <existing eshu_dp_* signals>
```

A blank, `TODO`, or invented metric is invalid. Under `eshu-hq/.github`'s
`scripts/check-no-tracker-leaks.sh`, `no-observability-change:` is allowlisted
**only** in `docs/internal/observability/telemetry-coverage*.md` ledgers (plus
PR descriptions and commit messages, which are outside tracked files). It is
rejected in public Markdown (`docs/reference/telemetry.md`, `docs/public/**/*.md`,
`README.md`, `AGENTS.md`) and Go doc comments — never write it there. For a new
metric or stage, read [the contributor workflow](references/new-metric.md).

## Evidence limits

A passing static verifier does not prove emission at runtime. It catches
registered/documented metric drift and added Go files without a coverage row.
It misses stages added inside existing files, old gaps, label cardinality
explosions, and metrics outside `go/internal/telemetry/`. Inspect the changed
emission path when those limitations matter. For missing signals or uncertain
coverage, consult "Limitations Of The X2 Gate" in
`docs/internal/telemetry-discipline-precedent.md` (kit mirror:
`docs/eshu/telemetry-discipline-precedent.md`).

## Verification by affected surface

1. **Coverage, registrations, or stages (`eshu` core):** run the Go coverage
   verifier against the reviewed base (and its Go test suite when verifier
   logic or fixtures change); done when both exit 0:

   ```bash
   cd go/tools && go test -race -count=1 ./internal/devcmd/ci-gates/telemetrycov/...
   cd go/tools && ESHU_TELEMETRY_COVERAGE_BASE=origin/main go run ./internal/devcmd/ci-gates telemetry-coverage --repo-root ../..
   ```

2. **Satellite runtime or collector repos:** run `eshu-hq/.github`'s `docs-check`
   (`scripts/docs-check.sh`) to verify `docs/reference/telemetry.md`, root
   `README.md`, `AGENTS.md`, `doc.go`, relative links, and `manifest.yaml`
   (`telemetry.metricsPrefix`), plus focused OTEL/Prometheus or `ManualReader`
   delta tests (`GOWORK=off go test -race -count=1 ./...`).
3. **Dashboard, generator, or metric registry feeding panels (`eshu` core):**
   add template variables to `OPERATOR_DASHBOARD_METRIC_VARS` when needed, run
   the generator test mirror, regenerate, verify dashboard metrics, and confirm
   a subsequent run produces zero diff:

   ```bash
   bash scripts/test-generate-operator-dashboard.sh
   bash scripts/generate-operator-dashboard.sh
   bash scripts/verify-dashboard-metrics.sh
   ```

4. **Go emission changes:** run focused production-path tests and relevant Go
   gates; done when emission is verified on the owning dispatcher.
5. **Documentation changes:** run the repository docs build (or `docs-check`),
   `check-no-tracker-leaks.sh`, and `git diff --check`; done when all exit 0.

## Failure And Recovery

- **When `ci-gates telemetry-coverage` fails on an undocumented metric or new stage-owner file:** register the metric in `go/internal/telemetry/instruments.go` (and `contract.go` / `go/internal/telemetry/contract/`) or add the stage row (or `No-Observability-Change: <existing eshu_dp_* signals>`) in the owning `docs/internal/observability/telemetry-coverage-*.md` part linked from `docs/internal/observability/telemetry-coverage.md`, then re-run `ci-gates telemetry-coverage` until exit 0.
- **When `operator-dashboard` or `verify-dashboard-metrics.sh` fails on drift or a missing variable:** update `scripts/lib/operator-dashboard-metrics.sh` (`OPERATOR_DASHBOARD_METRIC_VARS`) and panel templates, regenerate via `scripts/generate-operator-dashboard.sh`, and confirm a second run produces zero diff.
- **When `check-no-tracker-leaks.sh` fails on `no-observability-change:`:** remove the marker from public Markdown or Go doc comments; keep it only in PR descriptions, commit messages, or `docs/internal/observability/telemetry-coverage*.md` ledgers.

These are focused development checks. Required CI, hooks, docs, and promotion
gates still apply; do not rerun unrelated artifact suites merely because this
skill was loaded. Finish the scoped implementation and local proof before
publishing under the session's existing authorization.
