# Agent Git And Worktree Hygiene

Git, worktree, pre-push, and PR merge rules for Eshu repos.

## Pre-commit hooks and the pre-push floor

Install hooks once per clone (idempotent across worktrees): `scripts/dev/bootstrap-hooks.sh`. Never `--no-verify` a commit or push.

Before every push (except row 4a, tier S, or an owner push order; see Rebase Waiver in `code-review`), run `make pre-push` (`scripts/dev/pre-push.sh`): changed-package `go test`, 500-line cap, changed-package `gofumpt`/lint/build/vet, fast allowlisted gates (`local.pre_push: floor`: changed-package gosec, measurement citations, docs build; others print `DEFER-CI`), and advisory docs-contradiction. No race/Docker lane, no push stamp.
- Git pre-push re-runs gosec, measurement citations, and docs build (no bypass marker).
- `gosec` fails closed on SIGTERM (143), missing result, or unanalyzable package; rerun `make pre-push`. Packages exceeding `go/packages`' 16383-byte limit (`internal/storage/postgres`) scan via `go/_g<pid>` alias (`scanned via alias`).

**Optional deeper preflights:** run `make pre-pr` for queue/lease/claim, schema DDL, hot-path Cypher/graph writes, or reducer projection/materialization (adds hermetic Determinism Matrix and Fault-Injection Suite checks; the full End-to-End Integration Suite runs in CI). Prefer `make pre-pr-full` for package moves (build tags can hide files from `./...`).

**`main` ruleset** (`gh api repos/eshu-hq/eshu/rules/branches/main`): required contexts are `go-core-complete` and `go-race-complete` (`required-gates-complete` still runs, currently non-required). Strict mode is off and `main` has no merge queue — run the [pre-push merge step](https://github.com/eshu-hq/eshu/blob/main/docs/internal/testing/pre-push-merge.md) locally. Post-merge reds are tracked by the [Main Health Watcher](https://github.com/eshu-hq/eshu/blob/main/docs/internal/testing/main-health-watcher.md).

### When a PR may merge

This is the single statement of the merge rule; other files point here.

A PR merges only when ALL of these hold on the exact pushed head:

1. Every required context (`go-core-complete`, `go-race-complete`, and
   `reviewd` with `state == SUCCESS` and a clean verdict) is present and
   `SUCCESS` — never absent, pending, failure, error, `SKIPPED`, or `NEUTRAL`.
2. Zero GHA checks completed red. Fix every failing GHA check **even when your
   PR diff did not cause it** (pre-existing on `main`, flaky test, or
   lint/contract drift). Never waive or `--dispositioned` a red GHA check as
   pre-existing or unrelated. A cancelled gate is not a pass: rerun or fix it
   so it completes green.
3. All inline review threads AND top-level review bodies (including
   `reviewd`'s verdict summary) have been inspected, every actionable finding
   has been addressed on the fixing SHA with fresh green CI and `reviewd`,
   replied to with the fixing SHA, and resolved via `resolve-review-threads`
   (`threads.sh resolve`) with `0` unresolved threads (also enforced by GitHub
   `required_review_thread_resolution: true`).

`pr-readiness.sh` and `scripts/dev/pre-enqueue-check.sh` enforce this rule. Never bypass them or merge on a red arm. If `main` goes red post-merge, the fix-forward belongs to that PR's goal.

## Worktree, commit, and remote rules

- **Verify `pwd` before editing:** confirm you are in the intended feature worktree, not the main checkout. If an edit lands in the wrong checkout, stop, report paths, preserve others' work, and escalate non-obvious recovery to an arbiter model.
- **Mutating commands belong in a worktree:** regenerators, formatters, `go mod tidy`, and `-mode generate` run inside a worktree even for diagnostics; keep main checkout a clean fast-forward of `origin/main`.
- **Never `git stash` across concurrent worktrees:** stash is repo-shared; compare with `git diff`, `git show <ref>:<path>`, or a throwaway worktree.
- **Named branch & push check:** `git symbolic-ref -q HEAD` must succeed before committing (never commit on detached HEAD). After pushing, confirm pushed SHA equals local `HEAD`.
- **Issue keywords:** never use `Fixes`/`Closes`/`Resolves`/`Partial-closes` unless closing on merge. Use `#NNNN` in PR titles/bodies and `Refs #NNNN` in commit messages (leading `#` is stripped on rebase).
- **Shallow clones:** check `git rev-parse --is-shallow-repository` before trusting `git log -S` or `git show <sha>~1:<path>`. Fetch historical files via `gh api -H 'Accept: application/vnd.github.raw' 'repos/eshu-hq/eshu/contents/<path>?ref=<sha>'`.
- **Remote rigs:** sync via `git fetch` + checkout/fast-forward of the reviewed branch; never `rsync` an unreviewed worktree as performance evidence.
