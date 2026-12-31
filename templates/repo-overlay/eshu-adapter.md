# Eshu adapter notes

The kit rules in `rules/` stay portable: generic globs plus a pointer at the
kit skill. Eshu-only tree paths live here, not there. An Eshu repo adds each
section below as a repo-local `.claude/rules/eshu-*.md` file loading the same
kit skill. Installed kit rules are symlinks, so per-repo paths go in repo-local
files — never in edits to the links. A rule whose globs match nothing in a
repo should have its symlink removed there: a rule that never loads reads as
coverage.

## `cypher-graph` — Eshu graph paths

Repo-local `eshu-cypher-graph.md`. **Load `cypher-query-rigor`.**

```yaml
---
paths:
  - "go/internal/storage/cypher/**/*.go"
  - "go/internal/relationships/**/*.go"
---
```

Read [Cypher Performance](https://github.com/eshu-hq/eshu/blob/main/docs/internal/gates/cypher-performance.md)
before changing hot-path Cypher, graph writes, or schema DDL. Neo4j is the
canonical graph backend; see
[Neo4j Primary Graph Backend Decision](https://github.com/eshu-hq/eshu/blob/main/docs/internal/design/7331-neo4j-primary-graph-backend-decision.md).

## `go-packages` — Eshu package paths

Repo-local `eshu-go-packages.md`. **Load `golang-engineering`.**

```yaml
---
paths:
  - "go/**/*.go"
---
```

The scoped `AGENTS.md` example is `go/internal/reducer/AGENTS.md` for
`foo.go` in that directory. Fact kinds and payload shapes live under
`eshu-sdk/factschema`; a change there also loads `contract-rigor`.

## `mcp-api` — Eshu query surface

Repo-local `eshu-mcp-api.md`. **Load `mcp-call-rigor`.**

```yaml
---
paths:
  - "go/internal/mcp/**/*.go"
  - "go/internal/query/**/*.go"
  - "go/internal/storage/localgraph/**/*.go"
  - "go/cmd/eshu/local*.go"
  - "docs/public/reference/http-api.md"
---
```

OpenAPI stays in lockstep with `go/internal/query/openapi*.go`, the handler
tests, and the HTTP API reference above. Local SQLite code-graph indexing and
stdio MCP CLI paths (`localgraph` and `eshu local`) follow the 3-tier routing
and truth-label contract in `mcp-call-rigor`.

## `postgres` — Eshu storage paths

Repo-local `eshu-postgres.md`. **Load `postgres-rigor`.**

```yaml
---
paths:
  - "go/internal/storage/postgres/**/*.go"
  - "go/internal/storage/postgres/migrations/*.sql"
---
```

## `queue-concurrency` — Eshu pipeline paths

Repo-local `eshu-queue-concurrency.md`. **Load `concurrency-deadlock-rigor`.**

```yaml
---
paths:
  - "go/internal/reducer/**/*.go"
  - "go/internal/projector/**/*.go"
---
```

## `telemetry` — Eshu coverage files

Repo-local `eshu-telemetry.md`. **Load `telemetry-coverage-discipline`.**

```yaml
---
paths:
  - "go/internal/telemetry/**/*.go"
  - "go/tools/internal/devcmd/ci-gates/telemetrycov/**/*.go"
  - "docs/internal/observability/telemetry-coverage*.md"
  - "docs/public/reference/telemetry/**/*.md"
  - "docs/dashboards/eshu-operator-overview.json"
---
```

Satellite runtime and collector repos scope their repo-local rule to
`docs/reference/telemetry.md` and their OTEL bootstrap packages (using
`github.com/eshu-hq/eshu-sdk/otel` and `eshu-hq/.github`'s reusable
`docs-check` workflow).

## `e2e-and-contracts` — Eshu E2E and fixture paths

Repo-local `eshu-e2e-and-contracts.md`. **Load `e2e-integration-rigor`.**

```yaml
---
paths:
  - "e2e/**"
  - "go/cmd/e2e-gate/**/*.go"
  - "scripts/verify-e2e-integration*.sh"
  - "testdata/snapshots/**"
  - "testdata/fixtures/**"
  - "testdata/cassettes/**"
---
```

## Process-doc pointers — Eshu values

`skills/eshu/` references these process docs directly by their kit mirror
under `docs/eshu` and upstream `eshu-hq/eshu` path (with zero unresolved
placeholders). Read order: (1) the consuming repo's own override when it
defines one; (2) otherwise the kit mirror in the Read from column, which is a
file in this repo an agent can open directly. The Eshu source column holds
full upstream URLs in the `eshu-hq/eshu` repo that each mirror syncs from
(see `docs/eshu/README.md`). Only the Read from column holds kit-local paths.
Several of these upstream docs were removed; their URLs are pinned to commit
`98decc0`, the last revision that has them, and the kit mirror is now the only
live copy.

| Process topic | Eshu source (upstream URL, not a kit path) | Read from (kit mirror) |
|---|---|---|
| Merge rule | https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/agent-git-hygiene.md § When a PR may merge | `docs/eshu/agent-git-hygiene.md` |
| Model bindings | https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/agent-orchestration.md § default model bindings by tier | `docs/eshu/agent-orchestration.md` |
| Orchestration model | https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/agent-orchestration.md (Agent Orchestration Model) | `docs/eshu/agent-orchestration.md` |
| Orchestration, PR, and CI discipline | https://github.com/eshu-hq/eshu/blob/main/AGENTS.md § Orchestration, PR, And CI Discipline | `docs/eshu/orchestration-pr-ci-discipline.md` |
| Undecided-design escalation | https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/agent-guide.md § Delegate An Undecided Design | `docs/eshu/agent-guide.md` |
| Verification details | https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/agent-verification-details.md § the custom lint plugins | `docs/eshu/agent-verification-details.md` |
| Timing proof rules | https://github.com/eshu-hq/eshu/blob/main/docs/internal/timing-proof-rules.md | `docs/eshu/timing-proof-rules.md` |
| Naming standard | https://github.com/eshu-hq/eshu/blob/main/docs/internal/naming.md | `docs/eshu/naming.md` |
| Restack rule | `docs/internal/design/reducer-target-tree.md` (Restack rule, the dirgate ledger trap; removed upstream, kept in kit mirror) | `docs/eshu/design/reducer-target-tree.md` |
| Contract system | https://github.com/eshu-hq/eshu/blob/main/docs/internal/design/contract-system-v1.md and https://github.com/eshu-hq/eshu/blob/main/docs/internal/contract-system-contributor-summary.md | `docs/eshu/design/contract-system-v1.md`, `docs/eshu/contract-system-contributor-summary.md` |
| Telemetry precedent | https://github.com/eshu-hq/eshu/blob/main/docs/internal/telemetry-discipline-precedent.md | `docs/eshu/telemetry-discipline-precedent.md` |
| Query engineering | https://github.com/eshu-hq/eshu/blob/main/docs/internal/query-engineering.md | `docs/eshu/query-engineering.md` |
| Release process | https://github.com/eshu-hq/eshu/blob/main/RELEASING.md (repo root) | `docs/eshu/RELEASING.md` |
| Communication standard | https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/writing-for-agents.md | `docs/eshu/writing-for-agents.md` |
| Issue capture hooks | https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/agent-hooks-issues.md | `docs/eshu/agent-hooks-issues.md` |

## `babysit-prs` — Eshu watcher values

Eshu watcher defaults for `session-lifecycle/references/babysit-prs.md`. The
event contract is
[`go/tools/internal/devcmd/pr-watch/doc.go`](https://github.com/eshu-hq/eshu/blob/main/go/tools/internal/devcmd/pr-watch/doc.go).

- Watcher command: build once, then run in the background over every PR the
  session owns (`-dir` is the repo root; each output line is one event):

  ```bash
  cd go/tools && go build -o /tmp/pr-watch ./internal/devcmd/pr-watch
  /tmp/pr-watch -dir /path/to/worktree 9101 9102
  ```

  Foreground equivalent: `cd go/tools && go run ./internal/devcmd/pr-watch -dir ../.. 9101 9102`.
  `-repo` defaults to `eshu-hq/eshu`; `-required a,b` overrides the merge-rule
  contexts the gate registry would otherwise supply. Outside `eshu-hq/eshu`,
  use the kit watcher `bash scripts/watch-pr.sh --repo <owner/repo> <pr>...`.

- Account pin: pass `-account <login>` (or set `ESHU_PR_WATCH_ACCOUNT`).
  Without either, `pr-watch` exits with a `WATCH` line rather than guess.
  Every `gh` call runs with `GH_TOKEN` read from `gh auth token --user <login>`
  on every poll.

- Merge-rule pointer: `GREEN` needs every merge-rule context present and
  `SUCCESS` (never `SKIPPED` or `NEUTRAL`), read from
  `ci-gates contexts --ruleset-only` (today `go-core-complete` and
  `go-race-complete`) plus `reviewd` (`state == SUCCESS`, clean verdict).
  Mergeability itself follows the
  [merge bar](https://github.com/eshu-hq/eshu-agent-kit/blob/main/skills/eshu/code-review/references/merge-bar.md)
  and [When a PR may merge](https://github.com/eshu-hq/eshu/blob/98decc023d09206cd924409fd8a0874c3176a358/docs/internal/agent-git-hygiene.md#when-a-pr-may-merge).

- Recipe-list pointer: conflict labels follow
  [conflict-recipes.md](https://github.com/eshu-hq/eshu-agent-kit/blob/main/skills/eshu/code-review/references/conflict-recipes.md)
  ([Row 4a](https://github.com/eshu-hq/eshu-agent-kit/blob/main/skills/eshu/code-review/SKILL.md#row-4a-mechanical-conflict)
  in `eshu-code-review`); a clean test merge means rebase via
  [rebase-verify.md](https://github.com/eshu-hq/eshu-agent-kit/blob/main/skills/eshu/session-lifecycle/references/rebase-verify.md).
