# Adding A Metric Or Stage

Follow the contract, registration, and verification workflow in [SKILL.md](../SKILL.md) (paths are repository-relative). For incident history and X2 gate blind spots, read the repo's telemetry precedent doc linked from `SKILL.md` (`Limitations Of The X2 Gate`).

## Checklist beyond `SKILL.md`

1. **Contract first:** lock name, instrument type, closed bounded labels, and unit suffix before writing Go code.
2. **Register and emit at the dispatcher:** add a typed field and `meter.<Type>(...)` call in `go/internal/telemetry/instruments.go` (labels/spans in `contract*.go`), and emit from the owning chokepoint rather than leaf helpers.
3. **Coverage row:** point the `file:line` column in `docs/public/observability/telemetry-coverage.md` at the dispatcher and list the metric (or `No-Observability-Change: <existing eshu_dp_* signals>`).
4. **Operator dashboard wiring (when operator-facing):** register the metric variable in `scripts/lib/operator-dashboard-metrics.sh`, allowlist any template token in `OPERATOR_DASHBOARD_METRIC_VARS`, update the panel template in `scripts/lib/operator-dashboard-panels-*.json.tmpl`, and run `scripts/generate-operator-dashboard.sh` + `scripts/test-generate-operator-dashboard.sh`.
5. **Verify:** run `ESHU_TELEMETRY_COVERAGE_BASE=origin/main bash scripts/verify-telemetry-coverage.sh` (plus `scripts/test-verify-telemetry-coverage.sh` if verifier code or fixtures changed).
