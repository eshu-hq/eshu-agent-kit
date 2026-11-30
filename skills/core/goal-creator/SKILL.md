---
name: goal-creator
tier: core
description: "Draft a ready-to-paste /goal prompt from your recommendations, issues, or task. Use whenever the user asks to create a goal prompt, turn recommendations into a /goal, or write a /goal for issues or an epic."
---

# Goal Creator

Draft a ready-to-paste `/goal` prompt that is collision-safe, verified against current `origin/main`, scoped to real work, and built so the session's Stop hook never loops on already-delivered items.

Scope: portable `core` layer across all harnesses and open-source repositories. Keep this turn strictly read-only: gather live repository state and emit one copy-pasteable `/goal` block without editing code, opening PRs, or changing remote state.

## Workflow

1. **Pin scope against fresh `origin/main` and detect active collisions.** Collect the target items from the user's request, earlier conversation recommendations, or named issues/epics. Check current branch/trunk state, active worktrees, and open PRs so the new goal never duplicates already-merged work or collides with parallel sessions. Done when every target item is verified open and all active sibling worktrees or PRs are recorded.

```bash
git fetch origin main --quiet 2>/dev/null || true
git worktree list
gh pr list --state open --limit 30 --json number,title,headRefName 2>/dev/null || true
```

2. **Choose the minimal consent tier and optional modules.** Match the `CONSENT:` line strictly to what the user asked for — never silently widen authorization or include deployment instructions on a code-only goal.
   - **Default (most goals):** code, tests, review, and PR/merge or issue triage only. Omit all live-environment and deployment sections.
   - **Opt-in live diagnostics or deployment (only when the goal explicitly asks for them):** check whether an untracked machine-local profile exists at `~/.config/agent-kit/goal-profile.yaml` (never commit personal usernames, local paths, or cluster names to any git repository; see [goal-profile.example.yaml](references/goal-profile.example.yaml)). When absent, fall back to `gh auth status` and explicit `<placeholder>` markers. Done when the consent tier and optional modules match the user's request with zero leaked private identifiers.

```bash
test -f "${HOME}/.config/agent-kit/goal-profile.yaml" && echo "local profile found" || echo "no local profile (use defaults)"
gh auth status 2>/dev/null || true
```

3. **Assemble the `/goal` prompt in one fenced `text` block.** Emit a single copy-pasteable prompt opening with `/goal <clear objective>` and containing these sections in order:
   - **Orchestration & workflow:** delegate scoped work to subagents, escalate unresolved design decisions or disputed findings to an arbiter role, run independent items in parallel with one git worktree and workflow per leaf, and follow the consuming repository's `AGENTS.md` for local verification (only the coordinator runs the repository's heavy pre-push floor on opening pushes — never subagents or worker loops).
   - **Bounded follow-up policy:** fix newly discovered goal blockers in parallel inside the same goal; route non-blocking follow-ups or speculative nits to an explicit arbiter `DEFER:` ruling so issue-capture hooks never turn the goal into an infinite snowball.
   - **Verified scope & workstreams:** list exact issue numbers, PRs, or concrete deliverables grouped into parallel lanes, dropping any item already resolved on `origin/main`.
   - **Collision guard (omit when none):** name active sibling worktrees, open PRs, or frozen issues owned by parallel sessions so this goal does not touch them.
   - **Optional live-environment / deploy block (omit unless requested):** read-only database inspection rules, target deploy repo/context from the local profile or placeholders, and post-deploy verification checks.
   - **Explicit `CONSENT:` line:** list only the authorized acts (for example `pr-create`, `pr-merge`, `issue-close`, `issue-edit`, or `deploy-staging`) and the repository's review/CI merge bar (green CI, clean review, zero unresolved review threads, zero merge conflicts).
   - **Outcome-based Stop condition:** name verifiable end states, not just actions, and always include the *"or verified already fixed/merged on `origin/main` with evidence"* branch so the Stop judge can accept honest completion without looping. Done when the fenced block stands on its own with zero unexplained session shorthand.

4. **Review the draft before replying.** Verify that no credentials, secrets, invented issue numbers, or unrequested deploy/mutation grants appear in the prompt. If anything in the user's request is ambiguous (such as merge vs open-PR-only consent), state your chosen default in one line above the fenced block so the user can adjust it in seconds. Done when the prompt is ready to paste directly into a fresh session.

## Error recovery

- **Fallback when `gh` is unavailable or unauthenticated:** inspect local `git worktree list` and `git log origin/main`, mark remote PR/issue verification as `unverified (gh unavailable)` in a short note above the prompt, and keep explicit issue-state verification as step 1 inside the generated `/goal`.
- **Recovery when `~/.config/agent-kit/goal-profile.yaml` is missing or malformed:** do not fail or guess personal cluster names or usernames; warn the user in one line and emit clean `<placeholder>` markers for any requested environment or deploy fields.
- **Fallback when the user points at a large epic with stale children:** do not blindly dump the whole epic into the `/goal` scope; sweep open children against `origin/main` first (or flag a fast triage step as Workstream 1) so the new session does not burn turns on already-fixed or mis-parented issues.
