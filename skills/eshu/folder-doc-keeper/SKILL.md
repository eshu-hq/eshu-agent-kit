---
name: folder-doc-keeper
description: Use when a Go package's doc.go, README.md, or scoped AGENTS.md, or a satellite repo's docs/reference/telemetry.md, is missing, stale, or failing package-docs or docs-check after a contract change or move.
---

# Folder doc keeper

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths, `eshu-*`
skill names (see `skills/registry.md`), and repo tooling resolve in the
consuming repo checkout (see `skills/registry.md`).

Keep package and repository documentation aligned with the code across both
`eshu` core and satellite Go repositories:

- **`eshu` core (`go/internal`, `go/cmd`):** every changed Go package carries
  `doc.go`, `README.md`, and scoped `AGENTS.md`, enforced by
  `scripts/verify-package-docs.sh`. Live core/host telemetry docs live under
  `docs/public/reference/telemetry/` and link out to satellite repos.
- **Satellite runtime, collector, and SDK repos:** every non-test Go package
  requires `doc.go`; the repo root requires `README.md`, `AGENTS.md`, and (for
  runtime/collector repos) `docs/reference/telemetry.md` linked from root
  `README.md`, plus consistent `manifest.yaml` (`telemetry.metricsPrefix` and
  doc/section pointers) when present. Enforced by `eshu-hq/.github`'s reusable
  `docs-check` workflow (`.github/workflows/docs-check.yml` /
  `scripts/docs-check.sh`).

File responsibilities:

- `doc.go` states the godoc contract: real package name and identifiers,
  guarantees, failure modes, and caller invariants.
- `README.md` explains ownership, dependencies, telemetry (linking
  `docs/reference/telemetry.md` in satellites or `docs/public/reference/telemetry/`
  in `eshu` core), and operational context. Point to the contract instead of
  duplicating it.
- `AGENTS.md` carries scoped contributor instructions. Preserve its harness
  scope and precedence; add only relevant invariants and change guidance.
- Never place internal tracker references or PR-body markers
  (`No-Observability-Change:`, `No-Regression Evidence:`) in `doc.go`,
  `README.md`, `AGENTS.md`, or public docs — `eshu-hq/.github`'s
  `check-no-tracker-leaks.sh` rejects them (allowlisting
  `no-observability-change:` only in
  `docs/internal/observability/telemetry-coverage*.md` ledgers, PR
  descriptions, and commit messages).

## Workflow

1. **Identify target packages and repo docs.** Use the request, diff, and
   `.eshu-doc-state/stale.jsonl` (when present) to list affected Go packages
   and root/telemetry docs; when the target cannot be inferred, cover every
   stale package. Done when every stale or changed directory is named.

2. **Inspect package source within directory bounds.** Inspect enough package
   source to support each claim; keep discovery within that directory
   (`rg --max-depth 1`) so subpackages do not contaminate its documented
   surface. Read [workflows](references/workflows.md) for stale-marker
   processing or new package scaffolding, and [templates](references/templates.md)
   when creating or restructuring package docs; keep each README heading with a
   brief explanation when a section does not apply. Done when every claim maps
   to code in that directory.

3. **Update only affected sections.** Rewrite only affected sections of
   `doc.go`, `README.md`, `AGENTS.md`, and (when signals changed)
   `docs/reference/telemetry.md`, preserving human-authored content elsewhere.
   Use `publish` for the prose pass. Reduce unsupported claims rather than
   inventing facts; take an unresolved decision to the coordinator with an
   arbiter-eshu ruling request. Done when all affected docs match the current
   code contract.

4. **Verify and clear resolved stale markers.** Run `go doc` and `go vet` from
   the directory containing `go.mod` (`go/` in `eshu` core; repo root or
   sub-module root in satellite repos). Then run the repo's doc gate:
   `scripts/verify-package-docs.sh` in `eshu` core, or `eshu-hq/.github`'s
   `docs-check` (`scripts/docs-check.sh`) in satellite repos. Clear only
   resolved stale markers after verification; done when verification exits 0:

   ```bash
   # eshu core (go.mod under go/)
   (cd go && go doc ./<package>)
   bash scripts/verify-package-docs.sh

   # satellite Go repo (go.mod at repo root or <module-dir>/)
   go doc ./<package>
   # CI runs eshu-hq/.github reusable docs-check + check-no-tracker-leaks
   ```

## Failure And Recovery

- **When `verify-package-docs.sh` or `docs-check` fails on a missing `doc.go`, broken link, or missing `docs/reference/telemetry.md`:** scaffold the missing file from [templates](references/templates.md), verify every relative link target exists, link `docs/reference/telemetry.md` from root `README.md`, and re-run the check until exit 0.
- **When `check-no-tracker-leaks.sh` rejects a marker in a package doc or Go comment:** remove tracker refs and `No-Observability-Change:` / `No-Regression Evidence:` trailers from tracked docs and comments, keeping PR markers in the PR description only.

The repository docs build and promotion gates still apply; this skill does not
waive them. Continue through the session's authorized completion boundary
without adding a separate commit stop.
