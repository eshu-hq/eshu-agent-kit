# Agent Orchestration Model

Design contract for executing Eshu work across multiple harnesses and models
without losing quality. Eshu uses a **tiered model economy**: expensive
reasoning is reserved for decisions that need it, while bounded implementation
uses an execution-focused model under the same quality bar.

## The one principle

**With execution-focused agents, prose is never the quality mechanism.** A model
will paraphrase, skim, or ignore rule text. Quality comes from two things a
model cannot paraphrase away:

1. **The gate floor** — CI and local hooks that pass or fail identically for
   every harness and model ([The gate floor](#the-gate-floor)).
2. **Scope and tool boxing** — a leaf receives a narrow, pre-verified task and
   restricted tools, never trust. The coordinator scopes work; a reviewer checks
   judgment; the gates enforce mechanics.

## Three layers

| Layer | Artifact | Property |
| --- | --- | --- |
| **Constant floor** | CI workflows (`.github/workflows/`), local hooks | Model-independent guarantee across every harness. |
| **Shared brain** | `AGENTS.md`, `skills/` ([skills/registry.md](../../skills/registry.md)), `agents/roles.json` | Single canon for rules, methods, and role/model manifest. |
| **Role shims** | Per-harness agent files rendered by `agents/agent-roles.py` | Thin `(role + permissions + model)` bundles with no rulebook copies. |

There is no `CLAUDE.md`: root `AGENTS.md` is the single root canon, and
`verify-agent-canon.sh` refuses a `CLAUDE.md`.

## Roles, models, and tools

A role earns its existence by having a distinct **job or tool boundary**;
domain knowledge belongs in skills. The `-deep` variants inherit their base
role's method and access at a stronger model tier; `arbiter-eshu` is read-only
and returns a binding `RULING:` for design forks, disputed findings, waivers, or
irreversible acts. `ask-eshu` is intentionally deferred (collides with Eshu's
Ask API surface and built-in explore/plan agents).

**Source of truth:** `agents/roles.json` defines every role, access level, tier,
and per-harness model/effort binding. `agents/agent-roles.py generate` renders
every harness shim, and `agents/agent-roles.py check` fails on drift. Do not
duplicate the role roster or model table in prose; inspect `agents/roles.json`
directly.

### Default model bindings by tier

Match model tier to task difficulty, then dispatch the matching role from
`agents/roles.json`:

- **Arbiter (`arbiter-eshu`):** design fork, disputed finding, waiver, or
  irreversible act that evidence alone cannot settle.
- **Deep (`*-deep`):** cross-system root cause, architecture, intermittent
  performance, concurrency/schema implementation, or difficult final diff review.
- **Workhorse (base roles):** default implementation, diagnosis, performance
  analysis, and review.
- **Fast (`scan-eshu`):** bounded read-only evidence scans and lookups.

The coordinator picks the tier when dispatching; a leaf never downgrades its
own model. Override OpenCode models locally via `opencode run --model`,
`/models`, or `OPENCODE_CONFIG_CONTENT` rather than editing tracked role files.

### Harness binding caveats

- **Peer messaging vs dispatch:** leaf roles cannot spawn subagents, and peer
  messages never grant approval or expand permissions.
- **Read-only boxing:** read-only sandboxes (OpenCode shell-denied, Muse
  `:read-only`, Cursor `readonly: true`) may block proofs that write artifacts;
  the coordinator runs blocked proofs and hands outputs back.
- **Claude:** role frontmatter applies only when the named agent type is
  selected; agent-team teammates must load skills explicitly in their task body.
- **Codex:** directory-discovered `.codex/agents/*.toml` files MUST define a
  non-blank `developer_instructions` field — without it, Codex silently drops
  the role at startup and its model never binds. Project-layer `.codex/` is
  disabled until the worktree's absolute path is marked `trust_level = "trusted"`
  in `~/.codex/config.toml`. Read-only reviewers set
  `approval_policy = "on-request"` so network reads for live GitHub truth are
  not rejected under `approval_policy = "never"`. When custom-role selection is
  unavailable, launch via `agents/agent-roles.py codex-exec ROLE TASK`.

### Goal and skill prompts

Users enter via `/goal` or `GOAL:` naming project skills rather than role names.
For the task-to-skill lookup and canonical skill names (resolving legacy
`eshu-<name>` or plugin `eshu-agent-kit:<name>` prefixes), see
[skills/registry.md](../../skills/registry.md). The coordinator owns the goal,
loads its skills, and routes each bounded phase to the matching role; small
coupled work stays inline.

## The handoff contract

Every implementation handoff from the coordinator MUST be a machine-followable
spec containing:

1. **Surface** — exact file(s), one disjoint ownership boundary.
2. **Acceptance test** — failing test or check defining done (TDD seed).
3. **Gate commands** — exact commands to run and report.
4. **Out of scope** — explicit boundaries not to cross.
5. **Ownership / parallel-work note** — active surfaces read live (`gh pr list`,
   `git worktree list`), never hard-coded issue numbers.
6. **Performance packet (when applicable)** — primary metric boundaries,
   baseline manifest, proven hypothesis, exactness/concurrency evidence, target
   gap, and resource envelope.
7. **Head line and inherited constraints** — branch name,
   `HEAD=<sha> BASE=<sha> RE:<request-id>`, and active `DERIVED:` constraints
   from the goal TSV trail.

Every leaf ends its handoff with a Return Packet (`UNIT`, `VERDICT: PASS|FAIL|BLOCKED|ESCALATE`, `REASON` on non-PASS, exact `EVIDENCE` command/exit/HEAD, non-wildcard `SCOPE`, optional `DERIVED:` trap). Cap fix retries at 3 rounds on the same unit, then emit `ESCALATE` with raw observations to `architect` (design/split flaw) or `arbiter-eshu` (disputed finding/waiver/irreversible act). Propagate active `DERIVED:` rows from [show-me-your-work](../../skills/core/show-me-your-work/SKILL.md) (`log.sh --constraints <logfile>`) into downstream briefs. Map external mutations through the 3-lane consent model in [goal-creator](../../skills/core/goal-creator/SKILL.md) (Lane 1 local/read-only open; Lane 2 push/PR/issue writes need explicit `CONSENT:`; Lane 3 merge/release/deploy/destructive closed by default).

## Dispatch

Route by phase: lookup -> `scan-eshu`; implementation -> `develop-eshu`;
unknown-cause failure -> `debug-eshu` (then `develop-eshu`); performance ->
`perf-eshu` (then `develop-eshu`); final diff / PR readiness -> `review-eshu`;
judgment-heavy cases -> `-deep`; unsettled fork / waiver / irreversible act ->
`arbiter-eshu`. Sequence accuracy before performance, prove the theory cheaply
before dispatching implementation, and keep long waits, build polling, and
GitHub bookkeeping with the coordinator or scripts.

Organize multi-lane work as parallel DAG waves with disjoint file ownership (isolated `git worktree` per parallel leaf), sequential edges only for data/contract dependency or shared-surface collision, and a fan-in verification barrier before downstream dispatch:

- **Commit before dispatching any subagent** so the working tree is restorable
  from `HEAD`.
- **Re-verify every subagent report** against the diff, source, or rerun before
  treating Return Packet claims as settled.
- **Poll liveness at most every 60 seconds** using running process, new commits,
  or active harness state — never file mtime.

## The gate floor

Blocking CI enforces Go tests, race detector, `golangci-lint` (including the
500-line cap), `gofumpt`, structural drift gates (`static-contract-gates.yml`,
`mcp-schema-drift.yml`, `golden-corpus-gate.yml`), security scans
(`security-scan.yml`), `mkdocs --strict`, license/whitespace hygiene, and
`verify-agent-hygiene.yml`. Independent `code-review` remains the semantic
judgment gate.

## Where rules live

Rules live once in `AGENTS.md`, never copied into role shims. Inline only role
boundaries or actions whose ambiguity can mutate external state before CI runs;
let CI and [hooks/README.md](../../hooks/README.md) enforce the rest. For per-harness
installation and wiring, see [docs/reference/README.md](../reference/README.md).

## Token-budget optimization

1. Executor completes TDD implementation and focused local proof.
2. Run preliminary full `code-review` on the final rebased diff until
   `P0=0, P1=0, P2-blocking=0` (or follow its Rebase Waiver table).
3. Capture a `ci-gates review-attest` receipt for the clean preliminary review.
4. Run `make pre-push` once when ready to push (add `make pre-pr` for risky
   change classes).
5. Verify the receipt against post-preflight inputs; a match avoids a second
   semantic review. Any edit, base change, or claim change invalidates it.
6. Push the reviewed diff and let CI and external reviews gate merge.
