# Monitor Owned PRs

Monitor only PRs owned by this drive. Do not rebase, fix, or resolve comments
on a peer-owned PR without explicit assignment. Read review bodies and issue
comments as well as inline threads; an inline-only scan misses findings.
Keep outward-facing comments and review requests within user authorization.

- Rebase open PRs on `main`; resolve conflicts immediately (PRs merge fast).
  During CI/review waiting, check `gh pr view <n> --json mergeable,headRefOid`
  about every 60 seconds; do not wait for the gates to finish before looking.
  If `mergeable` becomes `CONFLICTING` or `UNKNOWN` for more than one poll,
  fetch, rebase on `origin/main`, and take the row the Rebase Waiver table in
  `code-review` gives. A mechanical conflict (row 4a, including every
  [conflict recipe](../../code-review/references/conflict-recipes.md)
  file) needs only its file-type checks and a PR comment before the
  `--force-with-lease` push; other rows repeat the promotion sequence. Restart
  the poll after the push. Active agents merge constantly; a green check
  snapshot can become stale while the PR is waiting.
- `pr-readiness.sh` and `scripts/dev/pre-enqueue-check.sh` check the merge rule.
  They fail on any ruleset-required check that is not `SUCCESS` (never
  `SKIPPED` or `NEUTRAL`), on **any** completed red GHA check (no
  `--dispositioned` or pre-existing-on-`main` waiver), on a missing, pending,
  or red `reviewd` commit status (`absent`/`pending`/`failure`/`error`), on a
  blocking `reviewd` review body on HEAD even when zero inline threads exist,
  and on any unresolved review thread. Wait for `reviewd` to finish with
  `state == SUCCESS` and a clean verdict (or address its findings, wait for
  fresh CI + `reviewd` on the fixing SHA, reply with the fixing SHA, and
  resolve every addressed thread) before merging. Do not bypass the readiness
  scripts by hand and do not merge on a red arm.
- CI is done only after **two consecutive stable reads of the full check set**
  (`gh pr checks <n> --json bucket` shows `pending == 0` AND the total count is
  unchanged across two polls). GitHub registers large check sets in waves, so a
  single `0-pending` read is a false "done" — never merge or claim green on it.
  Report CI status with the exact query used, **and the head SHA it was read
  against**. Re-resolve the SHA at read time, never at watcher launch: a poller
  that captured `$SHA` when it started keeps reporting that commit after a
  force-push, so both of its "stable" reads can honestly describe a head that no
  longer exists. A read whose SHA is not the current head is stale — discard it.
  Before merging, confirm local `HEAD` equals the PR's `headRefOid`.
  Only the orchestrator runs `make pre-push`, once per PR on the push that opens
  it (never on row 4a, tier S, or an owner push order), and `make pre-pr` or
  `make pre-pr-full` only for a package move, a CI red it must reproduce, or
  when the owner asks; dispatched executors run focused proof only (see
  `[fill-in: orchestration, PR, and CI discipline — this repo's discipline doc]`).
- **Cancelled is not failed, but a cancelled BLOCKING gate is not self-healing.**
  A cancelled job does not re-run itself — only a new push or an explicit rerun
  restarts one, and nothing else re-triggers it. Re-run a cancelled blocking
  gate explicitly (`gh run rerun <run-id>`) and read its result: a gate left
  unrun is not a pass (`[fill-in: merge rule — this repo's merge bar: when a PR may merge]`). An aggregate failure whose only cause is cancelled
  children says nothing about the diff: read the failing job's steps before
  concluding, since a hung setup step — a package install stalling until the
  runner kills it — presents identically to a real failure.
- **Keep the machine quiet when running a live lane (`make pre-pr`/
  `make pre-pr-full`, now rare).** They bind fixed host
  ports and saturate CPU, so a build, a second gate, or another worktree's
  live-lane run alongside produces a RED that is starvation, not a defect. One
  session lost a 936s run this way and drew two wrong conclusions from it
  before a quiet re-run passed the identical diff in 451s; the same gate takes
  139s unloaded. Serialize live-lane runs, and before treating any live-lane
  failure as real, check what else was running during it. Detect a live run by
  the lock in `scripts/lib/live-gate-lock.sh`, by
  `pgrep -f verify-golden-corpus-gate`, or by port 15432 being bound —
  `pgrep -f "make pre-pr"` has failed to match a running gate and been misread
  as the process having died.
- Fetch ALL inline review threads AND top-level review bodies (including
  `reviewd`'s verdict summary): `threads.sh list --pr <n>` plus
  `gh pr view <n> --json reviews,comments` (or
  `gh api repos/<owner>/<repo>/pulls/<n>/reviews` and `/comments`). Treat every
  reviewer who actually commented uniformly — the owner (`linuxdynasty`),
  community reviewers, `reviewd`, codex (`chatgpt-codex-connector[bot]`),
  Cursor, Claude, and any other human or bot author, including this session's
  own comments — by reading the comment body and the cited `file:line`, not by
  trusting (or skipping) a bot label. Address every actionable finding, push
  the fix, wait for fresh green CI and `reviewd` (`state == SUCCESS`, clean
  verdict) on the fixing SHA, reply with the fixing SHA, and resolve every
  addressed thread through `resolve-review-threads` (`threads.sh resolve`),
  re-querying to confirm `0` unresolved threads (classify each unresolved thread
  `fixed` / `p3-no-action` / `unchanged` / `ambiguous` per
  `resolve-review-threads`; that skill owns the 4-label table and the p3
  conditions). Duplicate findings across bots: fix the code once, reply with
  the fixing SHA, and resolve both threads. When bots disagree, trust the code
  and the project rules.
- **Never request a GitHub Copilot review.** Do not run
  `gh pr edit --add-reviewer @copilot`, do not wait for Copilot, and do not
  treat Copilot silence as a missing review. The reviewers of record are the
  owner and anyone from the community who chooses to review. If Copilot (or
  any unrequested bot) comments anyway, handle that comment like any other
  present reviewer's — read it, disposition it, resolve when fixed.
- **A reviewer that does not answer is not a reason for another review —
  unless the silence rule in [issue-driver](../SKILL.md) steps 7–8 says
  otherwise, and steps 7–8 win every conflict.** Silence alone never equals
  unavailability: a reviewer counts as unavailable only on positive evidence
  (explicit decline, documented absence) after a 24-hour window from the
  request. The pre-push independent review plus the green CI wave stand as
  the record only under those tests; name unavailable reviewers in the PR
  and never claim a review that did not happen. Recognise the quota-message shape rather than the exact wording,
  e.g. `chatgpt-codex-connector[bot]` posts "reached your Codex usage
  limits" — a quota message is NOT a review and NOT a retryable failure, so
  do not re-request it and do not dispatch a second full review (owner
  direction 2026-11-22).
- Check GHA on every PR. Enumerate **every** check's state, not just the green
  rollup; on red, root-cause (no symptom patch), fix, and verify green on the
  fixing SHA. While checks are pending, poll the PR about every 60 seconds for
  merge conflicts and new review threads instead of staring only at the check
  watcher. If the rollup is stale or empty after a push, poll the underlying
  workflow runs for the head SHA before treating CI as absent. Fix every
  failing GHA check **even when your PR diff did not cause it** (pre-existing
  failure on `main`, flaky test, or lint/contract drift — e.g. a whole-module
  Lint Go or Go test failure that an earlier sequential gate masked). Never
  merge past a failing GHA check and never waive or `--dispositioned` a red
  check because "it pre-existed on `main`" or "it is not my diff".
- `scripts/dev/pre-enqueue-check.sh` checks merge-tree against `origin/main`;
  its merge-queue arm passes with "queue empty" because `main` has no merge
  queue (#8288). A clean merge-tree against main can still conflict with a
  sibling PR that merges first: #7298 collided with #7295 on a generated
  `ci-gates.md` row.
