# Adding A Metric Or Stage

Follow the contract, registration, and verification workflow in [SKILL.md](../SKILL.md) (paths are repository-relative). For incident history and X2 gate blind spots, read `docs/internal/telemetry-discipline-precedent.md` (kit mirror: `docs/eshu/telemetry-discipline-precedent.md`, section "Limitations Of The X2 Gate").

## Runtime bootstrap and boundary rules (all repositories)

Every Eshu repository — `eshu` core, `eshu-api`, `eshu-workflow`, `eshu-mcp`, `eshu-extension-host`, `eshu-scanner-worker`, and all standalone collectors — initializes OpenTelemetry, Prometheus, W3C propagation, and canonical JSON logging exclusively through `github.com/eshu-hq/eshu-sdk/otel` (`v0.2.0`: `BootstrapService` for long-running services; `BootstrapCollector` for `--sdk-stdio` collectors) and `github.com/eshu-hq/eshu-sdk/runtimecontract/telemetrycontract` (`v0.8.0`).

- **No direct OTEL SDK or exporter bootstrap:** `depguard` and OTEL boundary tests forbid direct non-test imports of `go.opentelemetry.io/otel/exporters/*` and custom `sdktrace.NewTracerProvider` or `sdkmetric.NewMeterProvider` construction outside `eshu-sdk/otel`. Unit tests (`*_test.go`) may build in-memory `sdkmetric.ManualReader` or span-recorder providers for assertions.
- **Domain-owned instrument sets:** register metrics on a `metric.Meter` (from `ServiceRuntime.Meter(...)` or `CollectorRuntime.Meter(...)`) inside domain-owned instrument packages or structs. Never pile unrelated metrics into a monolithic `go/internal/telemetry/instruments.go` or numbered `_02` shard files, and keep every non-test Go file `<= 800` lines and every directory under the 40-file cap. Register only signals that repository emits.

## Checklist for `eshu` core

1. **Contract first:** lock name, instrument type, closed bounded labels, and unit suffix before writing Go code.
2. **Register on `metric.Meter` and emit at the dispatcher:** add a typed field and `meter.<Type>(...)` registration inside the owning domain's instrument struct/package under `go/internal/telemetry/` (shared constants in `runtimecontract/telemetrycontract` `v0.8.0` or `go/internal/telemetry/contract/`), and emit in Go from the owning chokepoint rather than leaf helpers. `ci-gates telemetry-coverage` (`trackedFilesForEmission`) scans `*.go` files only, so every registered metric must have a real Go emitter.
3. **Coverage row (X1):** point the `file:line` column in the owning `docs/internal/observability/telemetry-coverage-*.md` part (linked from `docs/internal/observability/telemetry-coverage.md`) at the dispatcher and list the metric (or `No-Observability-Change: <existing eshu_dp_* signals>`, which `check-no-tracker-leaks.sh` allowlists only in `docs/internal/observability/telemetry-coverage*.md` ledgers, PR descriptions, and commit messages).
4. **Public operator reference:** update the owning page under `docs/public/reference/telemetry/` when the operator-facing contract changes (never write `No-Observability-Change:` in public docs).
5. **Operator dashboard wiring (when operator-facing):** register the metric variable in `scripts/lib/operator-dashboard-metrics.sh`, allowlist any template token in `OPERATOR_DASHBOARD_METRIC_VARS`, update the panel template in `scripts/lib/operator-dashboard-panels-*.json.tmpl`, and run `scripts/generate-operator-dashboard.sh`, `scripts/test-generate-operator-dashboard.sh`, and `scripts/verify-dashboard-metrics.sh` (updating `docs/dashboards/eshu-operator-overview.json`).
6. **Verify:** run `cd go/tools && ESHU_TELEMETRY_COVERAGE_BASE=origin/main go run ./internal/devcmd/ci-gates telemetry-coverage --repo-root ../..` (plus `cd go/tools && go test -race -count=1 ./internal/devcmd/ci-gates/telemetrycov/...` if verifier code or fixtures changed), the repo lint entrypoint (`depguard`), and Go OTEL boundary tests (`go test`).

## Checklist for satellite runtime and collector repos

1. **Bootstrap via `github.com/eshu-hq/eshu-sdk/otel` (`v0.2.0`) and `telemetrycontract` (`v0.8.0`):** call `BootstrapService` for long-running services (`eshu-api`, `eshu-workflow`, `eshu-mcp`, `eshu-extension-host`, `eshu-scanner-worker` — using `ServiceRuntime.MetricsHandler()` and `ServiceRuntime.Meter(...)` without creating a second raw `prometheus.NewRegistry()`) or `BootstrapCollector` for `--sdk-stdio` collectors (`ManualReader` -> `CollectTelemetry(ctx)` -> `collector.Result.Telemetry` deltas, W3C extraction from `req.TraceContext` or env, bounded OTLP shutdown, silenced OTel `logr`, stderr JSON logs).
2. **Register domain-owned instrument sets:** construct typed domain structs on `metric.Meter` for only the metrics that service or collector emits, keeping every non-test Go file `<= 800` lines.
3. **Document signals at `docs/reference/telemetry.md`:** keep metrics, spans, log keys, and env vars current and linked from root `README.md`. Keep `manifest.yaml` `telemetry.metricsPrefix` aligned when present.
4. **Verify:** run focused OTEL/Prometheus or `ManualReader` delta tests (`GOWORK=off go test -race -count=1 ./...`), `depguard` / OTEL boundary tests, and confirm `eshu-hq/.github`'s reusable `docs-check` and `check-no-tracker-leaks` workflows pass cleanly.
