# Local SQLite code-graph setup

`scripts/setup-local-codegraph.sh` onboards a developer laptop or headless
coding-agent machine to Eshu's zero-Docker embedded SQLite code graph in one
idempotent, non-destructive command.

## Prerequisites

Both `eshu` and `eshu-mcp` (or `eshu-mcp-server`) must be executable on `PATH`,
or pointed to with `ESHU_BIN` and `ESHU_MCP_BIN`. Download release binaries from
[eshu-hq/eshu](https://github.com/eshu-hq/eshu/releases) and
[eshu-hq/eshu-mcp](https://github.com/eshu-hq/eshu-mcp/releases), or build
pure-Go binaries from source:

```sh
(cd /path/to/eshu/go && CGO_ENABLED=0 go install ./cmd/eshu)
(cd /path/to/eshu-mcp && CGO_ENABLED=0 go install ./cmd/eshu-mcp)
```

Pure-Go (`CGO_ENABLED=0`) builds index Go files via `go_ast` and non-Go files
lexically (`truth.level = "derived"`). Cgo builds also enable tree-sitter across
the 12 parity-proven allowlisted languages.

The script always passes `--binary <resolved-eshu-path>` to
`eshu local hooks install` so git hooks invoke the resolved binary even when
git runs with a minimal `PATH`. When `ESHU_BIN` or `ESHU_MCP_BIN` is set (or
`eshu` is not on `PATH`), it also prints an explicit `NOTE:` below the MCP
snippet with the `command` and `ESHU_MCP_BIN` env settings to apply in your
client config.

## Steps

1. **Preview changes first (optional).** Confirm binary resolution, planned
   index command, git hook diff, and MCP snippet without modifying the worktree
   or SQLite cache:
   ```sh
   bash scripts/setup-local-codegraph.sh \
     --worktree /path/to/repo \
     --client claude \
     --dry-run
   ```
   Done when the command exits 0 and prints `[dry-run] would run:` plus the
   client snippet.
2. **Run onboarding for the target worktree.** Index the worktree into
   `${ESHU_HOME}/local/codegraph/` (never inside the git working tree), install
   fenced `post-commit` and `post-checkout` refresh hooks, and print the
   ready-to-paste stdio MCP config:
   ```sh
   bash scripts/setup-local-codegraph.sh \
     --worktree /path/to/repo \
     --client claude
   ```
   Supported `--client` values are `claude` (default), `codex`, and
   `antigravity`. Done when all four steps exit 0 and the MCP config block is
   printed.
3. **Register the printed MCP snippet in your client.** The snippet launches
   `eshu local mcp --worktree <dir>`, which uses the compact coding-agent
   defaults (`--surface core_router --shape structured --compact=true --auto-index=true`).
   Done when your agent session lists `detect_changes` and `get_repo_map`.

## Optional flags

- `--go-typecheck`: opt in to compiler-exact Go analysis during
  `eshu local index` (slower than pure AST indexing; required before
  compiler-exact `eshu local dead-code --go-typecheck` runs).
- `--no-hooks`: skip `eshu local hooks install` when git hooks are managed
  externally (rely on `eshu local mcp`'s `--auto-index=true` default instead).
  Non-git directories automatically skip git hook installation while still
  completing indexing and printing the MCP snippet.
- `--dry-run`: skip `eshu local index`, pass `--dry-run` to
  `eshu local hooks install`, and print the read-only client snippet.

## When to use local SQLite MCP vs. `rg` vs. hosted Eshu MCP

See [skills/eshu/mcp-call-rigor/SKILL.md](../../skills/eshu/mcp-call-rigor/SKILL.md)
for the full 3-tier routing rule:

- **Local `rg` / `read_file`**: literal text/identifier lookups, single-file
  inspection, and uncommitted dirty-tree edits.
- **Local SQLite MCP (`eshu local mcp`)**: 1-call git-diff blast radius
  (`detect_changes`), compact subsystem overview (`get_repo_map`, <= 6,000
  bytes), bounded callers/callees (`get_callers`, `get_callees`), call chains
  (`find_function_call_chain`), and local dead-code sweeps (`find_dead_code`).
- **Hosted Eshu MCP (`POST /mcp/message`)**: cross-repo dependencies,
  SDLC/CI/CD correlations, cloud/Kubernetes/IaC/Terraform state, ownership,
  incidents, and CVE/vulnerability intelligence.
