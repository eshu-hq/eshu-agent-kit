# Verification And Linting

Use `docs/public/reference/local-testing.md` (repository-relative) as the gate source of truth. Run Go commands from `go/`.

## Eshu lint entrypoint trap

- Prefer `scripts/dev/precommit-go.sh lint` for ordinary lint checks.
- **Custom plugin build order:** bare `golangci-lint` fails or misses local rules unless Eshu's custom lint plugins are built first; use the wrapper script rather than invoking bare `golangci-lint`.

## Scope and race detection

1. Run the focused test first (`go test -count=1 ./internal/<pkg> -run <TestName>`), then the affected package (`./internal/<pkg>/...`), then broader callers if exported APIs, shared contracts, build tags, or generated code changed.
2. Run `go test -race` whenever a change touches goroutines, workers, channels, mutexes, atomics, shared mutable maps/slices, cancellation/deadlines, retry loops, or flaky concurrent paths.
3. Format changed Go files with the repo formatter (`gofumpt` where configured, else `gofmt`).

## `depguard` and telemetry gates

- **OTEL runtime boundary:** `depguard` (lint) bans direct non-test imports of `go.opentelemetry.io/otel/exporters/*`, and OTEL boundary tests (`go test`) ban custom `sdktrace.NewTracerProvider` or `sdkmetric.NewMeterProvider` construction outside `github.com/eshu-hq/eshu-sdk/otel` (`v0.2.0`) across `eshu` core and every satellite service or collector. Tests (`*_test.go`) may still construct in-memory `sdkmetric.ManualReader` or span-recorder providers for assertions.
- **Go-only emission proof:** in `eshu` core, `ci-gates telemetry-coverage` (`trackedFilesForEmission`) scans non-test `*.go` files only (excluding `*_test.go` and instrument registration files) when verifying that registered metrics are emitted, so neither Markdown docs nor unit tests can create false-positive emission coverage for dead instruments.

## Linter suppressions

- Fix the underlying issue before suppressing; never disable a linter globally or add a bare `//nolint`.
- When suppression is genuinely required, scope it to the exact linter and state a concrete reason:

```go
//nolint:errcheck // Best-effort cleanup; caller already holds the authoritative write result.
_ = file.Close()
```

Report exact commands run, scope covered, and any unverified paths.
