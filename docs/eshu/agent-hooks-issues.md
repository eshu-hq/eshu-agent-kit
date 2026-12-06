# Goal Issue Ledger

Companion to [hooks/README.md](../../hooks/README.md). Three hooks prevent issues filed
during a goal from being forgotten: `issue-capture.sh` (PostToolUse/Bash)
appends created issues, `goal-continue.sh` (Stop) refuses `DONE` while any
ledger issue is open, and `goal-refresh.sh` (UserPromptSubmit) restates open
issues each turn without network calls. All three share
`hooks/lib/goal-issues.sh`. Tests run via `bash scripts/run-tests.sh`
(`hooks/tests/`).

## Format and capture

Sidecar `<goal file>.issues` (with sibling `<ledger>.lock` for concurrent
writers), kept outside the goal file's leading-block parser:

```text
owner/repo#N <created-iso> <open|closed|deferred> [<ruling url or path>]
DEFER: [owner/repo]#N <ruling url or path>
```

Capture fires in Eshu checkouts on a bare `https://github.com/<o>/<r>/issues/<N>`
output line (`gh issue create`) or a `gh api` POST to `repos/<o>/<r>/issues`,
ignoring read verbs and comment URLs. Candidates older than 15 minutes are
dropped when `gh` answers; if `gh` fails or times out, capture keeps them.

## Resolution and orphans

- Session holds a goal -> its sidecar (Claude subagents share the lead's
  `session_id`).
- No session goal, one live goal in the checkout -> that goal's sidecar (Muse
  observers / sibling sessions).
- Two or more live goals -> `.claude/active-goal.orphan.issues`, merged into the
  first active lead that prompts next; move misattributed lines manually to the
  owning sidecar and note it.
- No live goal -> nothing written; prints `not ledgered` on stderr.

## `DONE` gate and `DEFER` escape

On any `DONE` transition (including `/goal done` and unheaded worktree `DONE`;
unheaded `~/.claude/active-goal` is exempt), `goal-continue.sh` applies `DEFER:`
lines and checks open entries via `gh` (caps: 5 s/call, 30 s total, 10 s
capture; `CLAUDE_GOAL_ISSUE_{CALL,TOTAL}_TIMEOUT` overrides on Claude only).

- **Closed** -> rewrites `closed`. **Open** -> refuses stop unconditionally
  (separate from the no-progress budget; echoes consecutive count on stderr and
  prompts `arbiter-eshu` escalation from the 3rd no-progress refusal).
- **`gh` unreachable / over cap** -> fails open with `NOT_CHECKED` on stderr.
- **`DEFER:`** requires a verified GitHub issue-comment URL on the same repo and
  issue (`#issuecomment-<id>`, preferred) or an untracked non-empty local file
  mentioning `#N` that is not a goal/ledger/lock file (checked by device+inode).
  Honoured deferrals echo on stderr. Owner exits: `CLAUDE_GOAL_OFF=1` (Claude)
  or editing the sidecar (Claude/Muse).

## Known edges

- A session ledger outlives `/goal <new text>` in the same session; earlier open
  issues remain owed until closed or deferred.
- Owner `/goal done` and unheaded worktree `DONE` are gated identically.
- `gh api graphql` (`createIssue`) is not captured; capture is wired for Claude
  and Muse only (not Codex or Cursor).
