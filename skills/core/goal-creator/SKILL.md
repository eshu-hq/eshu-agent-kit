---
name: goal-creator
tier: core
description: "Draft a ready-to-paste /goal prompt with explicit parallel DAG waves, 3-lane reversibility CONSENT, and machine-checkable TARGETS headers."
---

# Goal Creator

Draft a ready-to-paste `/goal` prompt that is collision-safe, verified against current `origin/main`, partitioned into parallel DAG waves, and built so the session's Stop hook never loops on already-delivered items.

Scope: portable `core` layer across all harnesses and open-source repositories. Keep this turn strictly read-only: gather live repository state and emit one copy-pasteable `/goal` block without editing code, opening PRs, or changing remote state.

## Workflow

1. **Pin scope against fresh `origin/main` and detect active collisions.** Collect the target items from the user's request, earlier conversation recommendations, or named issues/epics. Check current branch/trunk state, active worktrees, and open PRs so the new goal never duplicates already-merged work or collides with parallel sessions. Done when every target item is verified open and all active sibling worktrees or PRs are recorded.

```bash
git fetch origin main --quiet 2>/dev/null || true
git worktree list
gh pr list --state open --limit 30 --json number,title,headRefName 2>/dev/null || true
```

2. **Partition work into explicit parallel DAG waves.** Replace flat step lists with explicit parallel waves (`Wave 0`, `Wave 1`, ...). Every workstream inside the same wave MUST own disjoint files and surfaces. Put shared contracts, schemas, or registry changes in an earlier wave (`Wave 0`) when downstream lanes depend on them; skip `Wave 0` when lanes have no shared contract. Every sequential edge (`Wave N -> Wave N+1` or `Unit X -> Unit Y`) MUST name either a **data/contract dependency** or a **shared-surface collision** — never serialize independent lanes out of habit. Done when every deliverable sits in a wave with an explicit file/surface boundary and every sequential edge states its dependency or collision reason.

3. **Classify reversibility lanes and opt-in modules.** Map every planned workstream act to Lane 1, Lane 2, or Lane 3 in the Reversibility & Consent taxonomy below. Match the `CONSENT:` header strictly to what the user asked for — never widen authorization silently or include deployment instructions on a code-only goal.
   - **Default (most goals):** code, tests, review, and requested PR or issue acts only. Omit all live-environment and deployment sections.
   - **Opt-in live diagnostics or deployment (only when the goal explicitly asks for them):** check whether an untracked machine-local profile exists at `~/.config/agent-kit/goal-profile.yaml` (never commit personal usernames, local paths, or cluster names to any git repository; see [goal-profile.example.yaml](references/goal-profile.example.yaml)). When absent, fall back to `gh auth status` and explicit `<placeholder>` markers. Done when every workstream act is mapped to a reversibility lane, `CONSENT:` contains only user-authorized Lane 2/3 acts, and zero private identifiers appear.

```bash
test -f "${HOME}/.config/agent-kit/goal-profile.yaml" && echo "local profile found" || echo "no local profile (use defaults)"
gh auth status 2>/dev/null || true
```

4. **Assemble the `/goal` prompt in one fenced `text` block.** Emit a single copy-pasteable prompt with these sections in order. Distinguish chat-turn prompts from goal files: chat-turn `/goal <clear objective>` prompts flatten newlines, while goal-file parsers stop scanning leading metadata at the first ordinary line — so in a goal file `CONSENT:` and `TARGETS:` MUST sit strictly above the first objective line, and in a chat-turn `/goal` prompt instruct the session to seed them into that leading block (never bury either header in trailing body prose):
   - **Leading `CONSENT:` header:** tie directly to each workstream's reversibility lane. Omit Lane 1 acts, include only requested Lane 2 tokens, and include Lane 3 acts only when the user explicitly authorized them alongside their required verification bar.
   - **Leading `TARGETS:` header (omit only when no deterministic end state exists):** list machine-checkable end states using the `TARGETS:` grammar below.
   - **Orchestration & workflow:** delegate scoped work to subagents, escalate unresolved design decisions or disputed findings to an arbiter role, execute each wave's independent lanes in parallel with one isolated git worktree per leaf, pass session-learned `DERIVED:` constraints forward across waves, and follow the consuming repository's `AGENTS.md` for local verification (only the coordinator runs the repository's heavy pre-push floor on opening pushes — never subagents or worker loops).
   - **Bounded follow-up policy:** fix newly discovered goal blockers in parallel inside the same goal; route non-blocking follow-ups or speculative nits to an explicit arbiter `DEFER:` ruling so issue-capture hooks never turn the goal into an infinite snowball.
   - **DAG wave plan & ownership:** list `Wave 0`, `Wave 1`, ... with exact issue numbers, PRs, deliverables, disjoint file/surface ownership per lane, reversibility lane per workstream, and the named data/contract dependency or shared-surface collision for every sequential edge. Drop any item already resolved on `origin/main`.
   - **Collision guard (omit when none):** name active sibling worktrees, open PRs, or frozen issues owned by parallel sessions so this goal does not touch them.
   - **Optional live-environment / deploy block (omit unless requested):** read-only database inspection rules, target deploy repo/context from the local profile or `<placeholder>` markers, and post-deploy verification checks.
   - **Outcome-based Stop condition:** name verifiable end states matching `TARGETS:` and the repository's review/CI merge bar, and always include the *"or verified already fixed/merged on `origin/main` with evidence"* branch so the Stop judge can accept honest completion without looping. Done when the fenced block stands on its own with leading metadata headers, a valid DAG wave plan, and zero unexplained session shorthand.

5. **Review the draft before replying.** Verify that no credentials, secrets, invented issue numbers, arbitrary shell commands in `TARGETS:`, or unrequested Lane 2/3 mutation grants appear in the prompt. If anything in the user's request is ambiguous (such as Lane 2 `pr-create` vs Lane 3 `pr-merge`), state your chosen default in one line above the fenced block so the user can adjust it before pasting. Done when the prompt is ready to paste directly into a fresh session.

## Reference

### Reversibility & Consent taxonomy

Single portable definition of the three reversibility lanes; tie each workstream's planned acts directly to the leading `CONSENT:` header:

| Lane | Reversibility | `CONSENT:` rule | Examples |
| --- | --- | --- | --- |
| **Lane 1** | Reversible & Contained | Auto-authorized by default; omit from `CONSENT:` | Edits inside an isolated worktree, local tests/linters/builds, read-only queries, local commits on a feature branch |
| **Lane 2** | Reversible & Wide | Requires explicit `CONSENT:` token | `push`, `pr-create`, `issue-edit`, `issue-close`, `force-push-feature`, `deploy-staging` |
| **Lane 3** | Hard-to-Reverse / Closed Lane | Never default; requires explicit per-act user authorization in `CONSENT:` plus an explicit verification bar | `pr-merge`/`merge`, `deploy-prod`, `delete`, `release`, security/permission/branch-protection changes |

Every Lane 3 authorization MUST state its verification bar inline (for example: green CI, clean independent review, zero unresolved review threads, zero merge conflicts, or passing post-deploy smoke checks).

### Machine-checkable `TARGETS:` header grammar

Place `TARGETS:` in the goal file's leading metadata block alongside `CONSENT:`, strictly above the first ordinary objective line (never buried in trailing body prose; Stop hooks stop scanning leading metadata at the first non-header line, and chat-turn `/goal` prompts flatten newlines, so seed these lines at the top of the goal file). Items are comma-separated, repeatable `TARGETS:` lines union in order, and harnesses whose Stop hooks support `TARGETS:` evaluate every target fail-closed before accepting `DONE` (malformed syntax or an unmet target blocks completion):

- `pr:<num>=open|merged|closed` (or `pr:<owner>/<repo>#<num>=<state>`)
- `issue:<num>=open|closed` (or `issue:<owner>/<repo>#<num>=<state>`)
- `file:<relpath>` — existing non-empty relative path inside the repository
- `branch:<name>` — currently checked-out branch (`HEAD`) matches `<name>`
- `git:clean` or `git:pushed` — working tree clean or current branch pushed
- `check:<name>` — optional owner-allowlisted check configured outside the repository; NEVER embed arbitrary shell commands in goal files

Example goal-file leading block with a Lane 2 default (add Lane 3 acts such as `pr-merge` only with explicit user opt-in and an inline verification bar):

```text
CONSENT: push, pr-create
TARGETS: pr:142=open, file:docs/parser.md, branch:feat/parser-fix, git:pushed

Ship parser fix and docs update.
```

## Error recovery

- **Fallback when `gh` is unavailable or unauthenticated:** inspect local `git worktree list` and `git log origin/main`, mark remote PR/issue verification as `unverified (gh unavailable)` in a short note above the prompt, and keep explicit issue-state verification as `Wave 0` inside the generated `/goal`.
- **Recovery when `~/.config/agent-kit/goal-profile.yaml` is missing or malformed:** do not fail or guess personal cluster names or usernames; warn the user in one line and emit clean `<placeholder>` markers for any requested environment or deploy fields.
- **Fallback when the user points at a large epic with stale children:** do not dump the whole epic into the `/goal` scope; sweep open children against `origin/main` first (or make fast triage `Wave 0`) so the new session does not burn turns on already-fixed or mis-parented issues.
- **Gotcha when two lanes accidentally touch the same file (such as a test runner or registry):** either extract the shared contract into `Wave 0` or add an explicit sequential edge naming the shared-surface collision; never place overlapping file edits in the same parallel wave.
