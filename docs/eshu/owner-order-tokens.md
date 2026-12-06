# Owner push-order tokens

Eshu's pre-push hook (`ci-gates review-attest pre-push`) refuses an agent push
that has no review receipt. The kit's receipt-less lanes (tier S, row 4a,
one-file conflict fixes, owner push orders) stay open, but the hook passes one
only when it can prove it. Tier S and rebases are proven from git. An owner
push order cannot be: it is the owner's word. So the kit turns the word into a
one-push token written **outside the agent's tool calls**, and the hook spends
it. This page is the contract both sides follow. Eshu reads exactly this
format; do not change it on one side alone.

## Who mints, who may not

| Actor | May |
|---|---|
| `hooks/owner-order-mint.sh` (`UserPromptSubmit` on Claude and Muse; `PreInvocation` on agy; `session.hook("prompt")` on OpenCode) | Write a token from a prompt only the owner types. |
| The owner, in their own terminal | Run `ci-gates review-attest owner-order --branch <b> --note "..."`, which writes a terminal token. Eshu's command refuses an agent ancestor. |
| An agent | Nothing. It never writes, copies, edits, or removes a token, and never runs the mint hook or `review-attest owner-order`. |

The guards that enforce the last row:

- `worktree-edit-guard.sh` and `skill-nudge.sh` refuse an edit or a recognized
  Bash write whose path holds `eshu-review/owner-orders/` (any case, any
  checkout, no opt-in marker needed).
- `command-deny.sh` refuses a command that writes, moves, links, copies, removes,
  or `-o`-outputs (`curl -o`, `wget -O`, `sort -o`, `dd of=`) to a path with
  `owner-orders` as a component, or whose operand IS the `eshu-review` directory
  (`mv`, `cp`, `ln`, `rm`, `rsync`, `tar`, and the like). Paths are matched
  component by component and glob-aware (`own*`, `owner-ord?rs`, `eshu-rev*`,
  `[o]wner-orders`); a bare `*` counts beside `.git`, and any word with a
  `$(...)` or backtick that also names `.git` or a glob is refused. An interpreter
  that mentions the directory is refused. Reading and listing stay allowed, and
  so do writes to the review inputs under `eshu-review/<branch>/` (`claims.md`,
  `packet.txt`, `verdict.md`); the Go binary writes the receipt.
- `command-deny.sh` refuses `review-attest owner-order` and any run of
  `owner-order-mint.sh` or `owner-order-mint.py`.
- `command-deny.sh` refuses to type the owner's order for it: a `push it` line in
  `tmux send-keys|send|set-buffer|load-buffer|paste-buffer`, `osascript`,
  `xdotool`, `ydotool`, `cliclick`, `screen -X stuff`, or in the arguments or
  stdin of a harness binary the agent launches (`claude -p`, `codex exec`, and
  the rest). Case-insensitive, whether or not the command also pushes.
  `tmux send-keys` types its arguments with no separator, so they are joined
  (`Space` is a blank, `Enter` a newline) before the line is matched: `send-keys
  'pus' 'h it'` is refused.
- `command-deny.sh` refuses `ln`, `mv`, `cp`, `rsync`, and `tar` when a source
  operand is the git dir: `.git`, a path whose last component is `.git`, or a
  `$(git rev-parse --git-dir|--git-common-dir|--absolute-git-dir|--git-path)` or
  backtick substitution. A second path to the git dir would hide writes under
  `owner-orders` from the path checks. It applies in every repo and no prefix
  waives it.
- `scheduled-prompt-guard.sh` (PreToolUse on Claude's `ScheduleWakeup`, `CronCreate`,
  `RemoteTrigger`, desktop scheduled-task tools, and `start_session`; agy's
  `schedule` and `invoke_subagent`; OpenCode's `execute.before` on scheduling,
  `task`, and `subagent` tools) refuses a call whose input holds a line the mint
  grammar would accept: a prompt the agent schedules or starts a session with is
  text the agent wrote. A message sent to another session is not matched: it
  arrives wrapped, and the mint refuses wrapped lines.
- The mint itself mints nothing when a second harness sits above the session
  harness (`owner-order-mint: no token minted, nested harness`): an agent that
  launched a harness is not the owner.
- Tag pushes are not judged by `command-deny.sh`. In `eshu-hq/eshu`, the Go
  `ci-gates review-attest pre-push` hook checks them (an agent may push a tag
  only when the tag's commit is on `origin/main`). Other kit-pinned repos and
  `eshu-agent-kit` itself do not run that pre-push hook, so tag pushes there
  rely on the release workflow (`skills/eshu/release/SKILL.md` and Lane 3
  release authorization) alone. In all Eshu-family repos a tag push is still an
  ordinary `git push`, so a backgrounded or detached one is refused like any
  other.
- `command-deny.sh` also refuses a `git push` in the same command as an
  environment strip (`env -u <marker>`, `env -i`, `unset <marker>`, an empty
  marker assignment) or a route outside the session: `tmux new-window`,
  `send-keys`, `split-window`, `launchctl submit|load|bootstrap`, `at`, `batch`,
  `crontab`, `disown`, `screen -d`, `daemonize`, `systemd-run` anywhere in the
  command, and `nohup`, `setsid`, or a trailing `&` (also `( ... &)`) in the
  segment that holds the push. `&` binds looser than `&&`, `||`, and `|`, so a
  trailing `&` backgrounds the whole list: `git push 2>&1 | tee log &`,
  `git push | cat &`, `git push && make test &`, and `git push || true &` are
  refused, and so are `if ...; fi &`, `while|until|for ...; done &`, `{ ...; } &`,
  and `case ... esac &` around a push, and `coproc`. The flag ends at `;`, `;;`,
  a newline, or the `&` itself. To start a watcher
  after a push, put it after a `;` as a plain command: `git push origin x; nohup watcher &`. A backgrounded block after the push (`git push origin x; while ...; done &`) is refused as if it held the push; run the loop as its own command. Eshu-family repos only. The markers are `CLAUDECODE`,
  `CLAUDE_CODE_*`, `AI_AGENT`, `MUSE_SESSION_ID`, `CODEX_THREAD_ID`,
  `ANTIGRAVITY_CONVERSATION_ID`, `GEMINI_CLI`, `OPENCODE`.

What "no waiver" covers: a `CLAUDE_HOOK_ALLOW=1` prefix on the command does not
open any rule above, because an agent can type that prefix itself. The owner can
still turn `command-deny.sh` off for a whole session by setting
`CLAUDE_HOOK_ALLOW=1` or `KIT_COMMAND_DENY_OFF=1` in the harness environment;
that is the owner's switch, and the guards do not try to defend against it.

## Residual risk

These are guardrails for an honest agent on one shared account, not a sandbox.
An agent that deliberately goes around them looks the same as a human push:
deliberate indirection (a function called with `&`, `eval`, a script file, a variable that holds the path or the git dir, as in
`d=$(git rev-parse --git-dir); ln -s "$d" /tmp/g`; a copied or generated
script, `xargs`, a file list, a keystroke tool that is not on the list, text a
file already holds and a pane pastes) is not followed, and the guards cannot see
inside a program the agent writes and runs. The pre-push log records every push
with its ancestry, so such a push is visible afterwards, and CI stays the gate
nobody skips. Codex has only `skill-nudge.sh` (no `command-deny.sh` or
`worktree-edit-guard.sh`); Cursor has none of the owner-order guards. A partial install that lacks a `hooks/lib/command-deny-*.awk` file fails open: `command-deny.sh` exits 0 and, in an Eshu-family repo, prints `command-deny: lib <file> missing; hard rules off` once; the edit guards still refuse owner-orders writes (on agy, `agy_global_peer` checks `lib/` parity so a repo copy runs if the global tree is behind).

## The phrase

A prompt mints a token when a **line** of it, after leading blanks (exactly
space, tab, VT, and FF), begins with `push it` (ASCII case folding, followed by
a character outside `A-Za-z0-9_` or the end of the line) and that line holds none
of `don't`, `don’t`, `dont`, `do not`, `not yet`, `?`, or the word `wait`
(ASCII word-bounded, so `await` is not vetoed). The grammar is
ASCII only so the Go parser agrees line for line: NBSP, U+3000, U+2003, U+001C,
and U+0085 are not blanks, and `puſh it` is not `push it`. The veto scan folds
ASCII letters plus U+0130, U+017F, and U+212A to ASCII, so `push it WAİT` is
vetoed (a veto that folds more only refuses more). `hooks/tests/testdata/owner-order-grammar.tsv`
holds the case table (`line<TAB>mints yes|no`, split at the last tab); both
sides run the same rows. The whole prompt is refused when it contains `<teammate-message`,
`<cross-session-message`, `<task-notification`, or `<system-reminder` (any case):
a teammate or hook message is not an order. The first matching line is the order
and a prompt mints at most one token. "Go ahead" and "ship it" mint nothing.

On a mint the hook adds one line of context telling the agent a one-push token
exists. It never prints the token id or path.

## Token file (v1)

- Directory: `$(git rev-parse --path-format=absolute --git-common-dir)/eshu-review/owner-orders/`,
  mode 0700. It is the shared common dir, not a worktree's own git dir, so every
  worktree of the repo sees one pool.
- File: `<id>.json`, mode 0600, `<id>` is 32 lowercase hex characters (16 random
  bytes). Written to `.<id>.json.tmp` in the same directory, then linked into
  place, so a reader never sees a partial file and a mint never overwrites.
- Spent tokens move by atomic rename to `owner-orders/used/<id>.json`; the
  rename that succeeds wins.

```json
{
  "schema": "eshu.owner-order.v1",
  "id": "<32 hex>",
  "kind": "prompt",
  "order_line": "<the matched line verbatim, trailing CR/LF removed>",
  "minted_at": "2026-12-05T15:04:05Z",
  "expires_at": "2026-12-05T16:04:05Z",
  "session_id": "<harness session id or empty; evidence only>",
  "prompt_sha256": "<sha256 of the full prompt bytes>",
  "harness_pid": 12345,
  "harness_start": "Fri Dec 4 08:47:58 2026",
  "harness_comm": "claude",
  "branch": "",
  "worktree_sha256": "",
  "note": ""
}
```

`kind` is `prompt` (this hook) or `terminal` (Eshu's owner-order command). A
terminal token fills `branch`, `worktree_sha256`, and `note`, and leaves
`prompt_sha256`, `harness_pid`, `harness_start`, and `harness_comm` empty or 0.
Times are RFC3339 UTC to the second; `expires_at` is `minted_at` plus 60 minutes.
Readers reject unknown fields.

## Binding

A prompt token is bound to the **nearest harness ancestor** of the hook process.
The walk starts at the hook's parent and climbs with
`TZ=UTC LC_ALL=C ps -o ppid=,comm= -p <pid>` until pid 1. `comm` may hold spaces (macOS
prints a full path), so everything after the ppid field is the command, and its
basename matches `claude`, `codex`, `muse` (or Muse's versioned launcher binary
`muse-bin-*`), `opencode`, `gemini`, `agy`, `cursor-agent`, or Antigravity
Desktop's `language_server` (only when under `Antigravity.app` or when its
parent process is `Antigravity`). The desktop shell wrappers `Claude` and
`Antigravity` and helper processes do not match. The start time is
`TZ=UTC LC_ALL=C ps -o lstart= -p <pid>` with runs of whitespace collapsed to one space;
recording it guards against pid reuse. Any `ps` failure, or no harness in the
chain, mints nothing. The walk continues to pid 1: a second harness above the
nearest one means an agent launched it (`claude -p`, `codex exec`), and nothing is
minted.

Eshu accepts the token only from a push whose own ancestry holds a process with
that pid and start time, so an order typed to one session cannot be spent by
another. Subagents inside the ordered session's harness process share its pid and
can spend it; the order went to that session.

## Scope and opt-out

- The hook mints only in Eshu-family repos (a `.agent-kit-version` pin, the kit
  checkout, or an `eshu-hq` origin), like `command-deny.sh`, and only in a git
  repo. `KIT_OWNER_ORDER_MINT_OFF=1` in the harness environment turns it off
  (Muse clears the hook environment, so env opt-outs do not reach Muse hooks).
- It exits 0 on every path and never blocks a prompt.
- The mint is wired for Claude Code (`hooks/hooks.json`), Muse
  (`hooks/muse/hooks.json`), Antigravity (`hooks/agy/hooks.json` via
  `PreInvocation`, deduplicated per turn and across `Stop` continuations), and
  OpenCode (`plugins/opencode/eshu-bridge.js` via `session.hook("prompt")`).
  The scheduled-prompt guard is wired for Claude Code, Antigravity (`schedule`,
  `invoke_subagent`), and OpenCode (`tool.hook("execute.before")`); Muse's
  scheduling tool names are not known to the kit. Codex and Cursor have no
  prompt hook wired, so there the owner uses `review-attest owner-order` in
  their own terminal, or pushes from their own terminal.
