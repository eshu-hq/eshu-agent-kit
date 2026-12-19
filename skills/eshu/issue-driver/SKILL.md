---
name: issue-driver
description: Drives an assigned eshu-hq issue or epic through implementation, review, promotion, and a verified merged/closed outcome — worktree per leaf, PR monitoring, to closure.
---

# Issue driver

Scope: this is the `eshu` layer of the kit. Relative `docs/` and `scripts/` paths resolve in the consuming repo checkout; adapter placeholders map in `templates/repo-overlay/eshu-adapter.md` (and the consumer repo overlay). Skill-to-skill links resolve in-kit.

Use for assigned issues in `eshu-hq` repos. A request to edit skills or open a PR
alone does not authorize driving issues through merge and closure. Follow the
user's requested endpoint and existing session grants; skill invocation never
adds authorization for external actions or peer-owned work.

## Pre-Flight Drive Checklist

- **Step back and delete complexity (2x Repeat-Fix Escalation):** before editing any hot query, queue, or backfill file, run `git log --oneline --since='30 days ago' -n 10 -- <file>`. If that surface was already patched for performance, contention, or stalls **2+ times in the last 30 days**, stop patching the symptom and run [architect](../../core/architect/SKILL.md) + [correct](../../core/correct/SKILL.md) to propose a Level-1 structural simplification or deletion.
- **Retirement / Deletion Contract:** do not close any cutover or migration epic until its **Deletion Leaf** (removing old tables, indexes, triggers, fallback paths, env vars, and backfill loops) is either merged or formally `DEFER:`ed with a tracked issue and target release.
- Sweep acceptance criteria against live `origin/main`, group leaves into parallel DAG waves with disjoint file ownership, post a claim comment before the first edit, create one worktree per leaf, commit before dispatching subagents, propagate active `DERIVED:` constraints, require a Return Packet (`UNIT`, `VERDICT`, `REASON`, `EVIDENCE`, narrow `SCOPE`), and enforce the 3-attempt plan-escalation cap.
- Run `make pre-push` once per PR (opening push only), arm the CI watcher in the same turn as `gh pr create`, fix every failing GHA check and actionable review/reviewd finding, resolve every addressed thread via GraphQL (`0` unresolved before merge), and close idle workers immediately.

## Establish The Work Set

Require issue numbers or URLs from the request; do not invent them. Read each
issue's title, body, labels, and state. For epics, recursively enumerate children
and deduplicate leaves, stopping cycles. Restate each leaf's problem, acceptance
criteria, and affected flow, then group leaves into explicit **DAG waves** where
parallel lanes own disjoint files and every sequential arrow (`Wave N -> Wave N+1`
or `Unit X -> Unit Y`) names either a **data/contract dependency** or a
**shared-surface collision** (per `[fill-in: orchestration model — this repo's agent orchestration doc]`).
Run a fan-in verification barrier before launching downstream waves.

Read-only exploration may proceed within authorized scope. Continue to
implementation when scope and acceptance criteria are clear and authorized; take
unresolved decisions to an arbiter model instead of asking (never introduce a
second plan approval). Check open PRs and recent commits before claiming a leaf,
respect peer ownership, post a claim comment naming owned files before the first
edit, and re-read sibling claim comments at each push. Sweep every acceptance
criterion against current `origin/main` first so already-satisfied criteria are
not re-implemented, **and run a premise check**: if an open PR already targets
the issue, switch to verifying that fix instead of authoring a competing PR; if
the issue's requested mechanism contradicts current architecture or is obsolete,
escalate the premise to an arbiter before creating a worktree.

Create one worktree per leaf and verify its path before editing. Load the minimum
project skills matching its touched surfaces (for non-trivial boundary-crossing
features, run [architect](../../core/architect/SKILL.md) before coding). Preserve
TDD, package ownership, graph/query truth, performance/concurrency proof,
private-data boundaries, and the prohibition on shared-worktree stashes. Commit
before dispatching any subagent, pass the verified absolute worktree path
(`git worktree list --porcelain`), explicit file list (`git diff --name-only`
/ `rg --files`), and the governed skills matching touched surfaces (`publish`,
`diagnostic-rigor`, `mcp-call-rigor`, `golang-engineering`, `postgres-rigor`,
`folder-doc-keeper`) so workers load them on turn 1 instead of tripping edit
guards. For `agy` subagents, default to `neon-high` (avoid `hydrogen` tiers for
code reading), require `rg --files` before `read_file` on unverified paths, and
reuse existing `define_subagent` names (or suffix per role) to avoid duplicate
registration errors. Re-verify every subagent finding yourself before acting on
it, and run `make verify` (or the repo's check) after the final edit—including
small doc or comment tweaks—before handing back or pushing. Require every delegated leaf to end with a structured unit Return Packet
(`UNIT`, `VERDICT`, `REASON`, `EVIDENCE`, narrow `SCOPE`, optional `DERIVED` —
reject wildcard scopes or `PASS` without verifiable evidence, per
`[fill-in: orchestration model — this repo's agent orchestration doc]`). Keep
worker bars crisp: the bar stated in a subagent's handoff is the whole bar (do
not invent extra gates or sign-offs above it), spawn **fresh subagents by
default** for fix rounds and retries (carrying the original brief, later
directives, active `DERIVED:` constraints, and prior branch/report), and probe
liveness by side effects rather than status prose. Enforce the **3-attempt
plan-escalation cap**: record each failed round's failure mode and any `DERIVED:`
constraint before retrying; after 3 failed fix rounds on the same unit or
finding, stop patching the same plan and escalate with raw observations from all
3 attempts to [architect](../../core/architect/SKILL.md) (design/decomposition
flaw) or `arbiter-eshu` (disputed finding, design fork, or waiver). At each
fan-in barrier, log newly discovered `DERIVED:` constraints into the goal TSV
trail via [show-me-your-work](../../core/show-me-your-work/SKILL.md), extract
active constraints (`bash "$LOG_SH" --constraints <logfile>`, resolving
`$LOG_SH` from `show-me-your-work`'s `scripts/log.sh`), and inject them
into subsequent leaf handoff packets. Stop idle executors and arbiters
immediately; stop a reviewer when its PR merges or closes.

## Implement And Promote Each PR

1. Implement and commit with focused verification from
   `docs/public/reference/local-testing.md` (runtime changes also require
   performance/no-regression and operator evidence; for any newly added Go
   package in the consuming `eshu` checkout, run
   `ESHU_MUTATION_BASE=origin/main bash scripts/verify-go-mutation.sh` locally
   before the opening push — if that script does not exist in the checkout,
   stop and report the missing gate as `NOT_CHECKED` rather than claiming
   conformance). Before editing any hot query, queue, or backfill file, run
   `git log --oneline --since='30 days ago' -n 10 -- <file>` and escalate to
   `architect` + `correct` if it already has 2+ perf/contention/stall fixes in
   the last 30 days.
2. Verify `gh` authentication (or note equivalent connector fallback), fetch
   `origin`, rebase on fresh `origin/main`, rerun affected proof, inspect for
   unrelated reversions, and for Go changes run `cd go && go vet ./...`.
3. Run the complete preliminary `code-review` on the rebased diff (separate
   context when available; otherwise name self-review and its limitation), except
   when `code-review`'s [Rebase Waiver](../code-review/SKILL.md#rebase-waiver)
   grants row 4a, tier S, a waiver note, or scoped re-review. Fix P0/P1/blocking
   P2 findings, rerun affected proof, and repeat until zero blockers remain (stop
   and escalate after 3 failed fix rounds on the same finding per the 3-attempt
   plan-escalation cap).
4. Capture the clean verdict with `ci-gates review-attest capture`. Run
   `make pre-push` **once per PR** on the opening push (never on row 4a, tier S,
   or an owner push order; later pushes run focused proof only; `make pre-pr` is
   only for package moves, reproducing a CI red, or owner request). Keep the
   shared machine quiet: inspect the live-gate lock, pause other gates during
   wall-time proofs (`[fill-in: timing proof rules — this repo's wall-time proof rules]`),
   and never kill another session's gate.
5. Verify with `ci-gates review-attest verify`. Any edit or changed base/claim/packet
   voids the receipt except under `code-review`'s Rebase Waiver. On preflight
   failure, diagnose, fix, rerun affected proof, and repeat preliminary review
   before retrying. Once pushed, CI and `reviewd` decide the merge
   (`[fill-in: merge rule — this repo's merge bar: when a PR may merge]`); on a
   red gate, reproduce and fix it locally (even when pre-existing on `main` or
   unrelated to the PR diff).
6. Push the reviewed head (`--force-with-lease` on authorized rebases) and verify
   remote SHA equals local HEAD. No edits between verified attestation and push.
   On a busy trunk, avoid infinite rebase-CI loops: before rebasing a green PR,
   check whether trunk touched overlapping files, callers, or lockfiles, and
   stop to investigate on the 3rd consecutive rebase of the same PR. Never
   loosen a gate, budget, or allowlist without independent verifier proof and
   coordinator/arbiter countersign. An explicit owner push order overrides
   floor/review/receipt for that one push (`code-review`, Owner push order).
7. Arm the CI watcher in the same turn as `gh pr create`
   ([babysit-prs.md](../session-lifecycle/references/babysit-prs.md) — use
   `scripts/watch-pr.sh` in any repo, or `/tmp/pr-watch` in Eshu; on Muse, run
   it inside `monitor` with `persistent: true` and never snooze with
   `report_progress` while an open PR has no live watcher) and follow
   [monitoring.md](references/monitoring.md). Never request a GitHub Copilot
   review; triage any unrequested comment like any reviewer's. Request owner
   review at creation; silence is never unavailability (positive decline/absence
   plus 24h minimum only; self-opened PRs under owner credentials wait for
   explicit owner review/merge action). Fix every failing GHA check — even
   when your PR diff did not cause it (pre-existing on `main`, flaky test, or
   lint/contract drift); never waive a red check as pre-existing or unrelated.
   Inspect all inline review threads and top-level review bodies (including
   `reviewd`'s verdict summary), address every actionable finding, push, wait
   for fresh green CI and `reviewd` (`state == SUCCESS`, clean verdict) on the
   fixing SHA, reply with the fixing SHA, resolve every addressed thread via
   the GraphQL API (`resolve-review-threads` / `threads.sh resolve`), and
   re-query to confirm `0` unresolved threads.
8. Merge only when authorized, checks are stably green (two consecutive reads)
   with zero failing GHA checks and `reviewd` completed with `state == SUCCESS`
   and a clean verdict (never absent, pending, failure, or error), `0`
   unresolved threads, and local HEAD equals PR head. Run
   `bash .agents/skills/issue-driver/scripts/pr-readiness.sh --pr <pr> --expect-head <sha>`
   (and `bash scripts/dev/pre-enqueue-check.sh <pr> <reviewed-head-sha>` in Eshu) before merge
   (an authorized merge with clean preliminary + hosted reviews needs no third
   arbiter unless a finding is disputed or a shared contract moved). Verify
   `MERGED` via GitHub API. Do not close a cutover/migration epic until its
   Deletion Leaf is merged or formally `DEFER:`ed with a tracked issue and
   target release.

For long-running `/goal` drives, load [sustained-drives.md](references/sustained-drives.md).

## Issue Filing, Goal Ledgers, Defects, And Completion Evidence

Follow [issue-and-closeout.md](references/issue-and-closeout.md) for:
- **Before You File An Issue** (inline-fix vs search-first vs single-problem rules),
- **Issues Created During A Goal** (goal ledger, existing labels only, epic link, in-goal work or arbiter `DEFER:`),
- **Defects Found During The Drive** (inline vs follow-up routing), and
- **Completion Evidence** (direct GitHub API `CLOSED`/`MERGED` verification, zero unresolved threads, two stable CI reads, and full local-testing proof).

Small in-session friction (a skill, hook, script, or doc that misled the session)
takes [papercut](../../core/papercut/SKILL.md) instead of a full issue so the
`skill: <name>` join-key stays canonical for `/debrief`:

```bash
bash "$KIT/scripts/file-papercut.sh" file --skill <name> --title "<summary>" \
  --tried "<action>" --expected "<promised>" \
  --happened "<observed>" --fix "<smallest fix>"
```
