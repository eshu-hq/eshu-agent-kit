# Rules

Path-scoped routing for Claude Code: each file answers one question — *given the file just opened, which kit skill carries the detail?*

```sh
./install.sh --rules --repo /path/to/repo
```

That symlinks the 12 rules into the repo's `.claude/rules/` plus the companion `scripts/claude-rules-lint.sh`. This index is not installed: it has no `paths:` frontmatter. Claude Code loads a rule when it reads a file matching the rule's `paths:` glob — not at launch, not on every tool call. A rule with no `paths:` would load in every session; nothing installed does that.

## The twelve

| Rule | Fires when you touch | Loads |
|---|---|---|
| `package-docs` | `README.md`, `doc.go`, or `AGENTS.md` | `folder-doc-keeper` |
| `docs` | anything under `docs/` | docs build + evidence rules |
| `generators` | a generator or its output | `generator-script-discipline` |
| `telemetry` | instrumented code or the coverage doc | `telemetry-coverage-discipline` |
| `go-packages` | Go package layout, imports, ownership | `golang-engineering` |
| `cypher-graph` | graph writes, relationships | `cypher-query-rigor` |
| `postgres` | Postgres schema, DDL, queue state | `postgres-rigor` |
| `queue-concurrency` | reducer, projector, queues | `concurrency-deadlock-rigor` |
| `e2e-and-contracts` | E2E tests, fixturepacks, fixtures, snapshots, cassettes | `e2e-integration-rigor` |
| `mcp-api` | MCP tools, HTTP query surface | `mcp-call-rigor` |
| `security-gates` | scan workflow, Go toolchain | `security-scan-gates` |
| `release` | Helm chart, Dockerfiles, publish workflow | `release` |

Rules point; they never restate. The canon lives in `AGENTS.md`, the detail lives in the skill — a rule that repeats either becomes a contradiction waiting to happen.

Eshu-only tree paths (`go/internal/…`, `eshu-sdk/factschema`, Eshu doc and script names) live in the [Eshu adapter](../templates/repo-overlay/eshu-adapter.md), applied as repo-local `.claude/rules/eshu-*.md` files. If a rule's globs match nothing in your repo, remove that symlink: a rule that never loads reads as coverage.

Codex does not read `.claude/rules/`. It resolves per-directory `AGENTS.md`
automatically; Claude reads scoped `AGENTS.md` only when a rule or prompt points
at it.

## Keeping rules honest

- In this kit, `bash scripts/rules-lint.sh` enforces line-1 `paths:` frontmatter, the 25-line cap, and zero relative links escaping `rules/`.
- In consuming repos, `scripts/claude-rules-lint.sh` checks that every installed `.claude/rules/*.md` declares `paths:` and that every glob still matches at least one tracked file. Run it after moving rules or the files they point at.
