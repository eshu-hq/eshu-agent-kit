# Adding A Metric Or Stage

Follow the contract, registration, and verification workflow in [SKILL.md](../SKILL.md) (paths are repository-relative). For incident history and X2 gate blind spots, read `docs/internal/telemetry-discipline-precedent.md` (kit mirror: `docs/eshu/telemetry-discipline-precedent.md`, section "Limitations Of The X2 Gate").

## Checklist for `eshu` core

1. **Contract first:** lock name, instrument type, closed bounded labels, and unit suffix before writing Go code.
2. **Register and emit at the dispatcher:** add a typed field and `meter.<Type>(...)` call in `go/internal/telemetry/instruments.go` (labels/spans in `contract.go` or `go/internal/telemetry/contract/`), and emit from the owning chokepoint rather than leaf helpers.
3. **Coverage row (X1):** point the `file:line` column in the owning `docs/internal/observability/telemetry-coverage-*.md` part (linked from `docs/internal/observability/telemetry-coverage.md`) at the dispatcher and list the metric (or `No-Observability-Change: <existing eshu_dp_* signals>`, which `check-no-tracker-leaks.sh` allowlists only in `docs/internal/observability/telemetry-coverage*.md` ledgers, PR descriptions, and commit messages).
4. **Public operator reference:** update the owning page under `docs/public/reference/telemetry/` when the operator-facing contract changes (never write `No-Observability-Change:` in public docs).
5. **Operator dashboard wiring (when operator-facing):** register the metric variable in `scripts/lib/operator-dashboard-metrics.sh`, allowlist any template token in `OPERATOR_DASHBOARD_METRIC_VARS`, update the panel template in `scripts/lib/operator-dashboard-panels-*.json.tmpl`, and run `scripts/generate-operator-dashboard.sh`, `scripts/test-generate-operator-dashboard.sh`, and `scripts/verify-dashboard-metrics.sh` (updating `docs/dashboards/eshu-operator-overview.json`).
6. **Verify:** run `cd go/tools && ESHU_TELEMETRY_COVERAGE_BASE=origin/main go run ./internal/devcmd/ci-gates telemetry-coverage --repo-root ../..` (plus `cd go/tools && go test -race -count=1 ./internal/devcmd/ci-gates/telemetrycov/...` if verifier code or fixtures changed).

## Checklist for satellite runtime and collector repos

1. **Bootstrap via `github.com/eshu-hq/eshu-sdk/otel`:** call `BootstrapService` for long-running HTTP/gRPC services (private Prometheus `/metrics` registry, optional OTLP export, global W3C `TraceContext`/`Baggage`, `telemetrycontract.NewLogger`) or `BootstrapCollector` for `--sdk-stdio` collectors (`ManualReader` -> `CollectTelemetry(ctx)` -> `collector.Result.Telemetry` deltas, W3C extraction from `req.TraceContext` or env, bounded OTLP shutdown, stderr JSON logs).
2. **Document signals at `docs/reference/telemetry.md`:** keep metrics, spans, log keys, and env vars current and linked from root `README.md`. Keep `manifest.yaml` `telemetry.metricsPrefix` aligned when present.
3. **Verify:** run focused OTEL/Prometheus or `ManualReader` delta tests (`GOWORK=off go test -race -count=1 ./...`) and confirm `eshu-hq/.github`'s reusable `docs-check` and `check-no-tracker-leaks` workflows pass cleanly.
