# Go Design And Naming Conventions

Follow existing repo and package patterns first; apply these rules when the local package does not already settle the choice.

## Package and file naming

Per `docs/internal/naming.md` (kit mirror: `docs/eshu/naming.md`), enforce no-stutter on both identifiers and filesystem paths:

- Never repeat the directory name in the file name (`correlation/writer.go`, not `correlation/correlation_writer.go`).
- Never glue two full words into one compound package/directory (`billing/correlation`, not `billingcorrelation`).
- Rename touched paths when moving code — do not carry a stuttering or glued name into its new home.
- Do not shadow standard-library package names (`sort`, `context`, `errors`, `log`, ...) in sibling packages; nest or pick a specific name so callers do not need import aliases.
- Never split an oversized Go file into numbered shards (`*_02.go`) or grow a monolithic dumping ground such as `instruments.go`; split by domain into domain-owned packages or structs under the 800-line non-test file cap and 40-file directory cap.

## Repo boundaries and minimalism

- Prefer concrete types over single-implementation interfaces; define small interfaces at the consumer only when multiple real implementations or an expensive boundary exist.
- Avoid generic dumping-ground packages (`utils`, `helpers`, `common`) and single-caller wrapper layers.
- Wrap errors with `%w` and actionable context when callers inspect causes; never silently discard errors outside deliberate best-effort paths.
- Keep concurrency explicit (`sync.Mutex`, `errgroup`, `context.Context` as first arg — never stored in structs) and verify shared-state or cancellation changes with `go test -race`.
- Match the repo's Go toolchain and existing logging/config/test stack rather than adding parallel dependencies.
- Wire OpenTelemetry, Prometheus, W3C propagation, and canonical JSON logging exclusively through `github.com/eshu-hq/eshu-sdk/otel` (`v0.2.0`) and `github.com/eshu-hq/eshu-sdk/runtimecontract/telemetrycontract` (`v0.8.0`), registering domain-owned instrument structs on `metric.Meter`. Do not import `go.opentelemetry.io/otel/exporters/*` or construct `sdktrace.NewTracerProvider` / `sdkmetric.NewMeterProvider` in non-test production code outside `eshu-sdk/otel`.
