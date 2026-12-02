# Issue Filing, Goal Ledgers, Defect Routing, And Completion Evidence

Detailed rules referenced from [issue-driver/SKILL.md](../SKILL.md).

## Before You File An Issue

Filing is not deferring. The issue storm and the goal items that bubbled up
late both came from treating a filed issue as finished work. Settle these first:

1. A fix that fits the files this PR already changes goes into this PR: a doc
   line, a test, a comment, a small cleanup. Do it now; do not file it.
2. Search before you create: `gh issue list --state open --search "<key words>"`
   and the open children of the epic. When one matches, comment on it with what
   you found. Never open a second issue for the same problem.
3. **Worth-Filing Gate (both conditions required):** Before creating any GitHub
   issue — standalone or from a review deferral — verify BOTH:
   - **Plain-English real-world impact:** State clearly what breaks for a user,
     operator, or contributor if we never fix this (wrong answer, outage/stall,
     operator block, or measured cost above budget).
   - **Observed evidence:** Cite a failing test, live query/log/error output, or
     an exact reachable `file:line` code trace. Use `## Theory (not yet proven)`
     with an explicit falsifying check only when missing infrastructure or
     access prevents confirming a concrete symptom directly.
   Purely speculative or theoretical review nits with zero observed incidence
   and no data-corruption or outage risk do **not** get a GitHub issue:
   re-grade them to P3 (in the verdict's P3 list / PR comment) or leave an
   inline code comment.
4. File only real work that passes the Worth-Filing Gate: it needs a design
   decision, its own measurement or proof, access you do not have, or it spans
   more than one package owner. Each issue is exactly one problem: do not
   bundle two problems into one issue, and do not split one unbuilt feature
   into premature follow-up tickets (fold dependent acceptance criteria into
   the parent issue instead).

## Issues Created During A Goal

Every GitHub issue this session creates as part of a goal MUST, in the same
turn that creates it and before work on it starts:

1. Be in the goal's issue ledger. The issue-capture hook records every issue
   it sees created into `<goal file>.issues`
   (`[fill-in: issue capture hooks — this repo's issue-capture hook doc]`); add
   one by hand only if the hook missed it. Also add it to the GitHub
   Project/milestone when the goal names one and access allows — never invent
   a project number. A created issue outside the ledger is an orphan and a
   rule violation.
2. Carry at least one **existing** label, chosen from `gh label list` output.
   Never invent a label; if no existing label fits, say so in the issue and
   the goal inventory instead of creating one silently.
3. Be linked to an epic **only when it directly implements or unblocks a stated
   deliverable or acceptance criterion of that epic**: search open `type:epic`
   issues (`gh issue list --label type:epic --state open`), add
   `Part of #<epic>` to the body, and reference the epic from the goal
   inventory. Incidental defects discovered along the way (unrelated subsystem
   bugs, pre-existing CI/infra flakes, toolchain pins, or orthogonal cleanups)
   MUST NOT carry `Part of #<current epic>`; link them with `Refs #<issue>` or
   `Discovered during #<epic>` instead and state in the inventory that no epic
   fits.
4. Be worked as in-goal work, in a parallel lane where safe, now, not at the
   end. "Filed for later" is not an outcome. The only other exit is a
   `DEFER: #N <issue-comment-url>` line in the ledger pointing at the GitHub
   comment recording the arbiter ruling on `#N` (or an untracked local ruling
   file; never commit ruling files under `docs/internal/arbiter/`). The Stop
   hook refuses `DONE` while a ledger issue is open with neither.

Tell every subagent/workflow on the goal to follow this for issues it creates.

## Defects Found During The Drive

Fix related defects inline when they fit the authorized change and its proof.
Use `code-review`'s merge bar and the Worth-Filing Gate above to classify
blocking, deferrable, and P3 findings (do not file speculative or unmeasured
nits as GitHub issues). A real defect needing a design decision, unrelated
projected-truth changes, or unavailable infrastructure may need separate work.
Take the design decision to an arbiter model, not the owner. Create the
follow-up issue inside the goal and link it to the originating issue (add
`Part of #<epic>` only when it directly advances that epic's stated goal); the
ledger then holds it to the goal.
Do not expand the drive silently: say in the goal report what was added.
A small defect goes into an open PR of this goal that already touches that
file, within the small-change tier. Otherwise file one issue for it (the ledger
holds it to the goal); do not park it on a list nothing checks. Open no PR for
one or two Markdown files unless that is the whole deliverable or it repairs
`main`. At the start of a goal, organize lanes into explicit **DAG waves** by
disjoint file ownership — giving each group one PR, naming either a
**data/contract dependency** or a **shared-surface collision** for every
sequential arrow, and clearing a fan-in verification barrier before launching
downstream waves (per `[fill-in: orchestration model — this repo's agent orchestration doc]`).
Repeated fix rounds on a defect or blocker obey the **3-attempt plan-escalation
cap** (stop patching on the 3rd failure and escalate with raw observations to
`architect` or `arbiter-eshu`). When defect triage or a fan-in check reveals an
intra-goal trap, append a `DERIVED:` constraint to the goal TSV trail via
[show-me-your-work](../../../core/show-me-your-work/SKILL.md) and propagate
`bash "$LOG_SH" --constraints <logfile>` (resolving `$LOG_SH` from
`show-me-your-work`'s `scripts/log.sh`) into subsequent leaf briefs rather than
editing permanent repo docs mid-goal.
A follow-up issue created under this section follows
[Issues Created During A Goal](#issues-created-during-a-goal) in full.

## Completion Evidence

At the requested endpoint, report commands and results once with durable evidence
links; do not repaste an unchanged checklist every turn. A merged/closed drive
is complete only when:

- Every delegated leaf returned a validated unit Return Packet (`UNIT`,
  `VERDICT: PASS`, verifiable `EVIDENCE`, narrow `SCOPE`) whose reported `HEAD`
  and touched files match the merged/PR state, and any intra-goal `DERIVED:`
  constraints are recorded in the run's TSV decision trail.
- GitHub directly reports every assigned leaf and epic `CLOSED` and its PRs
  `MERGED`; use `gh issue view ... --json state` and `gh pr view ... --json state`.
- Every follow-up is closed or explicitly deferred with the owner's agreement.
- Current review-thread API results confirm no unresolved threads, and all
  review-body/issue-comment findings have dispositions. Inline comment REST
  output alone does not expose thread resolution state.
- The final review has P0=0, P1=0, P2-blocking=0. Each deferred P2 has a linked
  issue, owner agreement quoted in the PR, and its severity-table category per
  the merge bar. The verdict includes applicable proof and probes, all five
  passes, cross-pass comparison, generated/docs/private-data scans, and verification.
- The PR says which requested reviewers were unavailable, if any.
- The promotion record includes clean preliminary review counts, reviewed
  inputs, exact preflight command/result, post-preflight head and clean status,
  and a verified receipt, or a row 4a or tier S record. GitHub CI evidence uses
  two stable full-check reads tied to the current head, as monitoring specifies.
- Before closing an issue as fixed, the applicable full verification suite from
  `docs/public/reference/local-testing.md` has run with exact tool versions and
  captured results. A code inspection or unsupported prior summary is not proof.
- **Already-merged performance PRs:** Do not hold an issue open for retroactive
  before/after QA paperwork once its fixing PR is already `MERGED`. Close it on
  a fast current-state health check: confirm the merge commit is an ancestor of
  `origin/main` (`git merge-base --is-ancestor <merge-sha> origin/main`),
  confirm current tests or live read-only health show it is not hurting today
  with no open post-merge regression issue, and close citing the PR URL, merge
  commit SHA, and health check result. Leave a merged performance leaf open
  only when a specific live rollout gate genuinely blocks deployment.

If the request ends at PR creation, report the PR and pending CI/review state;
do not claim the stronger merged/closed completion conditions or continue into
an unauthorized merge.
