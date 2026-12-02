# Agent Orchestration Contracts

Companion reference to [Agent Orchestration Model](agent-orchestration.md).
That document owns roles, model tiers, harness bindings, and the gate floor;
this document owns the execution contracts that keep multi-wave Loops-and-Graphs
runs bounded, verifiable, and collision-free:

- [Return Packet](#return-packet)
- [3-Attempt Plan-Escalation Cap](#3-attempt-plan-escalation-cap)
- [DAG Wave Edges](#dag-wave-edges)
- [Learned Constraints Propagation](#learned-constraints-propagation)
- [3-Lane Reversibility Consent Mapping](#3-lane-reversibility-consent-mapping)

## Return Packet

Every delegated leaf (`scan-eshu`, `develop-eshu`, `debug-eshu`, `perf-eshu`,
`review-eshu`, their `-deep` variants, and preflight leaves) MUST end its
handoff with a structured unit Return Packet:

```text
UNIT: <issue/wave/lane id>
VERDICT: PASS | FAIL | BLOCKED | ESCALATE
REASON: <one-line cause or outcome; required on FAIL/BLOCKED/ESCALATE>
EVIDENCE: <exact command(s), exit code(s), HEAD=<sha>, artifact path(s), or API read>
SCOPE: <exact comma-separated touched files or surface boundary — narrow, never a wildcard>
```

Optional sixth line when the leaf discovers a session-scoped trap that future
waves must obey:

```text
DERIVED: <newly discovered constraint, or "none">
```

### Verdict semantics

| Verdict | Meaning | Coordinator action |
|---|---|---|
| `PASS` | Unit met its handoff acceptance bar with reproducible proof. | Re-verify evidence, accept the unit, extract any `DERIVED:` row. |
| `FAIL` | Acceptance check or gate failed within current scope. | Record failure mode and count the attempt against the 3-attempt cap. |
| `BLOCKED` | Missing prerequisite, external dependency, or ungranted consent stops progress. | Resolve the prerequisite, obtain required authorization, or escalate. |
| `ESCALATE` | Plan/decomposition flaw, disputed finding, waiver need, or 3-attempt cap hit. | Stop patching the same plan; route to `architect` or `arbiter-eshu`. |

### Coordinator validation rules

Reject a Return Packet and treat the handoff as incomplete when any of these
hold:

1. **`SCOPE` contains a wildcard or vague group** (`*`, `go/...`, `docs/*`,
   `all modified files`, or an unnamed directory). Require the exact file list
   or single bounded surface.
2. **`VERDICT: PASS` lacks verifiable `EVIDENCE`** — every `PASS` MUST cite the
   exact command(s) and exit code(s), commit `HEAD=<sha>`, artifact path, or
   live API read that proves the bar. Prose confidence is not evidence.
3. **`FAIL`, `BLOCKED`, or `ESCALATE` omits `REASON`** or gives a non-actionable
   summary instead of the concrete failing check or blocking condition.
4. **Unverified claims** — the coordinator MUST verify the reported `HEAD`,
   touched files (`git diff --name-only`), and key gate outputs before
   accepting the packet or relaying its claims to a downstream wave.

Done when every leaf in the wave has returned a validated packet whose `SCOPE`
matches its assigned boundary and whose `EVIDENCE` is verified at its reported
`HEAD`.

## 3-Attempt Plan-Escalation Cap

A coordinator or leaf MUST stop retrying after **3 failed fix rounds** on the
same `UNIT`, review finding, or blocker. A fourth patch against the same plan
burns budget without questioning the underlying assumption.

1. **Attempt 1 fails:** record the concrete failure mode (exact command, exit
   code, and root symptom) plus any `DERIVED:` constraint before launching
   Attempt 2 with a fresh leaf carrying the prior failure record.
2. **Attempt 2 fails:** check whether the failure mode changed or the premise
   broke; record the second failure mode and any `DERIVED:` constraint before
   launching Attempt 3.
3. **Attempt 3 fails:** **STOP patching the same plan.** Do not launch a fourth
   fix round. Emit `VERDICT: ESCALATE` and build an escalation packet containing
   the raw observations from all 3 attempts:
   - exact commands, exit codes, and failing output excerpts from attempts 1–3,
   - commit `HEAD` SHAs or diffs tried,
   - every active `DERIVED:` constraint, and
   - the specific assumption that failed to hold.

### Escalation routing

| Failure class | Escalation target | Expected output |
|---|---|---|
| Design flaw, boundary mismatch, or broken work decomposition | [architect](../../skills/core/architect/SKILL.md) | Revised data shape, boundary, or wave split before resuming implementation. |
| Disputed review finding, design fork with two viable options, waiver request, or irreversible act | `arbiter-eshu` (per [Roles, models, and tools](agent-orchestration.md#roles-models-and-tools)) | Binding `RULING:` recorded by the coordinator before resuming. |

Leaf preflight loops obey the same ceiling: [executor-preflight](../../skills/eshu/executor-preflight/SKILL.md)
caps self-check reruns at **3 passes** before emitting `VERDICT: ESCALATE`.

Done when the unit converges with a verified `PASS` within 3 rounds, or the 3rd
failure produces an escalation packet with raw observations routed to
`architect` or `arbiter-eshu`.

## DAG Wave Edges

Replace flat serial task lists with explicit **parallel DAG waves** (`Wave 0`,
`Wave 1`, ..., `Wave N`). Serializing independent work wastes wall time;
parallelizing overlapping files causes merge conflicts and silent clobbers.

1. **Declare a disjoint file-ownership matrix per parallel wave.** Every leaf
   scheduled in the same wave MUST own an explicit, non-overlapping list of
   files or surfaces and run in its own isolated worktree (`git worktree`).
   Two parallel leaves MUST NOT edit the same file or share a mutable checkout.
2. **Justify every sequential edge explicitly.** Every sequential arrow
   (`Wave N -> Wave N+1` or `Unit X -> Unit Y`) MUST name one of two valid
   causes:
   - **Data/contract dependency** — the downstream unit consumes a schema,
     interface, generated output, file, or verified proof produced by the
     upstream unit.
   - **Shared-surface collision** — both units must edit the same file,
     registry, lockfile, or exclusive host resource (for example a shared
     live-gate port).
   If neither cause holds, place the units in the same parallel wave instead of
   serializing them.
3. **Enforce a fan-in verification barrier between waves.** Before dispatching
   `Wave N+1`, the coordinator MUST:
   - collect and validate every `Wave N` Return Packet,
   - verify there are no cross-lane file collisions or broken cross-references,
   - run the wave-level verification checks on the integrated state, and
   - extract new `DERIVED:` constraints for the next wave's briefs.

Done when every wave schedule names disjoint file ownership for parallel lanes,
tags every sequential arrow with its data/contract dependency or shared-surface
collision, and clears the fan-in barrier before launching downstream waves.

## Learned Constraints Propagation

During a multi-wave drive, early waves routinely uncover live repository traps
(linter rules, link constraints, schema invariants, harness quirks). Carry
those discoveries forward inside the active goal without bloating permanent
repository docs mid-drive.

1. **Record `DERIVED:` rows in the decision trail.** When a leaf returns a
   non-empty `DERIVED:` line or a fan-in check uncovers an active trap, append
   a `DERIVED:` row to the goal's append-only TSV trail using
   [show-me-your-work](../../skills/core/show-me-your-work/SKILL.md)
   (`skills/core/show-me-your-work/scripts/log.sh`, resolved as `$LOG_SH` in
   consumer checkouts).
2. **Extract active constraints before each downstream dispatch.** Run:

   ```bash
   bash skills/core/show-me-your-work/scripts/log.sh --constraints <logfile>
   ```

   (or `bash "$LOG_SH" --constraints <logfile>` in a consumer checkout) to pull
   the active `DERIVED:` constraints from the current run's TSV trail.
3. **Inject into every downstream leaf brief.** Include the extracted constraints
   verbatim under an `Inherited DERIVED Constraints` block in every subsequent
   parallel or sequential leaf handoff packet (see
   [The handoff contract](agent-orchestration.md#the-handoff-contract)).
4. **Keep promotion separate from in-goal propagation.** `DERIVED:` rows live in
   the goal's scratch/run TSV log and leaf briefs. Only promote a recurring
   constraint into permanent code, lint, tests, or docs via
   [correct](../../skills/core/correct/SKILL.md) (or a dedicated follow-up PR)
   once it proves systemic across runs.

Done when every leaf dispatched after `Wave 0` receives the current
`bash "$LOG_SH" --constraints <logfile>` output (or an explicit `none`).

## 3-Lane Reversibility Consent Mapping

The portable 3-lane reversibility taxonomy is owned in one place by
[goal-creator](../../skills/core/goal-creator/SKILL.md). Do not duplicate its
portable definitions here; use the table below to map Eshu-specific actions
onto those three lanes:

| Lane | Eshu actions | Authorization & gate requirement |
|---|---|---|
| **Lane 1** | Isolated `git worktree` creation, local edits/commits, focused local tests and linters, `executor-preflight`, local `ci-gates review-attest`, preliminary `code-review`, read-only `gh`/API/DB checks, TSV decision logging. | Open by default within the authorized issue/goal scope. Never runs `make pre-push` inside a leaf worker. |
| **Lane 2** | `git push` (`push`, including `--force-with-lease` on feature branches), `gh pr create` (`pr-create` / `pr-open`), `gh pr edit`, `gh issue comment` (claim comments, review replies), `gh issue edit` (`issue-edit`), `gh issue close` (`issue-close`), GraphQL review-thread resolution. | Requires explicit grant in the goal's leading `CONSENT:` line (or `CLAUDE_GOAL_CONSENT` / inline `Consent:` line) plus required pre-push / review gates. |
| **Lane 3** | `gh pr merge` (`pr-merge` / `merge`), release tags/publications (`release`), live cluster or environment deploys (`deploy-*`), force-pushing or mutating protected branches, changing branch protection/rulesets, destructive schema or data migrations. | **Closed by default.** Never included in copy-pasted goal templates. Requires explicit owner authorization for the named act PLUS full mechanical proof (two consecutive green CI reads, clean `reviewd`, zero unresolved review threads, `pr-readiness.sh` / `pre-enqueue-check.sh`, and leading-block `TARGETS:` verification where configured). |

Never self-grant consent, widen a Lane 2 grant into Lane 3, or infer merge
permission from a PR-open grant. For sustained drives, leading-block metadata
headers (`SESSION:`, `CONSENT:`, and `TARGETS:`) are parsed by the Stop hooks
before the first objective line (see
[issue-driver](../../skills/eshu/issue-driver/SKILL.md)). An ungranted Lane 2
or Lane 3 act stops for explicit owner authorization; a disputed boundary or
waiver escalates to `arbiter-eshu`.

Done when every external mutation performed by the drive matches an explicit
Lane 2 or Lane 3 grant and passes its lane's mechanical verification checks.
