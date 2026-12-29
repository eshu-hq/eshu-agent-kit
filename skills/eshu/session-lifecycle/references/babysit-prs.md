# Babysit PRs

You own every PR you opened until it merges or closes. Detecting a problem and not acting on it is the same as not detecting it.

## Choose an implementation

Pick one watcher per repo; do not hand-roll a third poll loop:

- **Default (shipped in kit):** `scripts/watch-pr.sh` (needs only `bash`, `gh`, `jq`):
  ```bash
  bash scripts/watch-pr.sh --repo <owner/repo> <pr> [<pr> ...]
  ```
- **Eshu monorepo:** `go/tools/internal/devcmd/pr-watch` adds local `git merge-tree` conflict-recipe classification and reads merge-rule contexts from `ci-gates`. Fall back to `scripts/watch-pr.sh` outside `eshu-hq/eshu`.

Repo watcher command: `bash scripts/watch-pr.sh --repo <owner/repo> <pr>...` (or in `eshu-hq/eshu`: `cd go/tools && go build -o /tmp/pr-watch ./internal/devcmd/pr-watch && /tmp/pr-watch -dir <worktree> <pr>...`).
GitHub account login: pass `-account <login>` (or set `ESHU_PR_WATCH_ACCOUNT`; `pr-watch` resolves `GH_TOKEN` from `gh auth token --user <login>` on every poll; a shared account means `--author` is not ownership).

| Harness | How to arm the watcher in the same turn as `gh pr create` |
|---|---|
| **Muse** | `monitor` tool with `persistent: true` running `scripts/watch-pr.sh` (or `/tmp/pr-watch`). Never pass a one-shot `gh pr view` to `monitor`, and never `report_progress(snooze_minutes=...)` without a live watcher covering every open PR. |
| **Claude Code** | Background Bash/Monitor (`run_in_background: true`); add `--exit-on-event` if not streaming. |
| **Antigravity (`agy`), Codex, OpenCode, Cursor** | Background command with `--exit-on-event` so the harness wakes on the first event. |

## Steps

1. **Arm the watcher in the same turn as every `gh pr create` or PR-opening push.** Cover all your open PRs (restart with the full PR list when opening another so sibling collisions are caught). If it exits, read its last line and restart it. Tell every PR-owning subagent to arm the same watcher for its own PRs.
2. **Scope ownership by local worktree/branch, not `--author`.** A PR is yours only when you can point to the local worktree and branch you created it from. Never touch or resolve threads on a peer-owned PR.
3. **One-off check-set reads must inspect `status`, not `conclusion`.** `watch-pr.sh` handles this automatically; for manual `gh pr view --json statusCheckRollup` queries, remember an in-flight check has `conclusion == null` (treating null as done produces false greens), and match the full failure set (`FAILURE|TIMED_OUT|CANCELLED|ACTION_REQUIRED|STARTUP_FAILURE|STALE` on check runs; `FAILURE|ERROR` on status contexts).
4. **Require two consecutive stable reads with all required contexts `SUCCESS`.** `watch-pr.sh`'s `GREEN` event enforces two consecutive reads with `pending == 0`, unchanged `total`, and every `--required` context (including `reviewd` on `eshu-hq/*`) at `SUCCESS` (never `SKIPPED`/`NEUTRAL`). State the exact query used when reporting.

## Events

| Event | What to do |
|---|---|
| `CI-FAIL job=…` | Reproduce locally, root-cause, fix, and push — even when pre-existing on `main` or unrelated to your diff (never waive a red GHA check). Rerun cancelled gates explicitly. |
| `CONFLICT state=…` | `CONFLICTING`/`BEHIND`: apply `code-review` `references/conflict-recipes.md` or rebase and re-verify ([rebase-verify.md](rebase-verify.md)). `UNKNOWN`: inspect the conflict directly. |
| `NEW-THREAD`, `NEW-REVIEW`, `NEW-COMMENT` | Any author (including your account, `reviewd`, and unrequested bots). Read inline threads and top-level review bodies, fix actionable findings, wait for fresh green CI + `reviewd` (`state == SUCCESS`, clean verdict) on the fixing SHA, reply with the fixing SHA, and resolve via `resolve-review-threads` (`threads.sh resolve`) confirming `0` unresolved threads. |
| `HEAD-MOVED` | If `source=foreign` (or `to` differs from local `git rev-parse HEAD`), fetch and rebase onto remote head before pushing; never force. |
| `MERGED` / `CLOSED` | Stop pushing; open a new branch/PR for follow-ups. |
| `GREEN` | Stable 2-read green on all required contexts. Still run `pr-readiness.sh` to verify `0` unresolved threads, clean `reviewd` body, and merge bar (`code-review`, "Merge bar") before merging. |
| `ERROR` | Transient read failure; investigate if repeating. |

## Reply

Report: PR number, head SHA, check query used, the two stable reads (or in-flight state), every review thread with reviewer and disposition, and the merge decision with its basis.
