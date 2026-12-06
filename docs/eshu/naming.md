# Naming

Applies to every package, directory, file, type, function, branch, script, and doc.

1. **Plain English, human-readable.** No cryptic abbreviations or glued compounds (`billing/correlation` over `billingcorrelation`; `writer.go` over `pkg_corr_wr.go`). Abbreviate only standard, obvious repo terms.
2. **Never repeat the directory name in the file name.** Use `reducer/correlation/writer.go`, never `reducer/correlation/correlation_writer.go`.
3. **Split compound names into nested directories instead of gluing.** Use `billing/correlation/provenance/edges.go`, not `billingcorrelation` or `workloadmaterialization`. Repo boundaries follow the [ecosystem repository plan](https://github.com/eshu-hq/eshu/blob/main/docs/internal/design/eshu-ecosystem-repository-migration.md), not path depth.
4. **Follow language conventions.** Go follows Effective Go (`golang-engineering`): no package-name stutter on exported identifiers (`correlation.Writer`, not `billingcorrelation.BillingCorrelationWriter`), short consistent receivers.
5. **Refactors leave names better than they found them.** Apply rules 1–4 to every moved/touched path; escalate unclear names to an arbiter model rather than preserving legacy stutter.

## Mechanical enforcement (`scripts/verify-filename-stutter.sh`)

Enforces rules 2 and 3 on Added and Renamed paths (pre-commit `filename-stutter` hook and CI Agent hygiene gate; legacy untouched paths are ignored):

- **Files (any type):** fails when stem repeats its directory's words contiguously (folding `-`/`_`, case-insensitive, ignoring extension case). E.g. `run-locally/run-locally-compose.md`, `evidence/6821-evidence.md`, and `compose/docker-compose.yml` fail (use `compose/compose.yaml`).
- **Directories (case-insensitive, tiered by parent length):**
  - 1–2 char parent: fails on whole-word match (`db/db-auth` fails; `db/nornicdb`, `parser/c/cpp` pass).
  - 3 char parent: fails on whole-word or prefix match, not suffix (`api/apiauth`, `mcp/mcpserver`, `git/github` fail; `sql/postgresql`, `net/dotnet` pass).
  - 4+ char parent: fails on prefix or suffix match (`query/queryauth` fails; `query/auth` passes).
- **Sibling directories:** fails when a new file's first stem word (split on `-`/`_` after stripping extension and `_test`, case-insensitive) or whole folded stem matches an existing sibling directory basename (`postgres/activation_x.go`, `activation_x_test.go` beside `postgres/activation/`; `x/foo-bar.go` beside `x/foo-bar/`). Git modes check pre-existing base-tree siblings (same-PR dir+file pairs are caught in review's Naming surface pass); `--files` checks the worktree.
- **Exempt:** `README.md`, `AGENTS.md`, `CLAUDE.md`, `doc.go`, a file named for its own directory, dot-directories (`.codex`), structural parents (`go`, `internal`, `cmd`, `docs`, `scripts`, `specs`, `testdata`, `tests`), and any directory or non-Go file at or below `testdata` or `fixtures` (Go files under them still follow the file rule; directories above them are still checked).
