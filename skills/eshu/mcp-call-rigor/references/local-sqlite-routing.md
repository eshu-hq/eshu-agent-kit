# Local SQLite MCP Routing Reference

Use this reference when operating or integrating Eshu's zero-Docker local SQLite
code graph (`eshu local mcp` backed by `eshu-mcp --transport stdio --local-sqlite`).

## Tool Selection Within Local SQLite MCP

Default `eshu local mcp` flags are `--surface core_router --shape structured --compact=true --auto-index=true`.

| Question | Tool / Command | Budget & Truth Notes |
| --- | --- | --- |
| Blast radius of current `git diff` (changed symbols, callers, affected tests) | `detect_changes` | 1-call diff blast radius; file list is exact, call-graph blast radius is `truth.level = "derived"` |
| Unfamiliar directory or subsystem layout | `get_repo_map` | Hard ceiling `<= 6,000` bytes (~1,500 est. tokens via `bytes/4`); ranked hubs + module clusters |
| Bounded transitive upstream callers or downstream callees | `get_callers`, `get_callees` | Depth-capped recursive CTE; `truth.level = "derived"` |
| Cross-package call path between two symbols | `find_function_call_chain` | Bounded BFS/CTE; `truth.level = "derived"` |
| Symbol definition lookup | `find_symbol` | `exact` for fresh, parity-proven `go_ast`, or for the 12 tree-sitter allowlisted languages in cgo builds; `CGO_ENABLED=0` non-Go indexing is lexical and stays `derived` |
| Local dead-code candidates | `find_dead_code` | Capped at `derived`; names blind spots (reflection, interfaces, build tags, generated code) |
| Compiler-exact Go dead-code certification | `eshu local dead-code --go-typecheck` | CLI opt-in; runs compiler-exact Go analysis rather than AST-only heuristics |
| Local store health and freshness | `get_index_status` | Discoverable via `find_tool` / `call_tool` on `core_router`; reports files, nodes, edges, and freshness |

## Local Envelope & Budget Rules

- **Envelope shape**: Same `{data, truth, error}` envelope as hosted MCP.
  `truth.profile` is `"local_lightweight"`, `truth.backend` is omitted, and
  `data.store` is `"sqlite"`.
- **64 KiB response cap**: Oversized pages trim trailing rows, set
  `truth.truncated = true` and `truth.level = "partial"`, and return a
  continuation offset/cursor. Narrow `fields` or `limit` instead of retrying
  the same broad call.
- **Dirty-tree edits**: Local SQLite reflects indexed files on disk (auto-refreshed
  when `--auto-index=true`, and after commits/checkouts via git hooks). For
  uncommitted line-by-line inspection or literal string searches, stay on Tier 1
  (`rg` / `read_file`).
- **Out-of-scope questions**: Cross-repo callers, CI/CD runs, Kubernetes/cloud
  resources, owners, incidents, and CVEs are absent from the local SQLite store.
  Route those to Tier 3 (hosted Eshu MCP at `POST /mcp/message`).

## Machine Onboarding

Run the kit setup script from an `eshu-agent-kit` checkout to verify `eshu` and
`eshu-mcp`, build the initial SQLite index, install non-destructive
`post-commit`/`post-checkout` refresh hooks, and print the client config snippet
(`claude`, `codex`, or `antigravity`):

```sh
bash scripts/setup-local-codegraph.sh --worktree /path/to/repo --client claude
```

Pass `--go-typecheck` only when you want compiler-exact Go analysis during
initial indexing; pass `--dry-run` to preview index and hook changes without
writing to disk.
