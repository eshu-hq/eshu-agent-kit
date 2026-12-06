# Sustained Drives And Waiters

## The goal contract

A `/goal` prompt for a long drive is five slots, nothing else:

- **endpoint** — the issue plus "closed per issue-driver Completion Evidence".
- **lane** — what this drive owns, or "per the claim comments on #N".
- **decision pointers** — comment ids or a design doc.
- **machine constraints** — host/checkout facts the agent cannot discover on its own (pinned worktree, bound port, live gate held by another session).
- **consent** — up-front grants mapped to the three reversibility lanes in [goal-creator](../../../core/goal-creator/SKILL.md) (see `[fill-in: orchestration model — this repo's agent orchestration doc]` for Eshu's mapping: local worktree/checks = Lane 1 open; `push`, `pr-create`/`pr-open`, `issue-edit`, `issue-close` = Lane 2 requiring explicit grant; `pr-merge`/`merge`, `release`, live deploys = Lane 3 closed by default).

Add an optional leading `TARGETS:` header beside `SESSION:` and `CONSENT:` in the leading metadata block (never after the objective body — hooks stop parsing metadata at the first ordinary line) so Stop verification checks exact issue/PR targets. Do not restate proof lists, gate names, tool names, model names, polling cadences, or restack lore inside a goal prompt.

## Per-harness rendering

**Claude Code** — grant consent atomically in one turn (`goal-refresh.sh` splits on the first ` -- ` only):

```text
/goal consent push, pr-create -- endpoint: issues <list> closed per issue-driver Completion Evidence.
lane: <what this drive owns, or "per the claim comments on #N">.
decision pointers: <comment ids or a design doc>.
machine constraints: <e.g. worktree X only, checked before verify-golden-corpus-gate>.
```

For scripted launchers where the first prompt is fixed, pass `CLAUDE_GOAL_CONSENT="push, pr-create"` in the environment before launching `/goal <five-slot text>`. Use bare `/goal consent <acts>` (without ` -- <text>`) to extend consent mid-drive.

**Codex / Muse** — use the same five-slot text (Muse prefixes `"Goal set — "`) plus an inline stop and consent line:

```text
endpoint: issues <list> closed per issue-driver Completion Evidence.
lane: <what this drive owns, or "per the claim comments on #N">.
decision pointers: <comment ids or a design doc>.
machine constraints: <...>.
Stop only when Completion Evidence is met or you are waiting on outside work
behind a live watcher. Escalate an open decision or blocker to an arbiter
model, act on its verdict, and post it on the issue. Consent: push, pr-create.
```

Never write a consent grant on the owner's behalf; an ungranted act escalates to an arbiter or stops for owner authorization. Never put Lane 3 `pr-merge`/`merge` in a copy-pasted template.

## Polling and liveness

Use `/goal` only when requested; invoking this skill alone does not create one. While a PR is open, poll conflicts, CI, and reviews roughly every 60 seconds with a **bounded background waiter** (`until <check>; do sleep 40; done`, with an iteration cap) rather than burning a turn per poll or using foreground sleep. Run one waiter per condition and stop superseded waiters when the target changes.

Confirm a detached launch by its process, not the shell exit status: **`setsid` does not exist on macOS**, so `setsid nohup … &` backgrounds an immediate failure and returns 0, leaving you reading a stale log from an earlier run. Check the live PID and log **size delta** (not mtime alone, which still advances on stuck retries) before trusting tail output.

## Decision trail for long drives

Maintain an append-only TSV trail via [show-me-your-work](../../../core/show-me-your-work/SKILL.md) (one row per phase/decision with evidence and result, audited against the transcript before final handoff). Record newly discovered intra-goal traps as `DERIVED:` rows and pass `bash "$LOG_SH" --constraints <logfile>` into downstream wave handoffs instead of editing permanent repo docs mid-goal. Report state changes in plain-chat [ketchup](../../../core/ketchup/SKILL.md) style.
