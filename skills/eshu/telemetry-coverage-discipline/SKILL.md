---
name: telemetry-coverage-discipline
description: Use when editing go/internal/telemetry/, eshu-sdk/otel, telemetrycontract, observability/, docs/reference/telemetry.md, eshu-operator-overview.json, or ci-gates telemetry-coverage, or adding metrics, spans, log keys, or pipeline stages.
---

# Telemetry coverage discipline

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths and repo
tooling (`scripts/`, `specs/`, `go/tools/`, CI gates) resolve in the consuming
repo checkout (see `skills/registry.md`).

Keep operator signals consistent across `eshu` core and every runtime or
collector satellite repo. Paths are relative to the consuming repository root.

**Pre-Flight Checklist:** bootstrap OpenTelemetry, Prometheus, W3C propagation,
and structured logging through `github.com/eshu-hq/eshu-sdk/otel` (`v0.2.0`)
and `github.com/eshu-hq/eshu-sdk/runtimecontract/telemetrycontract` (`v0.8.0`)
everywhere; register metrics in domain-owned instrument sets on `metric.Meter`
(never in a monolithic `go/internal/telemetry/instruments.go` or numbered `_02`
shard files); update the owning telemetry doc (`docs/reference/telemetry.md` in
satellites, `docs/public/reference/telemetry/` +
`docs/internal/observability/telemetry-coverage*.md` in `eshu` core); run Go
`ci-gates telemetry-coverage` (or `eshu-hq/.github` `docs-check` in satellites)
and OTEL `depguard` / boundary checks before handoff.

## Multi-repo observability doc standard

| Repo class | Operator telemetry doc | Verification gate |
| --- | --- | --- |
| Runtime services & collectors (`eshu-api`, `eshu-workflow`, `eshu-mcp`, `eshu-extension-host`, `eshu-scanner-worker`, and standalone collectors) | `docs/reference/telemetry.md` (linked from root `README.md`) documenting metrics, spans, log keys, `/metrics` or stdio delta surface, and env vars. | `eshu-hq/.github` reusable `docs-check` workflow (`.github/workflows/docs-check.yml` / `scripts/docs-check.sh`) enforces `README.md`, `AGENTS.md`, `docs/reference/telemetry.md`, `doc.go`, relative links, and `manifest.yaml` (`telemetry.metricsPrefix`); `depguard` / OTEL boundary tests enforce `eshu-sdk/otel` usage. |
| `eshu` core (host & data plane) | `docs/public/reference/telemetry/` (`index.md` plus domain pages) documenting live core/host signals and linking out to satellite `docs/reference/telemetry.md` pages. | `ci-gates telemetry-coverage` (`go/tools/internal/devcmd/ci-gates/telemetrycov/`) checks `docs/internal/observability/telemetry-coverage*.md` against domain-owned instrument registrations under `go/internal/telemetry/`, newly added stage files, and non-test `*.go`-only emission (`trackedFilesForEmission`); `operator-dashboard` checks `docs/dashboards/eshu-operator-overview.json`; `depguard` / OTEL boundary tests enforce `eshu-sdk/otel` usage. |

## `eshu-sdk/otel` bootstrap contract (mandatory everywhere)

`github.com/eshu-hq/eshu-sdk/otel` (`v0.2.0`) and
`github.com/eshu-hq/eshu-sdk/runtimecontract/telemetrycontract` (`v0.8.0`) form
the single canonical OpenTelemetry, Prometheus, W3C propagation, and JSON
logging runtime across `eshu` core, `eshu-api`, `eshu-workflow`, `eshu-mcp`,
`eshu-extension-host`, `eshu-scanner-worker`, and all standalone collectors
(keeping `runtimecontract` and `collector` API-only and lean):

- **Shared constants and logging (`runtimecontract/telemetrycontract` `v0.8.0`):**
  defines shared query/admin constants, `SafeResourceLogIdentity` resource-identity
  hashing, and canonical JSON logging (`telemetrycontract.NewLogger`).
- **Long-running services (`BootstrapService`):** creates a private
  `prometheus.NewRegistry()` `/metrics` handler (`MetricsHandler()`) with
  scrape-collision views, partial-scrape gather error reporting, `GOMEMLIMIT`
  and `sql.DB` pool gauges, optional OTLP gRPC or HTTP metric/trace export when
  `OTEL_EXPORTER_OTLP_ENDPOINT` (or `ServiceConfig.OTLPEndpoint`) is set (no-op
  otherwise), two-phase global install with W3C `TraceContext` + `Baggage`
  propagation, silenced default OTel `logr` stderr noise, panic-free spans, and
  default HTTP probe-path exclusion on `WrapHTTPHandler`. Returns a
  `ServiceRuntime` with `telemetrycontract.NewLogger`, `Meter(...)`,
  `Tracer(...)`, and idempotent `Shutdown(ctx)`. Use `WrapHTTPHandler`,
  `NewHTTPTransport`, `NewHTTPClient`, `InjectTraceContext`, and
  `ExtractTraceContext` on HTTP boundaries. Never bypass `ServiceRuntime` with
  a second raw `prometheus.NewRegistry()`.
- **Short-lived `--sdk-stdio` collectors (`BootstrapCollector`):** extracts W3C
  `traceparent`/`tracestate` from `collector.Request.TraceContext` (falling
  back to `TRACEPARENT`/`TRACESTATE` env vars via `ExtractTraceContextFromEnv`),
  records in-process metrics with `sdkmetric.ManualReader` and serializes them
  via `CollectTelemetry(ctx)` into validated `*collector.Telemetry` deltas on
  `collector.Result.Telemetry` (or `stream.Terminal.Telemetry`), wires optional
  OTLP spans with a bounded non-fatal shutdown timeout (default `500ms`),
  silences default OTel `logr` output, and emits canonical JSON logs via
  `telemetrycontract.NewLogger` to `stderr`.
- **OTEL SDK boundary (`depguard` + boundary tests):** direct non-test imports
  of `go.opentelemetry.io/otel/exporters/*` and custom
  `sdktrace.NewTracerProvider` or `sdkmetric.NewMeterProvider` construction
  outside `eshu-sdk/otel` are banned in production code across every repository.
  Unit tests (`*_test.go`) may construct in-memory `sdkmetric.ManualReader` or
  span-recorder providers for assertions.

## Domain-owned instruments and `eshu` core coverage artifacts (X1–X4)

| Artifact | Contract |
| --- | --- |
| Coverage ledger (X1) | `docs/internal/observability/telemetry-coverage.md` and its linked part pages `docs/internal/observability/telemetry-coverage-*.md`: each stage names a real signal or a justified marker. |
| Verifier (X2) | Go `ci-gates telemetry-coverage` (`go/tools/internal/devcmd/ci-gates/telemetrycov/`) and its Go test suite compare X1 ledgers, domain-owned instrument registrations, added stage-owner files, and non-test `*.go`-only emission references (`trackedFilesForEmission`). |
| CI gate (X3) | `telemetry-coverage` (blocking, `specs/ci-gates.v1.yaml`), step "Verify telemetry coverage" in `.github/workflows/static-contract-gates.yml`, enforces X2. |
| Dashboard (X4) | `docs/dashboards/eshu-operator-overview.json` and `scripts/generate-operator-dashboard.sh` expose operator-facing signals, gated by `operator-dashboard` and `scripts/verify-dashboard-metrics.sh` in the same workflow. |

Register metrics in **domain-owned instrument packages or structs** constructed
from `metric.Meter` (obtained from `ServiceRuntime.Meter(...)` or
`CollectorRuntime.Meter(...)`) — only for signals that repository actually
emits. Never pile unrelated domain metrics into a single monolithic
`go/internal/telemetry/instruments.go` or split a monolith into numbered `_02`
shard files; keep every non-test `.go` file `<= 800` lines and every directory
under the 40-file cap (`golang-engineering`). Shared dimensions, span names,
and log keys live in `runtimecontract/telemetrycontract` (`v0.8.0`) and
`go/internal/telemetry/contract/` (including `observability/` and
`thirdparty/`). Keep names and instrument types intentional, labels closed and
bounded (never put repo/file paths, IDs, or UUIDs in Prometheus metric labels —
use spans or logs), and emission at the owning dispatcher.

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

`ci-gates telemetry-coverage` scans non-test `*.go` files only when checking
emission (`trackedFilesForEmission`, excluding `*_test.go` and instrument
registration files), so Markdown docs, coverage ledgers (`README.md`,
`telemetry-coverage*.md`), and test-only references cannot create false-positive
emission coverage for dead instruments. A passing static verifier still does not
prove emission runs
at runtime: it catches registered/documented metric drift, unemitted Go
instruments, and added Go stage files without a coverage row, but misses stages
added inside existing files, old gaps, label cardinality explosions, and
third-party metrics outside `go/internal/telemetry/`. Inspect the changed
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
   delta and OTEL boundary tests (`GOWORK=off go test -race -count=1 ./...`)
   plus `depguard` lint (`GOWORK=off golangci-lint run ./...`).
3. **Dashboard, generator, or metric registry feeding panels (`eshu` core):**
   add template variables to `OPERATOR_DASHBOARD_METRIC_VARS` when needed, run
   the generator test mirror, regenerate, verify dashboard metrics, and confirm
   a subsequent run produces zero diff:

   ```bash
   bash scripts/test-generate-operator-dashboard.sh
   bash scripts/generate-operator-dashboard.sh
   bash scripts/verify-dashboard-metrics.sh
   ```

4. **Go emission or OTEL bootstrap changes:** run focused production-path and
   OTEL boundary tests (`go test`) plus the repo lint entrypoint (`depguard`);
   done when emission is verified on the owning dispatcher and zero forbidden
   OTEL SDK/exporter imports exist outside `eshu-sdk/otel`.
5. **Documentation changes:** run the repository docs build (or `docs-check`),
   `check-no-tracker-leaks.sh`, and `git diff --check`; done when all exit 0.

## Failure And Recovery

- **When `ci-gates telemetry-coverage` fails on an undocumented metric or new stage-owner file:** register the metric in the owning domain's instrument set on `metric.Meter` under `go/internal/telemetry/` (and shared constants in `telemetrycontract` / `go/internal/telemetry/contract/`) or add the stage row (or `No-Observability-Change: <existing eshu_dp_* signals>`) in the owning `docs/internal/observability/telemetry-coverage-*.md` part linked from `docs/internal/observability/telemetry-coverage.md`, then re-run `ci-gates telemetry-coverage` until exit 0.
- **When `ci-gates telemetry-coverage` fails on an unemitted instrument:** `trackedFilesForEmission` scans non-test `*.go` files only (excluding `*_test.go` and registration files), so Markdown docs and unit tests cannot mask dead fields; wire production Go emission at the owning dispatcher or delete the unused instrument and its X1/dashboard entries, then re-run until exit 0.
- **When `depguard` or an OTEL boundary test fails on a direct OTEL SDK or exporter import:** remove direct non-test imports of `go.opentelemetry.io/otel/exporters/*` and custom `sdktrace.NewTracerProvider` / `sdkmetric.NewMeterProvider` calls, route bootstrap through `eshu-sdk/otel` (`BootstrapService` or `BootstrapCollector`), and re-run lint and boundary tests until exit 0.
- **When `operator-dashboard` or `verify-dashboard-metrics.sh` fails on drift or a missing variable:** update `scripts/lib/operator-dashboard-metrics.sh` (`OPERATOR_DASHBOARD_METRIC_VARS`) and panel templates, regenerate via `scripts/generate-operator-dashboard.sh`, and confirm a second run produces zero diff.
- **When `check-no-tracker-leaks.sh` fails on `no-observability-change:`:** remove the marker from public Markdown or Go doc comments; keep it only in PR descriptions, commit messages, or `docs/internal/observability/telemetry-coverage*.md` ledgers.

These are focused development checks. Required CI, hooks, docs, and promotion
gates still apply; do not rerun unrelated artifact suites merely because this
skill was loaded. Finish the scoped implementation and local proof before
publishing under the session's existing authorization.
