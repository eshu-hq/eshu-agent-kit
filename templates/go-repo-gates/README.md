# Go repo gates

A versioned starter for the Layer 1-2 baseline every `eshu-hq` Go repository
should enforce: one `golangci-lint` preset, one dead-code verifier, and one
pre-push hook. Copy the three files, replace the `MODULE` placeholders, and
the repo gets the same floor `eshu` core holds itself to.

## What's in it

| File | Installs to | What it does |
| --- | --- | --- |
| [.golangci.yml](.golangci.yml) | `<repo>/.golangci.yml` | Starter lint preset: `govet`, `staticcheck`, `unused`, `errcheck`, `exhaustive`, `wrapcheck`, `depguard`, `nolintlint` |
| [scripts/verify-go-deadcode.sh](scripts/verify-go-deadcode.sh) | `<repo>/scripts/verify-go-deadcode.sh` | Dead-code gate built on the `deadcode` analyzer |
| [pre-push.sh](pre-push.sh) | `<repo>/.git/hooks/pre-push` | Pre-push scaffold: `gofmt`, `go vet`, `golangci-lint run`, dead-code check |

The preset follows the [`go/.golangci.yml`](https://github.com/eshu-hq/eshu/blob/main/go/.golangci.yml)
shape in `eshu-hq/eshu` (golangci-lint v2 document, `default: none` explicit
opt-in, strict `nolintlint`), minus `eshu`'s repo-specific `depguard`
ownership rules and custom `filelength` plugin.

## Adopt it

See [Go repo gates](../../docs/guides/go-repo-gates.md).
