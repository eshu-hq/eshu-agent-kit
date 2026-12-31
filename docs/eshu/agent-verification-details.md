# Agent Verification Details

Companion to [Local Testing](https://github.com/eshu-hq/eshu/blob/main/docs/public/reference/local-testing.md)
(source of truth for `make pre-push`, `make pre-pr`, `make pre-pr-full`, and
the 5-layer polyrepo testing pyramid: Unit & Package Tests, Conformance Suite,
Determinism Matrix, Fault-Injection Suite, and End-to-End Integration Suite)
and [When a PR may merge](agent-git-hygiene.md#when-a-pr-may-merge).

## Common checks

```bash
cd go && go test ./cmd/eshu ./internal/query ./internal/mcp -count=1
cd go && go test ./internal/parser/... ./internal/content/shape -count=1
cd go && go test ./internal/terraformschema ./internal/relationships -count=1
cd go && go test ./cmd/bootstrap-index ./cmd/ingester ./cmd/reducer ./internal/runtime ./internal/status ./internal/storage/postgres -count=1
cd go && golangci-lint run ./...
uv run --with mkdocs --with mkdocs-material --with pymdown-extensions \
  mkdocs build --strict --clean --config-file docs/mkdocs.yml
git diff --check
```

Docs, root agent files, and README changes require the docs build plus
`git diff --check`. Standalone `eshu-api`, `eshu-mcp`, and `eshu-collector-*`
repositories run their own Unit & Package Tests and Layer 2 Conformance Suite
in-repo. Run `make pre-pr` when touching reducer materialization, graph
projection, or retry/lease paths so the hermetic Determinism Matrix and
Fault-Injection Suite run locally before CI.

## Toolchain version mismatch

- `compile: version "go1.X.Y" does not match go tool version "go1.X.Z"` or
  `go: cannot find GOROOT directory`: a switched toolchain leaked `GOROOT`. Run
  the failing command from repo root with `env -u GOROOT ...` (prefixing an
  outer `make pre-push` does not clear what `ci-gates` re-exports).
- Host `go` newer than `go/go.mod` causes `golangci-lint` `typecheck` errors
  because `GOTOOLCHAIN=auto` never downgrades. `make pre-push` pins
  `GOTOOLCHAIN` via `scripts/lib/go-toolchain.sh`; for manual commands, run
  `env -u GOROOT GOTOOLCHAIN=go<version-from-go.mod> ...`.

## The custom lint plugins

Bare `golangci-lint run ./...` requires the custom `filelength` plugin built
once per clone/worktree, or it fails with `plugin.Open` / "unable to load custom
analyzer" naming `tools/golangci-lint-filelength/filelength.so`:

```bash
cd tools/golangci-lint-filelength && make build
```

`filelength.so` is gitignored, so every fresh clone or worktree needs this build
before bare `golangci-lint`. The directory-count cap is separate:
`go/cmd/dirgate`. For day-to-day checks without building plugins, use
`scripts/dev/precommit-go.sh lint` (changed packages, run by `make pre-push`) or
`lint-all` (whole module, run by `make pre-pr`), which run against a stripped
config copy.
