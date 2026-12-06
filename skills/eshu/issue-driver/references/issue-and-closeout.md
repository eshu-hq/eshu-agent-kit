# Issue Filing, Goal Ledgers, Defect Routing, And Completion Evidence

Detailed rules referenced from [issue-driver/SKILL.md](../SKILL.md).

## Before You File An Issue

Filing is not deferring. Settle these before creating an issue:

1. **Fix inline when it fits this PR:** A doc line, test, comment, or small cleanup on files this PR already touches belongs in this PR.
2. **Search first:** Run `gh issue list --state open --search "<keywords>"` and inspect open epic children; comment on a matching issue instead of opening a duplicate.
3. **Worth-Filing Gate:** Every new issue must pass the Worth-Filing Gate in [code-review/references/merge-bar.md](../../code-review/references/merge-bar.md#the-bar) (plain-English real-world impact + observed evidence; speculative/unmeasured nits become P3 notes or inline comments, never GitHub issues).
4. **One problem per issue:** File only work that needs a design decision, separate measurement/proof, unavailable access, or another package owner. Do not bundle unrelated problems or split premature follow-ups off an unbuilt feature (fold them into the parent's `## Acceptance criteria`).

## Issues Created During A Goal

Every GitHub issue created during a goal MUST, in the same turn and before work on it starts:

1. **Enter the goal ledger:** The issue-capture hook appends created issues to `<goal file>.issues` (`[fill-in: issue capture hooks — this repo's issue-capture hook doc]`); add it manually only if missed. Add it to the goal's GitHub Project/milestone when named and accessible — never invent a project number.
2. **Use existing labels only:** Pick at least one label from `gh label list`; never invent one (note the gap in the issue/inventory instead).
3. **Link an epic only on direct deliverables:** Search open `type:epic` issues and add `Part of #<epic>` only when the issue directly implements or unblocks a stated deliverable/criterion of that epic. Incidental defects (unrelated bugs, CI flakes, toolchain pins, orthogonal cleanups) use `Refs #<issue>` or `Discovered during #<epic>`, never `Part of #<current epic>`.
4. **Be worked in-goal or deferred by arbiter:** Work it now (in a parallel lane where safe). The only other exit is a `DEFER: #N <issue-comment-url>` ledger line pointing at the GitHub arbiter ruling comment (or an untracked local ruling file; never commit rulings under `docs/internal/arbiter/`).

Propagate these four rules to every subagent/workflow on the goal.

## Defects Found During The Drive

Fix related defects inline when they fit the authorized change and proof. Classify other findings using `code-review`'s merge bar and Worth-Filing Gate. Take unresolved design decisions to an arbiter model, not the owner; file real follow-up issues inside the goal ledger and report additions explicitly.

- Fold small defects into an open goal PR touching the same file; do not open a PR for one or two Markdown files unless that is the deliverable or repairs `main`.
- Organize lanes into explicit **DAG waves** by disjoint file ownership (`[fill-in: orchestration model — this repo's agent orchestration doc]`), clearing a fan-in verification barrier before downstream waves.
- Apply the **3-attempt plan-escalation cap** (stop patching after 3 failures and escalate with raw observations to `architect` or `arbiter-eshu`).
- Record intra-goal traps as `DERIVED:` rows via [show-me-your-work](../../../core/show-me-your-work/SKILL.md) and inject `bash "$LOG_SH" --constraints <logfile>` into subsequent leaf briefs rather than editing permanent repo docs mid-goal.

## Completion Evidence

Report commands and results once with durable links at the endpoint (do not repaste an unchanged checklist every turn). A merged/closed drive is complete only when:

- Every delegated leaf returned a validated Return Packet (`UNIT`, `VERDICT: PASS`, verifiable `EVIDENCE`, narrow `SCOPE`) matching the PR/merged state, and intra-goal `DERIVED:` constraints are in the TSV trail.
- GitHub directly reports every assigned leaf/epic `CLOSED` and its PRs `MERGED` (`gh issue view`/`gh pr view --json state`).
- Every follow-up is closed or deferred with owner agreement.
- GraphQL review-thread queries confirm `0` unresolved threads and every review-body/issue-comment finding is dispositioned.
- Final review has `P0=0`, `P1=0`, `P2-blocking=0`, with any deferred P2 linked to an issue, carrying owner agreement and its verbatim severity-table category.
- Unavailable requested reviewers (if any) are named in the PR.
- Promotion record includes preliminary review counts, reviewed inputs, preflight command/result, verified receipt (or row 4a / tier S record), and two stable CI reads tied to the current head.
- Full verification from `docs/public/reference/local-testing.md` ran with exact tool versions and captured results before closing an issue as fixed.
- **Already-merged performance PRs:** Do not hold an issue open for retroactive before/after paperwork once its fixing PR is `MERGED`. Close on a fast current-state check (`git merge-base --is-ancestor <merge-sha> origin/main`, current tests or live read-only health showing no regression, no open post-merge regression issue) citing the PR URL, merge SHA, and check result; hold open only for a blocking live rollout gate.

If the request ends at PR creation, report the PR and pending CI/review state without claiming merge/close completion or continuing into an unauthorized merge.
