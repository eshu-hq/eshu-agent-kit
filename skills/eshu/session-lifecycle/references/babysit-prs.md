# Babysit PRs

You own every PR you opened until it merges or closes. Detecting a problem and
not acting on it is the same as not detecting it.

Triggers: a PR you created is open; review bots are running; CI is in flight;
the default branch moved under a branch you have out.

## Choose an implementation

Two implementations share the event contract in [Events](#events). Pick one
per repo; do not hand-roll a third poll loop.

- **Any repo (zero-build default shipped in this kit):** `scripts/watch-pr.sh`
  (linked into `<repo>/scripts/watch-pr.sh` by `install.sh --hooks --repo`, or
  run directly from the kit checkout). Needs only `bash`, `gh`, and `jq`:

  ```bash
  bash scripts/watch-pr.sh --repo <owner/repo> <pr> [<pr> ...]
  ```

- **Eshu monorepo:** the committed watcher binary (`go/cmd/pr-watch` in the
  Eshu repo) adds local `git merge-tree` conflict-recipe classification and
  reads merge-rule contexts from `ci-gates`. Build it once and run it in the
  background over every PR you own; fall back to `scripts/watch-pr.sh` when
  outside the Eshu monorepo.

The watcher command for this repo: `[fill-in: watcher command — the binary
build-and-run line or the polling recipe path]`.

Pin the GitHub account the watcher reads as: `[fill-in: account login or
token setup]`. A shared account means `--author` is not ownership (step 2).

### Per-harness invocation

| Harness | How to arm the watcher in the same turn as `gh pr create` |
|---|---|
| **Muse** | Use Muse's `monitor` tool with `persistent: true` running `bash <kit>/scripts/watch-pr.sh --repo <owner/repo> <pr>` (or `/tmp/pr-watch` in Eshu). **Never** pass a one-shot `gh pr view` command to `monitor` (it exits after 1 second and emits `stream_ended`), and **never** call `report_progress(snooze_minutes=...)` without a live PR monitor covering every open PR. |
| **Claude Code** | Run `bash <kit>/scripts/watch-pr.sh --repo <owner/repo> <pr>` in a background Monitor/Bash (`run_in_background: true`). Add `--exit-on-event` if not streaming. |
| **Antigravity (`agy`), Codex, OpenCode, Cursor** | Run `bash <kit>/scripts/watch-pr.sh --repo <owner/repo> --exit-on-event <pr>` as a background command so the harness wakes you on the first merge, conflict, CI failure, review/thread, or 2-read green. |

## Steps

1. **Arm the watcher in the same turn as every `gh pr create` (and every
   push that opens or revives a PR you own).** Run the committed command over
   all your open PRs, in the background. Rebuild the watched set on each new
   PR by restarting it with every PR you own — a watcher armed only at session
   start misses later PRs, and a purely per-PR watcher misses two of your PRs
   colliding on the same path. Never end the turn that created a PR without a
   live watcher covering it. If the watcher process exits, read its last
   output line and restart it. It reads head, rollup, check count, and threads
   fresh on every poll. Act on the first event rather than waiting for the
   full check set.

   Tell every subagent/workflow you dispatch that owns a PR to arm the same
   command for its PRs; never take over a peer-owned PR to watch it.

2. **Scope "yours" correctly.** The GitHub account may be shared by concurrent
   agents, so `--author` is not ownership. A PR is yours when you can point at
   the local worktree and branch you created it from. If your only evidence is a
   remote branch you did not push, someone else is driving it — do not touch it,
   and do not resolve its threads.

3. **Read the check set by status, not by conclusion.** The watcher already
   does this. For a one-off read, remember that a running check has a null
   conclusion, so any filter shaped like `.conclusion == null` counts
   in-flight checks as done and reports a false green.

   ```bash
   gh pr view "$PR" --repo <owner/repo: overlay fills> --json statusCheckRollup --jq '
     [.statusCheckRollup[]] as $c
     | { total:   ($c | length),
         pending: ([$c[] | select((.status // "") == "QUEUED"
                                or (.status // "") == "IN_PROGRESS"
                                or (.state  // "") == "PENDING")] | length),
         failing: ([$c[]
                    | select(((.conclusion // "")
                        | test("FAILURE|TIMED_OUT|CANCELLED|ACTION_REQUIRED|STARTUP_FAILURE|STALE"))
                      or ((.state // "") | test("FAILURE|ERROR")))] | length) }'
   ```

   Match the failure states as a set, not as the two or three that come to
   mind. A check run can end `ACTION_REQUIRED`, `STARTUP_FAILURE`, or `STALE`,
   and a status context can be `ERROR` — none of which is `FAILURE`. Listing
   only the obvious ones reports `failing: 0` over a red check set and lets the
   merge step below treat it as clean.

4. **CI is complete only after two consecutive stable reads, with every
   required context (`--required`, including `reviewd` on `eshu-hq/*` repos)
   present with `SUCCESS`.** The watcher's `GREEN` event enforces this rule:
   required contexts must report `SUCCESS` (never `SKIPPED` or `NEUTRAL`, and
   never absent, pending, failure, or error for `reviewd`), because a fresh PR
   shows only its always-on external checks for minutes before the full wave
   registers. Both `pending == 0` and an unchanged `total` across two reads.
   Large check sets register in waves, so a single zero-pending read lands in
   the gap between waves and is a false done. State which query you used when
   you report.

## Events

| Event | What to do |
|---|---|
| `CI-FAIL job=…` | Reproduce locally, root-cause, fix, and push — **even when your PR diff did not cause the failure** (pre-existing on `main`, flaky test, or lint/contract drift; never waive a red GHA check as unrelated). Includes a cancelled gate: a cancelled job never re-runs itself, so rerun it explicitly or push. |
| `CONFLICT state=…` | `CONFLICTING` or `BEHIND`: resolve against the conflict recipes at `code-review` references/conflict-recipes.md and run its check; a clean test merge means rebase and re-verify ([rebase-verify.md](rebase-verify.md)). `UNKNOWN`: the merge state could not be read twice running — read the conflict yourself. |
| `NEW-THREAD`, `NEW-REVIEW`, `NEW-COMMENT` | Any author, including your own account, `reviewd`, and bots that commented unrequested. Inspect both inline threads and top-level review bodies (including `reviewd`'s verdict summary), address every actionable finding, wait for fresh green CI and `reviewd` (`state == SUCCESS`, clean verdict) on the fixing SHA, reply with the fixing SHA, and resolve every addressed thread via `resolve-review-threads` (`threads.sh resolve`) confirming `0` unresolved threads. |
| `HEAD-MOVED` | Remote PR head changed (`from=<old> to=<new>` from `scripts/watch-pr.sh`; `go/cmd/pr-watch` also adds `source=foreign\|local`). When `source=foreign`, or when `source=` is absent and `to` differs from local `git rev-parse HEAD`, someone else pushed — fetch and rebase onto the remote head before pushing; never force. |
| `MERGED` / `CLOSED` | Stop pushing to the branch. A follow-up is a new branch and PR. |
| `GREEN` | Rollup green, nothing pending, zero failing checks, every required context (including `reviewd` on `eshu-hq/*` repos) present with `SUCCESS` (not `SKIPPED`/`NEUTRAL`), head and total unchanged on two reads (step 4). It does not mean mergeable by itself: run `pr-readiness.sh` to verify `0` unresolved threads, clean `reviewd` review body, and merge bar (`code-review`, "Merge bar"). A red anywhere already came as `CI-FAIL`. |
| `ERROR` | A read failed; the watcher keeps polling. A repeating error needs a look. |

## Reply

Your report must contain:

- PR number, head SHA, and the check query you ran
- the two stable reads that justify calling CI complete, or an explicit
  statement that it is still in flight
- every review thread, its reviewer, and its disposition: fixed and resolved,
  resolved as no-action, no action, or open with a reason
- merge decision and what it rests on
