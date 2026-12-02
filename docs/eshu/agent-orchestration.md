# Agent Orchestration Model

This document is the canon for **how Eshu work is executed across multiple
harnesses and models without losing quality.** It applies whether the work
runs in Claude Code, Codex, opencode, pi, or any future harness, and regardless
of provider, model family, or reasoning tier.

It exists because Eshu is worked through a **tiered model economy**: expensive
reasoning is reserved for decisions that need it, while bounded implementation
can use an execution-focused model. The workflow must hold the same quality bar
regardless of provider or price tier.

> This is a design contract, not a tutorial. Harness-specific wiring lives in
> each harness's config; the binding rules live in `AGENTS.md`.

## The one principle

**With execution-focused agents, prose is never the quality mechanism.** A model
will paraphrase, skim, or ignore parts of any rule file. Quality therefore
comes from two things a model cannot paraphrase away:

1. **The gate floor** — CI (and local hooks) that pass or fail the same way no
   matter who wrote the code. See [Gate Floor](#the-gate-floor).
2. **Scope and tool boxing** — a weak model receives a *narrow, pre-verified
   task* and *restricted tools*, never trust. The user or active primary agent
   scopes the work; a reviewer checks the judgment; the gates catch the mechanics.

Build for the assumption that an executor may miss half the prose. The agent
prose only routes role → permissions → tools; it is not the thing that protects
the codebase.

## Three layers

| Layer | Artifact | Property |
| --- | --- | --- |
| **Constant floor** | CI workflows (`.github/workflows/`), local hooks | Runs identically for every harness and model. The only truly model-independent guarantee. |
| **Shared brain** | `AGENTS.md`, `.agents/skills/`, `.agents/roles.json` | One rule and method canon, plus one role/model manifest. |
| **Role shims** | Per-harness agent configs (`.opencode/agent/*.md`, `.claude/agents/*.md`, `.codex/agents/*.toml`, `.cursor/agents/*.md`, `.agents/agents/*.md` for Muse) and Codex/Muse launchers | Thin `(role + permissions + model)` bundles. No rulebook copies — the method lives in the skill they load. |

The shared brain is loaded by every harness through its native mechanism:
Claude Code, Codex, and opencode all read `AGENTS.md` natively; per-directory
`AGENTS.md` files scope rules for Codex
and for Claude Code. There is no `CLAUDE.md`: it would make Claude read it
instead of every `AGENTS.md`, and `scripts/verify-agent-canon.sh` refuses one.
Skills are symlinked into `.claude/skills/` and `.codex/skills/`, auto-discovered
by opencode from the `.agents/skills/` project compatibility source, and discovered directly by Muse from `.agents/skills/`.

## Roles, models, and tools

An agent earns its existence when it has a distinct **job or tool boundary**.
Knowledge differences belong in skills. The `-deep` variants are explicit
escalation points for the same job and skill body, so the coordinator can choose
a stronger model without copying the method. OpenCode roles pin their tier model
in the tracked file, from `models.opencode` in `.agents/roles.json`, like the
codex and claude bindings do; a contributor overrides a role's model with
`opencode run --model`, `/models`, `OPENCODE_CONFIG_CONTENT`, or a personal
config directory instead of editing the tracked file. Under that contract, the
opencode roster is:

| Role | Runtime model binding | Tools | Responsibility |
| --- | --- | --- | --- |
| **Scanner** (`scan-eshu`) | pinned `fast` tier | read-only | Gather bounded evidence and return a cited handoff. |
| **Executor** (`develop-eshu`) | pinned `workhorse` tier | full write, **one surface at a time** | Implement one scoped task and run focused proof; the coordinator owns promotion and publication. |
| **Debugger** (`debug-eshu`) | pinned `workhorse` tier | **read, no write** | Diagnose to root cause from available observations; request command results from the coordinator when the harness blocks shell execution. |
| **Performance engineer** (`perf-eshu`) | pinned `workhorse` tier | **read, no write** | Analyze measurements through `performance-rigor`; route proven code changes to the executor. Loads [`performance-map.md`](https://github.com/eshu-hq/eshu/blob/main/docs/internal/performance-map.md). |
| **Reviewer** (`review-eshu`) | pinned `workhorse` tier | **read, no write** | Run `code-review` against final diffs and PR evidence. Keeps judgment separate from authorship. |

`debug-eshu-deep`, `perf-eshu-deep`, `develop-eshu-deep` and
`review-eshu-deep` inherit their base role's method and access but use the deep
tier. `arbiter-eshu` is read-only and runs on its own arbiter tier: it decides a
design fork, a disputed finding, a waiver, or an irreversible act, and returns
a ruling that starts with `RULING:` as its final message; the coordinator
records it. The manifest is the only place to change their model choices or shared role instructions.

Concurrency is a conditional method, not a separate job: the debugger,
performance agent, developer, or reviewer loads `concurrency-deadlock-rigor`
when the surface involves races, leases, queues, or shared-state ordering.

`ask-eshu` (read-only Q&A) is intentionally **deferred**: it overlaps
opencode's built-in `explore`/`plan` agents and its name collides with Eshu's
own Ask product surface (`POST /api/v0/ask`). Add it only when a distinct need appears.

OpenCode provides no credit-aware automatic provider failover; when a provider
is exhausted or a contributor wants different economics, override the agent key
in local config rather than editing the tracked role file (replace placeholder
IDs with `opencode models` output):

```bash
OPENCODE_CONFIG_CONTENT='{"agents":{"perf-eshu":{"model":"<provider>/<model-id>#high"}}}' opencode
```

### Default model bindings by tier

The tracked choices live in `.agents/roles.json`; the table below describes
the routing rule. Match model capability to task difficulty, then pick the
role for the harness in play:

| Tier | Reach for it when | Role examples |
| --- | --- | --- |
| **Arbiter** | a design fork, disputed finding, waiver, or irreversible act that evidence alone cannot settle | `arbiter-eshu` |
| **Deep** | difficult cross-system root cause, architecture, intermittent performance, concurrency or schema implementation, final review of a difficult diff | `debug-eshu-deep`, `perf-eshu-deep`, `develop-eshu-deep`, `review-eshu-deep` |
| **Workhorse** | default implementation, diagnosis, performance, review | `develop-eshu`, `debug-eshu`, `perf-eshu`, `review-eshu` |
| **Fast** | bounded evidence scans and lookups | `scan-eshu` |

**Kimi K3** sits outside the ladder — it has no cheaper variant to downshift to,
so run it **always at high effort**, reached for deliberately as a strong
cross-family workhorse or as an independent verifier in adversarial-verification
passes (a different model lineage catches what a single family rationalizes
away).

The manifest currently maps these tiers to Claude Haiku/Sonnet/Opus,
Codex Luna at high effort and Sol at medium or high effort, `muse-spark-1.3`
at low/high effort with `muse-wonder-full-1.0` at xhigh for the deep tier,
and OpenCode DeepSeek Flash at the low variant with
DeepSeek V4 Pro at the high or max variant. The arbiter tier is Claude Fable and Codex Astra, both
at high effort rather than xhigh to limit token cost on those models,
`muse-wonder-full-1.0` at xhigh, and OpenCode MiniMax-M3, a family distinct from both OpenCode
build tiers; MiniMax-M3 exposes no effort variants, so its pin is the bare
model reference. The OpenCode `#variant` suffix is how that harness carries
reasoning effort, the peer of the `effort` field the other harnesses use.
When a Codex spawn tool selects a custom role, that role file takes
precedence over a spawn model override. If custom-role selection is absent,
the coordinator passes the manifest model and effort explicitly or uses
`codex-exec`. The main session model is independent. The coordinator selects
the tier when it dispatches; a leaf agent does not downgrade its own model.
Muse spends `muse-wonder-full-1.0` only on its deep and arbiter tiers (xhigh).

### Goal and skill prompts

The normal entry point is a goal naming project skills; the user does not name
a role or invoke `agent-roles.py`. The three `UserPromptSubmit` hooks run
`scripts/goal-role-router.py` on explicit `/goal` or `GOAL:` prompts with named
Eshu skills, reading `.agents/roles.json` to inject candidate phase roles
(model, effort, access) without launching a worker. An explicit `/goal goal.txt`
or `goal.md` reads up to 64 KiB from the workspace or matching Claude scratchpad,
and the Claude/Muse goal refresher retains it across turns.

The coordinator owns the goal, loads its skills, and routes each bounded phase
to the matching role (`scan-eshu`, `debug-eshu`, `develop-eshu`, `review-eshu`)
rather than assigning the whole goal to the first match. Skill names describe
methods, not automatic model switches (`issue-driver` stays with the
coordinator; `concurrency-deadlock-rigor` refines the worker handling a race).
Preserve explicit phase ordering, ownership, and model choices; keep small
coupled work inline in the main session. Resolve `eshu-<name>` (or plugin
`eshu-agent-kit:<name>`) to the canonical name below — never report a missing
skill. OpenCode roles bind the same manifest tiers via frontmatter.

### Task-to-skill map

Use this lookup for ordinary tasks as well as goal phases. The skill body in
`.agents/skills/` remains the source of truth for its method.

| Task | Skill |
| --- | --- |
| Diagnose unexplained runtime, backend, or queue behavior | `diagnostic-rigor` |
| Benchmark, optimize, or validate a performance claim | `performance-rigor` |
| Postgres SQL, schema, transactions, locks, or queue claims | `postgres-rigor` |
| Go code or tests | `golang-engineering` |
| Cypher, graph queries/writes/indexes, backend dialect | `cypher-query-rigor` |
| Workers, leases, retries, shared state, queue ordering | `concurrency-deadlock-rigor` |
| Correlation, materialization, deployment tracing, query truth | `correlation-truth` |
| Eshu MCP/API calls or bounded tool contracts | `mcp-call-rigor` |
| Facts, projected truth, query shapes asserted by B-7; cassettes or B-12 snapshot | `golden-corpus-rigor` |
| Fact kinds, payload schemas, SDK contracts, registry or fixture packs | `contract-rigor` |
| Release, version, image, Helm, or GitHub Release | `release` |
| Package README, doc.go, scoped AGENTS.md | `folder-doc-keeper` |
| Telemetry contracts, coverage, dashboards, missing signals | `telemetry-coverage-discipline` |
| Generators and committed outputs | `generator-script-discipline` |
| Security-scan workflow or scanner failures | `security-scan-gates` |
| Issue/epic work explicitly requested through closure | `issue-driver` |
| Final diff, pre-push review, merge-readiness | `code-review` |
| Resolve review threads after verified fixes | `resolve-review-threads` |
| Resume, handoff, PR monitoring, liveness, worktree cleanup, rebase and re-verify | `session-lifecycle` |
| Executor self-check before a branch goes to a reviewer | `executor-preflight` |
| Write or polish a PR, issue, review reply, doc, or owner report | `publish` |

### Where the model binds

A tier is repo policy; the binding is per-harness and lives on the **role**, not
on the skill. The canonical skill body stays one byte-identical file behind
the Claude and Codex discovery links. `scripts/agent-roles.py generate` renders
the native role shims from `.agents/roles.json`, including OpenCode's permission
frontmatter. OpenCode read roles have shell execution denied, so a coordinator
supplies any command output their proof needs.
`scripts/agent-roles.py check` is part of `verify-agent-canon.sh`, so a stale
binding fails locally and in CI.

Every role can exchange task messages with its coordinator or reachable peers
when native messaging exists (separate from dispatch: leaf roles cannot spawn
agents, and peer messages never grant approval or change permissions). Claude's
read roles allow `SendMessage` (write roles inherit the tool pool); Codex
supplies messaging to spawned roles by default. Standalone `codex-exec` and
Muse's headless launcher have no in-process peer roster (`muse session-message`
requires a known target session).

Claude applies a role's frontmatter only when the named agent type is selected.
A per-invocation model overrides `model:`; agent-team teammates do not preload
`skills:`, so their task or role body must load skills explicitly. Check
`/tasks` when the resolved model matters; a resumed teammate loses project role
definitions until the folder is trusted. On an active Claude `/goal`, the
`Agent` PreToolUse hook strips unrequested model overrides from named Eshu role
calls so frontmatter selects the manifest model (leaving owner-named models and
unknown agent types untouched).

| Harness | Role artifact | Model binding | Read-only boxing |
| --- | --- | --- | --- |
| Claude Code | `.claude/agents/*.md` | `model:` and `effort:` in the role frontmatter | withheld `Edit`/`Write` tools |
| opencode | `.opencode/agent/*.md` | `models.opencode` tier → `model:` frontmatter; the `#variant` suffix carries effort | V2 `permissions:` rules deny `edit` and `shell` for every read role; every role also denies `subagent` (leaf) |
| Codex | `.codex/agents/*.toml`; `scripts/agent-roles.py codex-exec ROLE TASK` when custom-role selection is unavailable | `model` and `model_reasoning_effort` in the role file or launcher arguments | `sandbox_mode = "read-only"` in the role file; `--sandbox read-only` in the launcher |
| Muse Code | `.agents/agents/*.md`; `scripts/agent-roles.py muse-exec ROLE TASK` when a headless session is wanted | Native `subagent_spawn` applies the definition's `model:` (proven live 2026-10-18: review-eshu → `muse-spark-1.3`, arbiter-eshu → `muse-wonder-full-1.0`); workflow children take explicit per-call model/effort; `.muse/hooks/guard-spawn.sh` (PreToolUse) blocks unknown `*-eshu` roles and wrong-tier explicit overrides; `--model`/`--reasoning-effort` in the launcher | prose read-only rules in the role body; `--permission-profile :read-only` for read roles in the launcher |
| Cursor | `.cursor/agents/*.md` | `model: inherit`: the session's model (Auto when the session is on Auto). Cursor also loads the `.claude/` and `.codex/` shims and would run their pinned models; the same-named `.cursor/` shim wins, so `-deep` and arbiter roles run the session's model too | `readonly: true` for every read role (no file edits, no state-changing shell commands) |

Muse discovers project roles only under `.agents/agents/` (`name:` required).
Read-only profiles (Muse `:read-only`, OpenCode shell-denied, Cursor `readonly:
true`) may block proofs that write artifacts or mutate state; the coordinator
runs blocked proofs separately and passes outputs back. For bounded Muse phases,
the coordinator uses its native child tool or `muse-exec` directly.

Codex custom role files bind models only when the spawn tool selects the named
role (proved on Codex 0.158.0: `debug-eshu` resolved to Sol while parent ran
Luna; 0.156.1 lacked custom-role selection, and naming a task `debug_eshu_deep`
does not load `debug-eshu-deep.toml`). When custom-role selection is absent, the
coordinator runs `scripts/agent-roles.py codex-exec ROLE TASK` (a separate
headless session configured from `.agents/roles.json`; verify the resolved
model/effort in the startup banner and never report task-name dispatch as role
routing).

For trusted Eshu sessions, `.codex/config.toml` defaults coordinator and generic
child fallback to GPT-6 Luna (high); the `PreToolUse` spawn hook (proved on CLI
0.158.0; trust new/changed hooks with `/hooks`) blocks generic child requests so
named Eshu roles bind manifest tiers (Sol medium for workhorse, Sol high for
deep). Verify resolved child models and request overrides only when the owner
asks.

The reviewer uses the same skill in all five:
[`.claude/agents/review-eshu.md`](../../.claude/agents/review-eshu.md),
[`.opencode/agent/review-eshu.md`](../../.opencode/agent/review-eshu.md),
[`.cursor/agents/review-eshu.md`](../../.cursor/agents/review-eshu.md),
[`.codex/agents/review-eshu.toml`](../../.codex/agents/review-eshu.toml), and
[`.agents/agents/review-eshu.md`](../../agents/review-eshu.md) — tracked bindings running the same `code-review` skill;
Muse loads that skill through workspace discovery when the launcher passes `--trust-workspace`.

Codex discovers a role file from each config layer's `<config_folder>/agents/`
directory. The repo's own layer is the `.codex/` folder at the checkout root
(the same layer `.codex/config.toml` already uses), so a role committed there is
project-scoped and tracked.

**A directory-discovered role file must define a non-blank
`developer_instructions`.** That path parses with `role_name_hint: None`
(`codex-rs/agent-roles/src/loader.rs:303`), which sets `require_present` on the
validator (`agent_role_config.rs:67-71`, `:134-157`). A role missing the field
does not fail loudly: it is logged as a startup warning and **silently dropped**
(`loader.rs:305-308`), so its `model` never binds and the role simply is not
there. Treat a Codex role that appears to do nothing as this defect until
proven otherwise. The field is also where a Codex role's prose belongs — it is
the counterpart of the Markdown body in the Claude and opencode twins. That layer is **disabled while the checkout is
untrusted**: add the worktree path under `[projects."<path>"] trust_level =
"trusted"` in `~/.codex/config.toml`, and note that trust is keyed by absolute
path, so a second checkout of the same repo needs its own entry. A
`[profiles.<name>]` in `~/.codex/config.toml` remains the way to run a whole
Codex *session* at a chosen tier; the role file binds a spawned reviewer only
when the spawn tool offers a custom-role selector.

Codex's `read-only` preset gates internet access behind approval as well as
writes, and a reviewer needs the network for the live GitHub truth the skill
requires. A user-level `approval_policy = "never"` returns that call as a
failure rather than prompting, so the role sets `approval_policy =
"on-request"`. That does not widen the write boundary: read-only still refuses
edits, and an approval prompt for one is the signal that the reviewer is doing
something it should not.

## The handoff contract

The coordinator MUST hand every leaf a **machine-followable task spec**, not
prose. Every implementation handoff MUST include:

1. **Surface** — exact file(s) to touch, one disjoint ownership boundary.
2. **Acceptance test** — failing test or check defining "done" (the TDD seed).
3. **Gate commands** — exact commands to run and report (relevant subset of
   [The gate floor](#the-gate-floor)).
4. **Out of scope** — explicit boundaries the leaf must not cross.
5. **Ownership / parallel-work note** — active surfaces read live (`gh pr list`,
   `git worktree list`), never hard-coded issue numbers.
6. **Performance packet when applicable** — primary metric boundaries, baseline
   manifest, proven hypothesis, exactness/concurrency evidence, current total,
   target gap, candidate-stage and recoverable seconds, minimum worthwhile win,
   resource envelope, reference profile, and absolute-target applicability.
7. **Head line and inherited constraints** — branch name and
   `HEAD=<sha> BASE=<sha> RE:<request-id>` per
   [session-lifecycle](https://github.com/eshu-hq/eshu-agent-kit/blob/main/skills/eshu/session-lifecycle/SKILL.md#messages-name-their-head),
   plus active `DERIVED:` constraints from the goal TSV trail.

Every leaf handoff returns a validated [Return Packet](agent-orchestration-contracts.md#return-packet).
See [Agent Orchestration Contracts](agent-orchestration-contracts.md) for the
full Return Packet schema, [3-Attempt Plan-Escalation Cap](agent-orchestration-contracts.md#3-attempt-plan-escalation-cap),
[DAG Wave Edges](agent-orchestration-contracts.md#dag-wave-edges),
[Learned Constraints Propagation](agent-orchestration-contracts.md#learned-constraints-propagation),
and [3-Lane Reversibility Consent Mapping](agent-orchestration-contracts.md#3-lane-reversibility-consent-mapping).

## Dispatch

The coordinator delegates through the harness subagent tool or role launcher.
Leaf roles run as child sessions with subagent dispatch denied; aggregation,
wave barriers, and promotion stay with the coordinator.

Routing: bounded lookup → `scan-eshu`; implementation → `develop-eshu`;
unknown-cause failure → `debug-eshu` (then `develop-eshu` fixes); performance →
`perf-eshu` (then `develop-eshu` edits); final diff / PR readiness →
`review-eshu`; judgment-heavy cases → `-deep` variants (record any model
substitution when the mapped model is unavailable); unsettled fork, disputed
finding, waiver, or irreversible act → `arbiter-eshu`. Sequence
accuracy-before-performance, and do not delegate implementation until cheap
proof confirms the theory. Long waits, build polling, and GitHub bookkeeping
stay with the coordinator or scripts.

Organize multi-lane work as parallel [DAG Wave Edges](agent-orchestration-contracts.md#dag-wave-edges)
with disjoint file ownership per wave and a fan-in verification barrier before
downstream dispatch; enforce the [3-Attempt Plan-Escalation Cap](agent-orchestration-contracts.md#3-attempt-plan-escalation-cap)
on repeated fix rounds, inject [Learned Constraints Propagation](agent-orchestration-contracts.md#learned-constraints-propagation)
rows into downstream briefs, and apply the [3-Lane Reversibility Consent Mapping](agent-orchestration-contracts.md#3-lane-reversibility-consent-mapping)
for external mutations.

- **Commit before dispatching any subagent.** Even a read-only role can mutate
  state in error; never hand a leaf a working tree the coordinator cannot
  restore from `HEAD`.
- **Re-verify every subagent report.** A Return Packet is a claim until checked
  against the diff, source, or rerun; never relay unverified claims as settled.
- **Poll liveness at most every 60 seconds.** Judge liveness by running process,
  new commits, or active harness state — never file mtime.

## The gate floor

The floor is **strong**: the following dimensions are enforced by a blocking CI
gate on every PR, so a defect from any model is caught regardless of its
discipline.

- Go unit tests, the **race detector**, `golangci-lint` (incl. the custom
  500-line file-cap plugin), and `gofumpt` formatting (`test.yml`,
  `race-graph-writes.yml`).
- Structural drift gates: OpenAPI ↔ handler, telemetry coverage, route
  coverage, contract source-of-truth, operator dashboard, and skill roundtrip
  now run as dynamic path-filtered gates inside `static-contract-gates.yml`,
  alongside MCP schema + capability inventory (`mcp-schema-drift.yml`) and
  golden-corpus correlation edges (`golden-corpus-gate.yml`).
- Security: trivy (fs), gosec, govulncheck, nancy (`security-scan.yml`).
- Docs build `mkdocs --strict`, license headers, whitespace hygiene
  (`test.yml`).
- Frontend typecheck / lint / test / e2e-mock (`frontend.yml`, path-filtered).

CI is the mechanical backstop, not proof that an implementation is
architecturally or semantically correct. `verify-agent-hygiene.yml` now blocks
root-canon drift, AI attribution, missing shared-skill discovery links, and
OpenCode Git-policy contradictions. The mandatory independent
`code-review` remains the judgment gate for final diffs.

## Where rules live

Rules live **once**, in `AGENTS.md`.
Agent files do **not** restate the rulebook — that is the drift hazard, and it
multiplies with every new agent.

There is one deliberate exception, governed by a single rule:

> **Inline only role boundaries or actions whose ambiguity can mutate external
> state before CI runs. Everything CI enforces, let CI enforce.**

CI already hammers `rg`-not-`grep`, the 500-line cap, formatting, tests, root
canon, skill discovery, and attribution, so those need no inline repetition.
Push target/transport, worktree discipline, external writes, and
escalate-when-unclear remain worth inlining because a wrong action happens before
CI can reject it.

The same test decides what belongs in a harness hook. A hook fires on an action,
before a diff exists, which is the only way to reach a failure CI cannot see —
a skill nobody loaded, two live gates contending for one port, a session that
came back from compaction without its rules. [Agent Hooks](agent-hooks.md)
covers the files, why they are per-harness rather than symlinked, and the gate
that keeps the skill-nudge table from rotting.

## Token-budget optimization

Use focused local proof for discovery and reserve the promotion floor for a
branch that survived design review:

1. Executor completes TDD implementation and focused local proof.
2. Run preliminary full `code-review` on the final rebased diff (or follow its
   Rebase Waiver table). Fix every P0, P1, and blocking P2 until `P0=0, P1=0,
   P2-blocking=0`, with every deferred P2 tracked in a linked issue with owner
   agreement and its severity-table category quoted in the PR.
3. Capture a `ci-gates review-attest` receipt for the clean preliminary review.
4. Run `make pre-push` once when ready to push (add `make pre-pr` for risky
   change classes in `AGENTS.md`).
5. Verify the receipt against post-preflight inputs; a match replaces a second
   semantic review. Any changed base, diff, worktree, claims, packet, or verdict
   invalidates it (rebases follow `code-review`'s Rebase Waiver; tracked deferred
   P2s and cosmetic P3s do not).
6. Push the reviewed diff, open or update the PR, and let CI and external
   reviews gate merge. No edit may occur between final clean review and push.

For performance work, the diagnostic model stops after localizing the
bottleneck, proving or rejecting the theory, and writing the implementation
packet; an executor owns bounded TDD implementation; scripts or the coordinator
own builds, polling, GitHub bookkeeping, and cleanup.

## Per-harness wiring

The pattern is identical for every harness — thin config pointing at the shared
brain and the same gate floor:

- **opencode** — `.opencode/opencode.jsonc` (`AGENTS.md` loads natively;
  `.agents/skills` is an auto-discovered compatibility source) + `.opencode/agent/*.md` role/permission
  shims. Tracked shims pin only manifest tier models, not personal model choices.
- **Codex** — root + per-directory `AGENTS.md`, `.codex/skills/`,
  `.codex/agents/*.toml`, `.codex/hooks.json`.
- **Claude Code** — root + per-directory `AGENTS.md`, `.claude/skills/`,
  `.claude/agents/*.md`.
- **Muse Code** — `AGENTS.md`, project skills in `.agents/skills/`, and
  `python3 scripts/agent-roles.py muse-exec ROLE 'task'` for model and permission
  routing. `--dry-run` prints the resolved invocation without starting a model.
- **Cursor** — reads `AGENTS.md` and `.agents/skills/` natively, plus
  `.cursor/agents/*.md` role shims that inherit the session model.
- **pi / future** — same: an instructions pointer at `AGENTS.md`, a skills
  pointer at `.agents/skills/`, and reliance on the CI floor.

No harness gets a private copy of the rules. New harness = new thin pointer,
nothing more.
