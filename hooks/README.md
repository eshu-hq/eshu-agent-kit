# Hooks

Executable enforcement for the skill system. Plain bash + python3 scripts; wiring is per harness.

Install them two ways. The marketplace plugin registers everything below automatically through `hooks/hooks.json`. Everywhere else, `install.sh` symlinks the scripts and you wire them explicitly — Muse and Antigravity (`agy`) excepted, which get their registration written (see Muse Code and Antigravity below):

```sh
./install.sh --hooks --repo /path/to/repo
```

## What fires when

| Hook | Event | Matcher | What it does |
|---|---|---|---|
| `skill-nudge.sh` | PreToolUse | `Edit\|MultiEdit\|Write` and `Bash` | Refuses edits to a governed surface until the governing skill loads, including files a Bash command writes (see [Bash writes](#bash-writes-and-the-claude-code-repo-install-gap)). Table overridable per repo via `.agents/nudge-table.sh`. |
| `guard-live-gate.sh` | PreToolUse | `Bash` | Refuses a second live gate while Eshu ports are bound. Silent outside Eshu checkouts. |
| `pr-watch-guard.sh` | PreToolUse | `Bash` / Muse `monitor`, `report_progress` | Marks session PRs watched when `watch-pr.sh`/`pr-watch` starts; blocks `git push` when unpushed commits carry placeholder/invalid git identities (`KIT_GIT_AUTHOR_GUARD_OFF=1`) or when an open PR has unanswered P0/P1 threads on untouched files (`KIT_PR_THREADS_GUARD_OFF=1`); on Muse, blocks one-shot `gh pr view` inside `monitor` and blocks `report_progress(snooze_minutes>0)` while an opened PR is unwatched. |
| `issue-shape-guard.sh` | PreToolUse | `Bash` / `run_command` | Blocks `gh issue create` and body/title-editing `gh issue edit` (including `sh -c`/`bash -lc`/`sudo` wrappers, heredocs, and `< file` stdin redirects; fails open on piped stdin or dynamic paths) in Eshu-family repos when the draft fails `check-shape.sh --issue` (shape, private identifiers, unexplained session shorthand outside `<details>`) or when the title carries a private identifier (`KIT_ISSUE_SHAPE_MODE=checklist` for checklists; `KIT_ISSUE_SHAPE_GUARD_OFF=1` or `CLAUDE_HOOK_ALLOW=1` to override). |
| `command-deny.sh` | PreToolUse | `Bash` / Muse `bash` / agy `run_command` / OpenCode `shell\|bash` | Exit 2 with a one-line hint for `grep` (use `rg`), `find` (use `rg --files`), `sleep >=60s` (use reactive wakeup/schedule), `git stash`, and `--no-verify` on git; for Copilot review requests (`gh pr edit --add-reviewer`, `gh pr create --reviewer`, `gh api` writes to a `repos/<o>/<r>/pulls/<n>/requested_reviewers` endpoint whose `reviewers[]` or `team_reviewers[]` value names copilot); and for `make pre-push`/`pre-pr`/`pre-pr-full` when the call carries `agent_id` (a subagent or in-process teammate). Matches only the command word, so `rg find`, `git grep`, quoted text, and filenames pass. Those soft rules apply to Eshu-family repos only (`.agent-kit-version` pin, kit checkout, or `eshu-hq` origin); `KIT_COMMAND_DENY_OFF=1` or `CLAUDE_HOOK_ALLOW=1` overrides, and as a command prefix `CLAUDE_HOOK_ALLOW=1` waives only that command. Pattern lists of a `case` are not commands; arm bodies still are. Also refuses, with no `CLAUDE_HOOK_ALLOW=1` waiver (a prefix an agent could type itself; the owner's harness-level `CLAUDE_HOOK_ALLOW=1` or `KIT_COMMAND_DENY_OFF=1` still turns the whole hook off), in all repos: a write, move, link, copy, removal, or `-o` output to a path with `owner-orders` as a component or that is the `eshu-review` directory itself, matched component by component and glob-aware (`own*`, `eshu-rev*`; reading, listing, and `eshu-review/<branch>/` inputs stay allowed), `review-attest owner-order`, any run of `owner-order-mint.sh`/`.py`, and typing the owner's order for it (a `push it` line in `tmux send-keys`/buffers, `osascript`, `xdotool`, `screen -X stuff`, or a harness binary the agent launches); and, in Eshu-family repos, a `git push` combined with `env -u <marker>`, `env -i`, `unset <marker>`, or detached from the session: `tmux new-window|send-keys|split-window`, `launchctl submit|load|bootstrap`, `at`, `batch`, `crontab`, `disown`, `screen -d`, `daemonize`, `systemd-run` anywhere in the command, and `nohup`, `setsid`, or a trailing `&` that backgrounds a list or a block holding the push (`git push | tee log &`, `git push && make test &`, `if ...; fi &`, `while ...; done &`, `{ ...; } &`, `case ... esac &`; start a watcher after `;` as a plain command, `git push origin x; nohup bash watch.sh &`), or `coproc`. In all repos it also refuses `ln`, `mv`, `cp`, `rsync`, and `tar` with the git dir (`.git`, `…/.git`, or a `$(git rev-parse --git-dir)`-style substitution) as a source, joins `tmux send-keys` arguments before matching a `push it` line. Tag pushes are not judged here: in `eshu-hq/eshu`, `ci-gates review-attest pre-push` allows an agent tag push only when the tag's commit is on `origin/main`; other kit-pinned repos and this kit do not run that pre-push hook and rely on `skills/eshu/release/SKILL.md` and Lane 3 authorization alone. The cheap prefilter reads only the command string, never `cwd`, so a checkout path that holds `eshu` costs nothing extra. If a `lib/command-deny-*.awk` file is missing (a partial install) the hook fails open and, in an Eshu-family repo, prints `command-deny: lib <file> missing; hard rules off` once on stderr; `worktree-edit-guard.sh` and `skill-nudge.sh` still refuse owner-orders writes on their own. These are guardrails on one shared account, not a sandbox: a variable, a copied script, `xargs`, `eval`, or a function called with `&` (`f() { git push ...; }; f &`) that hides the push or the path is not followed, and the pre-push log shows what got through. Scanner: `lib/command-deny.awk`, the git/gh rules in `lib/command-deny-rules.awk`, the owner-order and push-evasion rules in `lib/command-deny-guards.awk` (heredoc and arithmetic helpers: `lib/command-deny-lex.awk`). |
| `proof-gate.sh` | PreToolUse | `Bash` / Muse `bash` / agy `run_command` | Sub-second (`<1s`) static proof gate across all `eshu-hq/*` repos on `git push` (excluding `--dry-run`/`--delete`/`:branch`), `gh pr create`, and body-editing `gh pr edit`. Zero test execution: delegates live-enrollment, removed SQL CTE, and focused-test checks by extracting regular non-symlink `scripts/dev/prepush-proof-gate.py` and `scripts/lib/prepush_proof_gate*.{py,mjs}` blobs from the trusted remote default branch (`refs/remotes/origin/HEAD` -> `origin/main` or `origin/master`, never `--base <parent>` and never the working tree) into an isolated temp directory and running `python3 -I -B` — only when `KIT_GLOBAL_HOOK` is unset/empty, the target matches the trusted session root (`CLAUDE_PROJECT_DIR` or payload `cwd`, or a verified linked worktree of it) with a `github.com/eshu-hq/*` origin, no `node_modules/` path is tracked in `HEAD` or the index, and the gate emits a non-`SKIP` result (15s timeout; fail-closed on timeout, exec error, non-1 exit, or any unrecognized stdout/stderr outside clean check blocks as non-waivable `repo-prepush-proof-gate`). Otherwise runs matching built-in fallback (readiness-runner YAML, `reducer_contention_inventory.json`, grandfathered pre-existing live tests absent from all registries at `merge_base`, generated-lib exclusion, `A/M/R/C` untested-source check excluding deleted production files to match `prepush-proof-gate.py`, fail-closed Go/Python comment-only filter only — JS/TS comment filtering requires delegation; Go cgo `"C"`, `//lint:ignore`, `//gosec:disable`, `#nosec`, and Python `#!`/`coding:`/`# type:` stay behavioral — and `origin/<base>` preference for plain branch names only), plus added Go escape hatches (`t.Skip(` excluding `ESHU_*_DSN` skips inside a real comment/raw-string-stripped enclosing `if` guard that positively checks that same DSN var for emptiness with no `!= ""` inversion or unconditional `||` branch, `//nolint`, `#nosec`, `time.Sleep(`), PR body shape (`check-shape.sh --pr`), hot-path performance/observability PR-body markers (`pr-performance-evidence`, mirroring `scripts/verify-performance-evidence.sh` when present at `HEAD`), cited SHAs, and `reviewd` `proofreq` rows in `## Proof`. Also exposed for `pre-commit` (`pre-push` stage) via root `.pre-commit-hooks.yaml` (`id: proof-gate`); consumers must run `pre-commit install --hook-type pre-push` (or set `default_install_hook_types`). Per-check waiver: `KIT_PROOF_GATE_SKIP=<check>[,...]` (valid: `pr-live-enrollment`, `removed-sql-refs`, `untested-source-diff`/`focused-tests`, `added-escape-hatches`, `cited-shas`, `proof-rows`, `pr-shape`, `pr-performance-evidence`; unknown names warn on stderr and `repo-prepush-proof-gate` cannot be waived) or `ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1`; full override: `KIT_PROOF_GATE_OFF=1` or `CLAUDE_HOOK_ALLOW=1`. |
| `worktree-edit-guard.sh` | PreToolUse | `Edit\|MultiEdit\|Write` / Muse `edit_file`, `write_file` / agy `edit_file\|write_file` | Refuses an edit in the main checkout of a repo that opted in to worktree-only work (committed marker `.agents/require-worktree`, or `KIT_REQUIRE_WORKTREE=1` in the session environment). Linked worktrees, gitignored paths, `.git/`, and path prefixes listed in the marker (one per line, `#` comments; whole path components) pass. The target is judged after `.`, `..`, and doubled slashes are collapsed; a `..` that follows a symlink is resolved both ways, as the kernel would (follow the link, then step up) and as a lexically normalizing editor would (collapse `..` over the whole written path first), and the edit is refused if either lands on a protected main-checkout path. A symlink as the final component is followed to the file a write would reach, and that file is judged too. In an opted-in main checkout, a path or cwd that contains a control character (newline, tab) is refused rather than guessed at; elsewhere it passes like any other edit. Repos with no marker are untouched, except that a path under `eshu-review/owner-orders/` is always refused (no opt-in, any checkout, any case). The marker counts only at the top of the repo that owns the file, so a repo nested under an opted-in checkout is untouched, and a submodule inside a linked worktree passes. Edit/Write carry no command text, so on Claude Code the override is environment only: `KIT_WORKTREE_GUARD_OFF=1` or `CLAUDE_HOOK_ALLOW=1` when the session starts. Muse clears the hook environment, so there the marker's exempt prefixes are the only override and `KIT_REQUIRE_WORKTREE` has no effect. Codex has no adapter for it. On Muse, a payload whose `path` and `file_path` name different files is refused. Git calls inside the guard run with `core.fsmonitor` and `core.hooksPath` disabled, so a repo cannot run code through its own config. |
| `skill-loaded.sh` | PostToolUse | `Skill` | Records loaded skills as `/tmp` markers the nudge checks. |
| `issue-capture.sh` | PostToolUse | `Bash` | Ledgers issues filed during a goal so the Stop gate can enforce them. |
| `pr-watch-nudge.sh` | PostToolUse | `Bash` / `run_command` / `afterShellExecution` | Fires on `gh pr create`, records the opened PR as unwatched, logs `pr-opened`, and injects the exact `scripts/watch-pr.sh` command for the active harness. |
| `eshu-doc-staleness.sh` | PostToolUse | `Edit\|MultiEdit\|Write` | Rebuilds the doc-drift snapshot via `<repo>/scripts/check-docs-stale.sh`. No-op when the checker is absent. |
| `goal-refresh.sh` | UserPromptSubmit | — | Restates the active goal every turn; writes the goal file `/goal` commands create. |
| `owner-order-mint.sh` | UserPromptSubmit (Claude, Muse) / PreInvocation (agy) / `prompt` (OpenCode) | — | When a line of the owner's prompt begins `push it` (no `don't`/word `wait`/`?`, no harness wrapper), writes a one-push, 60-minute token under `<git-common-dir>/eshu-review/owner-orders/`, bound to the nearest harness ancestor (nothing is minted when a second harness sits above it: an agent launched that one), and says so in `additionalContext`. Eshu's pre-push hook spends it. Exits 0 always; Eshu-family repos only; `KIT_OWNER_ORDER_MINT_OFF=1` disables. Format and guards: [owner-order-tokens](../docs/eshu/owner-order-tokens.md). |
| `scheduled-prompt-guard.sh` | PreToolUse | Claude `ScheduleWakeup\|CronCreate\|RemoteTrigger\|mcp__scheduled-tasks__.*\|mcp__ccd_session__start_session`; agy `schedule\|invoke_subagent`; OpenCode `schedule\|cron\|subagent\|task\|start_session` | Exit 2 when any string in the tool input holds a line the mint grammar accepts (`push it`): a prompt the agent schedules or starts a session with is text the agent wrote, not the owner's. Eshu-family repos only; `KIT_OWNER_ORDER_MINT_OFF=1` disables; `CLAUDE_HOOK_ALLOW=1` does not waive it. Logic: `lib/owner-order-mint.py --scheduled-guard`. |
| `on-compact.sh` | SessionStart | `compact\|resume` | Clears stale markers, re-points at `session-lifecycle`. Kit-pinned checkouts only. |
| `goal-continue.sh` | Stop | — | Refuses to end the session while a declared goal is unfinished. Fail-open with no goal file. Nothing bounds a session that keeps calling tools; that is deliberate. |
| `stop-failure.sh` | StopFailure (Muse only) | — | Writes an at-most-once resume note when a turn dies in a model failure; the next prompt surfaces it and deletes it. Cannot re-drive the turn. |

Shared code lives in `lib/` (skill-nudge gate, goal machinery, the `command-deny.awk` scanner and its `command-deny-rules.awk` git/gh rules). `tests/` mirrors the blocking hooks — run the suite after any edit. `codex/` holds the Codex adapters (`goal-continue.sh` on `stop`, `eshu-doc-staleness.sh` on `apply_patch`, `skill-loaded.sh` on `PostToolUse`, `skill-nudge.sh` on `PreToolUse`). `agy/` holds the Antigravity adapters (below).

## Contract

Every hook fails open outside its scope: missing interpreter, missing checker, non-Eshu checkout, no goal file — all allow. A hook that cannot read its input has no basis to refuse anything. One-off override for the guard: prefix the command with `CLAUDE_HOOK_ALLOW=1`.

**Subagent detection (`command-deny.sh`).** Claude Code documents that a PreToolUse call made inside a subagent or in-process teammate carries `agent_id` and `agent_type` in its stdin JSON ([hooks reference](https://code.claude.com/docs/en/hooks)). `agent_type` also appears when the main session runs with `--agent`, so the `make pre-push`/`pre-pr` rule keys on `agent_id` alone. Muse and agy payloads have no such field, so that one rule never fires there; the other rules do. The hook scans only the command word of each shell segment (quotes, heredoc bodies, comments, `$(...)`, backticks and `sh -c` strings are handled) and does not try to see through shell variables or `--input` files; it is a guardrail for honest mistakes, not a sandbox.

**Accepted false positives (owner-order guards).** These are refused on purpose, in every repo, with no waiver: `touch` or `rm` through a substitution that names `.git` or a glob component; an interpreter or `sh -c` text that mentions `owner-orders`; a bare `*` glob beside `.git` in a writer; `tar` with any operand that is `.git`; and a `git push` anywhere in a command that also holds `tmux`, `at`, `batch`, `crontab`, `disown`, `screen -d`, `daemonize`, or `systemd-run`. A block backgrounded with `&` anywhere after a `git push` counts as holding the push, even when the push sits before it (`git push origin x; while sleep 30; do gh pr checks 12; done &`): run the loop as its own command, or as `nohup bash -c '...' &` after the `;`. A variable that holds the path or the git dir (`d=$(git rev-parse --git-dir); ln -s "$d" /tmp/g`) is not followed (residual risk, see [owner-order-tokens](../docs/eshu/owner-order-tokens.md)).

## Bash writes and the Claude Code repo-install gap

An agent that edits through a shell command never reaches the `Edit` matcher, so
`skill-nudge.sh` also runs on `Bash` (#170). `lib/bash-write-targets.py` lists the
files the command writes, and each one goes through the same governed-path and
skill-marker check an `Edit`'s `file_path` gets. A command is read as writing a
file when it uses:

- a `>`, `>>`, `>|`, `&>` or `N>` redirect (not `>&2`, `2>&1`, or a target under
  `/dev/`), including `cat > file <<EOF`;
- `tee` or `tee -a`;
- `sed -i` (GNU `-i`, `-i.bak`, `--in-place`; BSD `-i ''` and `-i .bak`) or
  `perl -i` / `-pi`;
- `cp`, `mv`, or `install` (excluding `-d`/`--directory`), by destination (`-t DIR` and an existing directory included);
- `gofmt -w`, `goimports -w`, `git checkout -- PATH...`, `git restore` (unless `--staged`/`-S` only; follows `git -C DIR` and expands existing directories within a visit cap), `dd of=PATH`, and `truncate`;
- `git apply` and `patch` when the patch file is a literal path (operand, `-i`/`--input`, or `<` stdin redirect) or `patch` names a literal target, honoring `-p`/`--strip`, `-d`/`--directory`, and read-only `--check`/`--dry-run` flags (parsed by `lib/bash_write_extra.py` and `lib/bash_patch_parse.py`);
- a Python `open(path, 'w'|'a'|'x'|'r+')`, `Path(path).write_text(` / `write_bytes(`,
  or Perl `open(FH, '>', path)`, with a literal path (also through a plain
  `p = Path('x.go')` binding), read only from a `python -c` / `perl -e` argument,
  or, when stdin is the program (a bare `python3` / `perl`, or `python3 -` /
  `perl -`), from a heredoc, a here-string (`<<< "code"`) or a literal `echo` /
  `printf` piped in (`echo "open('x.go','w')" | python3`, also with the command on
  the next line). Piped or heredoc text is read as data only when the command
  positively shows it: `-c`/`-m` (python), `-e`/`-E` (perl) or a script operand other
  than `-`, `/dev/stdin`, `/dev/fd/0` or `/proc/self/fd/0` (any slash or dot spelling,
  such as `//dev/stdin` or `/dev/./stdin`, counts as the same operand). `python -i`
  keeps reading stdin after its own program, so it is always scanned. Option values
  (`-Wonce`, `-MFile::Temp`, `-Ilib/Perl`) are not read as switches, and an option the
  hook does not recognize leaves stdin scanned. `python3.N`, `pypy3` and `perl5.N` are
  interpreters too. `uv run`, `poetry run`, `pipx run`, `timeout [OPTS] DURATION` and
  `sudo` / `env` / `nice` and similar are looked through to the program; `uvx` and
  `uv tool run` skip to the first `python` / `perl` word (an absolute path such as
  `/usr/bin/python3` counts, a relative tool argument such as `src/python` does not), whatever
  options come first, but never read the value of `--python` / `-p` as that word. An
  `rg` pattern or a `gh` comment that quotes `open('x.go', 'w')` is text, not a write.
  The parsing lives in `lib/bash_interp.py`, the shell lexer in `lib/bash_shell_lex.py`.

Relative paths resolve against the payload's `cwd` (Codex: its `workdir`), following
`cd DIR` / `pushd DIR` inside the command and `bash -c '...'` wrappers. Heredoc
bodies and `#` comments are skipped for the shell scan, so `if a > b` in a Go
snippet is not a redirect. The hook fails open (exit 0) when no target resolves, and
these forms are not seen at all: a path built from `$VAR`, `$(...)` or a glob; a file
list piped to `xargs`; `git checkout <path>` without `--` (ambiguous with branch switches); `git apply` or `patch` reading piped stdin with no literal patch file (or a missing, unreadable, or >1 MiB patch file); code piped into an interpreter from anything but a literal `echo` / `printf`; a
program run through a wrapper the hook does not know (`ionice`, `stdbuf`, `setsid`,
`taskset`, `xargs`), an interpreter of another language (`ruby`, `node`), or stdin
named through a path the hook cannot resolve (`/proc/$$/fd/0`, `../../dev/stdin`); a shell that reads its script from stdin (`bash <<EOF`, `bash -s <<< ...`,
`echo '...' | bash`), whose body is not scanned; and a command that writes through a script or build target it runs (`make gen`). A `[[ a > b ]]` test is read as a redirect. The
same `/tmp/claude-skill-override-<session>` escape hatch applies.

If the helper itself fails (a partial install, a bug), the hook still exits 0 so a
broken gate never blocks work, but it appends a `nudge-helper-error` telemetry event.
The Bash screen is pure bash: a command with no write-like text and no JSON `\u`
escape never starts Python. A payload holding a `\u` escape goes to the helper,
which decodes it.

**Trust note.** A command or an Edit can name a path in any directory, so
`skill-nudge.sh` sources a repo's `.agents/nudge-table.sh` only for the trusted project
root: `CLAUDE_PROJECT_DIR` when it is set, else the kit root of the payload's `cwd`.
Roots are compared by canonical path, so a symlinked project directory, a trailing
slash, or a `..` hop does not change which root is trusted. A linked git worktree of
the trusted root is trusted too, and its own table runs: its `.git` file must name an
entry under `<trusted>/.git/worktrees/` whose `gitdir` back-link names that worktree,
so a foreign clone cannot claim the relationship by writing a pointer file. The
relationship runs one way. A session rooted in a linked worktree trusts only that
worktree's table: the main checkout and sibling worktrees fall back to the builtin
table and log `nudge-table-untrusted`. The table that runs is the one at the canonical
path the check judged, not a second resolution of the spelled root. A path
under any other kit root is checked against the builtin table alone, and that root's
table never runs; when such a table exists and is skipped, the hook appends a
`nudge-table-untrusted` telemetry event instead of failing silently. Global installs
(`KIT_GLOBAL_HOOK=1`) never source a repo table at all.

Coverage by harness: `hooks/hooks.json` registers the `Bash` entry for Claude Code. The
Codex adapter maps `exec`, `exec_command` and `shell` to `Bash` and forwards `workdir`
(else `cwd`), and a `shell` call whose `command` is an argv array is quoted back into one
shell string first. Those payload shapes are written from the adapter's assumptions and
tested against them; no live Codex call has been captured to pin them, so a Codex
version that sends the command another way is not gated until a captured payload is
added to `scripts/tests/test-codex-hooks.sh`. The Muse and agy registrations still route
`skill-nudge.sh` through their edit tools only.

**Repo-install gap.** `./install.sh --hooks --repo` symlinks the scripts into
`.claude/hooks` and writes registrations for Muse (`.muse/hooks.json`) and agy
(`.agents/hooks.json`), but writes nothing for Claude Code. Claude Code reads its
hooks from `.claude/settings.json`, which a consuming repo owns and usually tracks.
The installer does not merge into it because the entries would need the
`${CLAUDE_PROJECT_DIR}` command form (the global installer writes absolute paths
instead), a repo install next to a plugin or global install would fire every hook
twice, and a rewrite of a consumer's settings file is not something an installer
should do unasked. A repo that ran only `--hooks --repo` therefore has the scripts
but no `skill-nudge`, `Bash` writes included, until one of these is done:

- install the marketplace plugin (it registers `hooks/hooks.json`);
- run `./install.sh --hooks --global claude` (merges the same entries into
  `~/.claude/settings.json`, idempotently, with a plugin-covered check);
- paste the snippet under "Manual wiring" into the repo's `.claude/settings.json`.

## Manual wiring (Claude Code)

```json
{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Edit|MultiEdit|Write", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/skill-nudge.sh"}
      ]},
      {"matcher": "Edit|MultiEdit|Write", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/worktree-edit-guard.sh"}
      ]},
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/skill-nudge.sh"}
      ]},
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/guard-live-gate.sh"}
      ]},
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/command-deny.sh"}
      ]},
      {"matcher": "ScheduleWakeup|CronCreate|RemoteTrigger|mcp__scheduled-tasks__.*|mcp__ccd_session__start_session", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/scheduled-prompt-guard.sh"}
      ]}
    ],
    "PostToolUse": [
      {"matcher": "Skill", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/skill-loaded.sh"}
      ]},
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/issue-capture.sh"}
      ]},
      {"matcher": "Edit|MultiEdit|Write", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/eshu-doc-staleness.sh"}
      ]}
    ],
    "UserPromptSubmit": [
      {"hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/goal-refresh.sh"}
      ]},
      {"hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/owner-order-mint.sh"}
      ]}
    ],
    "SessionStart": [
      {"matcher": "compact|resume", "hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/on-compact.sh"}
      ]}
    ],
    "Stop": [
      {"hooks": [
        {"type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/hooks/goal-continue.sh"}
      ]}
    ]
  }
}
```

Codex (`~/.codex/config.toml` / `~/.codex/hooks.json`): `codex/eshu-doc-staleness.sh` on `apply_patch`, `codex/skill-loaded.sh` on `PostToolUse`, `codex/skill-nudge.sh` on `PreToolUse`, `codex/pr-watch-nudge.sh` on shell `PostToolUse`, and `codex/goal-continue.sh` on `stop`. All Codex adapters export `KIT_HARNESS=codex` so `skills-usage.jsonl` attributes events accurately.

Cursor (`.cursor/hooks.json`, template in `hooks/cursor/hooks.json`): `cursor/pr-watch-nudge.sh` on `afterShellExecution` exports `KIT_HARNESS=cursor` and returns `additional_context` with the exact `scripts/watch-pr.sh --exit-on-event` command after `gh pr create`.

## Muse Code

No manual wiring. `./install.sh --hooks --repo /path/to/repo` also links the
`muse/` wrappers into `.muse/hooks/` and writes `.muse/hooks.json`, the
registration file Muse reads at session start. Project hooks run only
after you trust the folder, so the written file is inert until then. An
existing `.muse/hooks.json` is never overwritten; the installer preserves it
and says so.

Each wrapper translates the Muse envelope where it differs from Claude's
(`tool_input.path` vs `file_path`, `turn_id` vs `prompt_id`, `read_skill`'s
`name` vs `skill`) and delegates to the `.claude/hooks/` sibling, so hook
logic stays in one copy. Matchers are Muse tool names, one entry per tool.
Wrappers fail open on garbage payloads and on a missing sibling. Repo-specific
guards (eshu's dispatch guard and goal-role router entries) are not part of
the generic set; they stay in the consuming repo's own `hooks.json`.

`stop-failure.sh` handles the `StopFailure` event: when a turn ends in a
final model failure, it records an at-most-once note (`.claude/`
`active-goal.<session>.resume`) with the failure category, and the next
`UserPromptSubmit` surfaces it through the normal goal restatement -- or
standalone when no goal is in flight -- then deletes it. A retired goal
clears a leftover note silently instead. Treat the note like any other
goal file for version control: wherever a repo ignores `active-goal*`,
ignore `active-goal.*.resume` too, so a failure note is never committed.
Be clear-eyed about what this
does not do: no hook can re-drive a dead turn or retry the model call.
The runner already retried before giving up; the note means the next turn
starts from what was in flight instead of a blank slate. Consuming repos
adopt it the same way as the other wrappers (re-run the installer to link
the new files); the global pseudo-root picks it up through the generated
`managed-hooks.json` with no extra step.

### Global install (machine-wide, opt-in)

Per-repo installs are untracked artifacts: they do not follow you into other
repos or fresh worktrees. `./install.sh --hooks --global muse` installs the
same wrappers once per machine instead. It links a pseudo-root tree under
`~/.config/muse/agent-kit-hooks/` (mirroring the repo layout, so wrappers
resolve their siblings unchanged) and registers it by setting
`managed_hooks_path` in `~/.config/muse/settings.json` to the tree's
generated `managed-hooks.json`. Read this before opting in:

- **Hooks run outside the Muse sandbox in every workspace, including
  untrusted ones, with no trust step.** That is why this is an explicit
  command, never part of `--global`.
- **No double firing.** The global copy of each wrapper defers (exits 0)
  when the payload repo's own `.muse/hooks.json` registers the same
  wrapper for the same event and matcher; partial project files defer
  exactly what they register and leave the rest to the global copy.
- **Global hooks never execute repo code.** The builtin nudge table applies
  (a repo's `.agents/nudge-table.sh` is not sourced), the doc-staleness hook
  no-ops, and goal-router expansion stays off. Reading per-repo *data*
  (goal files under the payload `cwd`) is the point and stays on.
- **The tree is symlinks into your kit checkout.** Keep the checkout in
  place; if it moves, re-run the installer. A dangling pointer or wrapper
  does not break Muse (verified), it just stops the hooks.
- **Settings safety.** The writer is strict JSON: it refuses (file
  untouched) on malformed JSON, a non-object top level, a `schema_version`
  other than 1, a symlinked `settings.json`, or a `managed_hooks_path`
  already pointing elsewhere — that pointer is never reclaimed, only set
  when absent. Successful writes are atomic and normalize formatting.
- **Undo:** remove the `managed_hooks_path` key from `settings.json` and
  delete `~/.config/muse/agent-kit-hooks/`.

### Global install for Claude Code (machine-wide, opt-in)

Plugin users already get machine-wide hooks through the marketplace plugin
(`hooks/hooks.json` auto-registers). `./install.sh --hooks --global claude`
is the non-plugin path: it links a pseudo-root tree under
`~/.claude/agent-kit-hooks/` (mirroring the repo layout, so siblings resolve
their lib unchanged) and merges the same 17 entries into the `hooks` block of
`~/.claude/settings.json` with absolute commands into that tree. Matchers
stay exactly as in `hooks/hooks.json` — Claude matches them as regex
alternation natively (`Edit|MultiEdit|Write` in one entry, verified live),
unlike Muse one-entry-per-tool. Read this before opting in:

- **No double firing.** Every generated command runs with
  `KIT_GLOBAL_HOOK=1`, under which global hooks never execute repo code: the
  builtin nudge table applies (a repo's `.agents/nudge-table.sh` is not
  sourced), the doc-staleness hook no-ops, and goal-router expansion stays
  off. Reading per-repo *data* (goal files under the payload `cwd`) stays on.
  Entries the plugin registration already covers (same event, matcher, and
  hook basename) are skipped with a warning, so plugin users never fire
  twice; re-run the installer after disabling the plugin to pick them up.
- **Settings safety.** The writer is strict JSON: it refuses (file untouched,
  no tree created) on malformed JSON, a non-object top level or `hooks`
  block, or a symlinked `settings.json`. Existing entries and unknown keys
  are never touched — covered entries are skipped, the rest are appended —
  and reruns are byte-identical. Successful writes are atomic and normalize
  formatting.
- **The tree is symlinks into your kit checkout.** Keep the checkout in
  place; if it moves, re-run the installer.
- **Undo:** delete the kit entries from `~/.claude/settings.json` and remove
  `~/.claude/agent-kit-hooks/`.

### Global install for OpenCode (machine-wide, opt-in)

OpenCode has no shell-hook lifecycle: behavior ships as a small JavaScript
V2 server plugin (`{ id, setup(context) }`) instead. `./install.sh --hooks --global opencode`
copies one generated file,
`~/.config/opencode/plugins/eshu-bridge.js` (auto-discovered, no settings
merge), with this checkout's path baked in. The bridge translates OpenCode V2
hooks and events into the same sibling envelopes the other harnesses use, then
runs the shared bash scripts with `KIT_HARNESS=opencode` — the hook logic stays
in one copy per event. Every mapping below was verified live against OpenCode
v2.4.0.

| Kit hook | OpenCode V2 hook / event | Status |
|---|---|---|
| goal-refresh, resume note, owner-order-mint | `session.hook("prompt")` appends restated goal and owner-order context to `input.prompt.text` | Shipped on V2 |
| command-deny, worktree-edit-guard, scheduled-prompt-guard | `tool.hook("execute.before")` runs the shared guards and rejects the call on exit 2 | Shipped on V2 |
| stop-failure note | `event.subscribe` (`session.execution.failed` / `session.error`) records a note on terminal provider failure | Shipped on V2, verified live |
| on-compact warning | `session.hook("compaction")` pushes the warning text block to `input.system` | Shipped on V2, verified live |
| skill-loaded markers | `tool.hook("execute.after")` records `skill` tool and `SKILL.md` reads with `KIT_HARNESS=opencode` | Shipped on V2, verified live |
| skill-nudge, live-gate, issue-capture | remaining `execute.before` / `execute.after` adapters | Future adapter |
| doc-staleness | global hooks never execute repo code, so the checker no-ops by rule | Not applicable |

The plugin uses Node builtins only (zero external `@opencode/plugin` package
import required) and default-exports `{ id: "eshu-bridge", setup(context) }`
returning an async cleanup disposer. Non-gate handlers fail open and never
throw; `execute.before` rejects only on sibling exit 2.

- **Trust model.** The plugin is in-process code, so the global bridge shells
  out only to this kit checkout, never to repo code. Sibling writes stay
  where the other harnesses put them: the resume note lands in the session's
  own cwd, beside its goal file. The bridge file carries a Generated-by
  marker; uninstall regenerates the expected content and byte-compares
  before deleting, and never scans the shared plugins directory, so user
  plugins are never inventoried or touched.
- **Undo:** `./install.sh --uninstall --hooks --global opencode`. If you moved
  the checkout since installing, reinstall from the new location first so
  uninstall recognizes the file; otherwise it keeps it and tells you to
  remove it by hand.

## Antigravity (`agy`)

`./install.sh --hooks --repo /path/to/repo` also links the `agy/` wrappers
into `.agy/hooks/` and merges one key, `eshu-agent-kit`, into
`.agents/hooks.json`. agy's `hooks.json` is name-keyed, so the merge never
touches your other keys or their order; a re-run is byte-identical. The
installer refuses (file untouched, nothing agy-related linked) on invalid
JSON, a non-object, a duplicate key, a byte-order mark, a symlink, or an
`eshu-agent-kit` key whose commands are not the kit-generated ones.
Project hooks run only for trusted workspaces (unverified for this install).

| agy event | Matcher | Kit hook it runs |
| --- | --- | --- |
| `SessionStart` | none | `session-start.sh` (bootstrap anchor when active goal or `DERIVED:` constraints exist) |
| `PostToolUse` | `read_file\|view_file` | `skill-loaded.sh`, only for `.../skills/<id>/SKILL.md` (writes inside `artifactDirectoryPath/scratch/agent-kit/`) |
| `PostToolUse` | `edit_file\|write_file` | `eshu-doc-staleness.sh` |
| `PostToolUse` | `run_command` | `pr-watch-nudge.sh`, `issue-capture.sh` (returns empty neutral; queues guidance into outbox for `PreInvocation`) |
| `PreToolUse` | `edit_file\|write_file` | `skill-nudge.sh`, `worktree-edit-guard.sh` |
| `PreToolUse` | `run_command` | `skill-nudge.sh` (Bash writes + Wave 3 command-intent gating), `guard-live-gate.sh`, `pr-watch-guard.sh`, `issue-shape-guard.sh`, `command-deny.sh`, `proof-gate.sh` |
| `PreToolUse` | `schedule\|invoke_subagent` | `scheduled-prompt-guard.sh` |
| `PreInvocation` | none | `owner-order-mint.sh`, `on-compact.sh` (watches `CHECKPOINT`, clears markers, injects Re-Anchor Card), `goal-refresh.sh` (restates goal once per prompt, drains outbox, emits debounced drift Compass Pulse) |
| `Stop` | none | `goal-continue.sh` (counts `PLANNER_RESPONSE` `tool_calls` as progress) |

**Adapter contract.** agy speaks camelCase JSON on stdin and reads one JSON
object on stdout; the kit siblings block with exit 2 and stderr, which agy
does not understand. So each wrapper translates in, runs the `.claude/hooks/`
sibling with `KIT_HARNESS=agy`, translates the verdict out, prints at most one
JSON object, and always exits 0. Neutral is **empty output**: a live agy
1.5.18 run treated a PreToolUse reply of `{}` as a deny (the tool call failed
with an empty reason), while empty output, and `{}` from PostToolUse or Stop,
were accepted. A sibling block becomes
`{"decision":"deny","reason":...}` (the skill-nudge reason also tells the
model to `read_file` the skill's `SKILL.md`, since agy has no Skill tool) or,
for Stop, `{"decision":"continue","reason":...}`. `"allow"` is never emitted:
agy defines it as an automatic approval that would skip the user's permission
prompts. Garbage input, a missing sibling or a missing `python3` print nothing.
Tool hooks time out at 10 seconds, Stop at 30.

- **Stop guards & harness boundaries.** Acts on `NO_TOOL_CALL` with `continuationActive` (agy 1.5.6+). All per-session state (`active-goal`, skill markers, `session-state.json`, turn id, outbox) lives inside `<artifactDirectoryPath>/scratch/agent-kit/` (fallback `${XDG_STATE_HOME:-~/.local/state}/agy/agent-kit/<cid>`), never `.claude/` or `/tmp/claude-*`. `goal-progress.sh` counts `PLANNER_RESPONSE` `tool_calls` as real progress.
- **Telemetry.** Events go through the same `si_event` log with harness
  `agy`; the skill-loaded marker convention is shared. Hook skill loads count
  reads only, while the transcript extractor also counts edits and writes of
  a `SKILL.md`, so the two totals can differ slightly.
- **Version floor.** `hookEventName`, `cwd` and `toolCall.id` need agy 1.5.4;
  `continuationActive` needs 1.5.6.
- **Envelope fixtures.** `hooks/tests/testdata/agy-*.json` are synthetic,
  built from agy's hooks doc and transcript argument names, not live
  captures. A probe hook on agy 1.5.18 in print mode did confirm: the read
  tool is `read_file` with `args.Path`; the Stop payload spells the key
  `continuationActive`; hooks inherit `HOME` and `TMPDIR` (`XDG_DATA_HOME` is
  unset) and run with the `.agents` directory as cwd; and a workspace
  `.agents/hooks.json` loads in a fresh folder with no trust step.

### Global install for agy (machine-wide, opt-in)

`./install.sh --hooks --global agy` links a pseudo-root tree under
`~/.gemini/config/agent-kit-hooks/` and merges a key named
`eshu-agent-kit-global` (the repo install uses `eshu-agent-kit`; distinct
names, so same-named hooks never depend on how agy merges two files) into
`~/.gemini/config/hooks.json` with absolute commands that set
`KIT_GLOBAL_HOOK=1`. **These hooks run in every workspace with no trust
step**, so this is an explicit command, never part of `--global`. Siblings
never execute repo-supplied code under `KIT_GLOBAL_HOOK=1` (the Stop hook
still reads goal files under the payload `cwd`, as the other global installs
do).

**No double firing, and no silenced guard.** The global copy always fires and
never reads the workspace it runs in. The *repo* copy stands down only when
the invoking `agy` process's active `hooks.json` (`<dir>/config/hooks.json`
when launched with `--gemini-dir <dir>` such as T3 Code, otherwise
`$HOME/.gemini/config/hooks.json`; a symlink under a custom `--gemini-dir` is
accepted only when it resolves to the regular `$HOME/.gemini/config/hooks.json`)
parses as strictly as Go (no `NaN`/`Infinity`, out-of-range numbers or BOM, and no two
keys equal after case-folding at any level, because Go matches keys
case-insensitively) holds an `eshu-agent-kit-global` key that deep-equals the
WHOLE generated key (so no `enabled` member and no hand edit to any wrapper's
entry), and the global tree's wrapper, sibling and lib files are in place
(symlinks into the kit are the design). `HOME` unset, empty or relative, or
any doubt, means the repo copy fires too. A workspace can therefore add a
firing but never switch a global guard off. `skill-nudge` is the exception
that keeps a repo copy useful: it still runs and exits at once unless the repo
has its own `.agents/nudge-table.sh`, which the global copy never sources. With
a global install, a repo table can extend the builtin nudge arms but not
narrow or replace them; with none, the repo table applies in full.

Double firing happens only with an unusable `HOME`, a hand-edited global key,
or a repo nudge table. Costs, measured: `skill-loaded` writes its event twice,
the nudge and live-gate deny twice (same verdict), and `goal-continue` mints a
second turn id, so a goal's continuation budget runs double (one continuation
fewer). It is bounded and cannot loop.

**Upgrading from the first agy release.** That release printed `{}` as its
neutral reply and as the "wrapper missing" fallback, which agy treats as a
PreToolUse deny. Re-run `./install.sh --hooks` (repo or `--global agy`): the
installer recognizes the old command shape as its own and rewrites it.
Until a global install is re-run its key no longer deep-equals the generated
one, so repo copies fire beside it (the safe double fire above).

The merge refuses on the same conditions as the repo install. Undo:
`./install.sh --uninstall --hooks --global agy` removes the key only when it
still equals what the installer wrote (a modified key is kept and reported),
deletes the file only when nothing else is left in it, then removes the tree.

## Skills insights telemetry

Which skills get loaded, which loads were forced, and how sessions end —
for improving how we work, not for watching people.

**Events.** `skill-loaded.sh` appends `skill-load` (skill id, session,
harness); `skill-nudge.sh` appends `nudge-block` (demanded skill ids) on its
refusal path and `nudge-helper-error` when its Bash write helper fails; `issue-shape-guard.sh` appends `issue-shape-block` on its refusal
path; `proof-gate.sh` appends `proof-gate-block` on its refusal path; `pr-watch-guard.sh` and `pr-watch-nudge.sh` append `pr-opened`,
`pr-watch-armed`, and `pr-watch-block`; `goal-continue.sh` appends `goal-done`,
`goal-released` (stop count), `goal-blocked-watcher`, or `goal-continued`
(progress, remaining, turn); `stop-failure.sh` appends `model-failure`
(category only, never details). Muse and Codex wrappers attribute via
`KIT_HARNESS`. All events go to `$XDG_DATA_HOME/eshu-agent-kit/skills-usage.jsonl`
(fallback `~/.local/share`), rotated at 5 MiB keeping one spare.

**Privacy bar.** Skill names, outcome labels, counters, timestamps. No prompt
content, no file contents, no file paths, no identifiers beyond the
truncated session id. Every failure path is silent and non-blocking;
`ESHU_SKILLS_TELEMETRY_OFF=1` disables all of it.

**Manual probes.** Firing an installed hook by hand (or any live-fire check
outside the suites) writes to the real log under your actual `$HOME`, and
fixture session ids then pollute every later debrief. Export
`ESHU_SKILLS_TELEMETRY_OFF=1` for such runs; the suites already run hermetic
and need no change.

**Coverage.** Hook telemetry (`skills-usage.jsonl`) covers all five harnesses:
Claude, Muse, Antigravity (`agy`), Codex (`codex/skill-loaded.sh`,
`codex/skill-nudge.sh`), and OpenCode (V2 `eshu-bridge.js` via
`tool.hook("execute.after")` and `KIT_HARNESS=opencode`). Multi-machine: each
machine writes its own log; pass repeatable `--log` flags to `debrief aggregate`
to merge them.

**Standalone `/debrief` plugin.** The `/debrief` skill and multi-harness
debrief CLI have moved to the standalone repository
[linuxdynasty/debrief](https://github.com/linuxdynasty/debrief) so every
harness can install it via `npx -y github:linuxdynasty/debrief install` (or
via the Claude Code plugin marketplace `/plugin marketplace add linuxdynasty/debrief`).
On machines running `eshu-agent-kit` hooks, set
`DEBRIEF_DATA_DIR="$HOME/.local/share/eshu-agent-kit"` (or pass
`--log ~/.local/share/eshu-agent-kit/skills-usage.jsonl` and
`--aliases templates/repo-overlay/eshu-aliases.tsv`) so standalone `debrief`
reads the kit's hook telemetry and aliases directly without overwriting or
duplicating hook configs.

**Limits.** Hook telemetry stays strictly content-free. Aggregates and
model-estimated facets show correlation, not causation — never rank people or
harnesses, and treat `no-progress-session share` as coincidence until
corroborated.
