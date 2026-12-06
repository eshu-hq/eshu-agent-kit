# Reference

## What you get

Rather than hardcoding counts that drift, inspect each component's source of
truth directly:

| Component | Source of truth | Loads via |
| --- | --- | --- |
| Skills (`skills/eshu/`, `skills/core/`) | [skills/registry.md](../../skills/registry.md) | Claude Code plugin, or `install.sh` on any harness |
| Subagent roles (`agents/`) | `agents/roles.json` | `install.sh --agents` |
| Hooks (`hooks/`) | [hooks/README.md](../../hooks/README.md) (`hooks/hooks.json`) | Plugin via `hooks/hooks.json`, or `install.sh --hooks` |
| Path-scoped rules (`rules/`) | [rules/README.md](../../rules/README.md) | `install.sh --rules --repo DIR` (Claude Code) |
| Process docs (`docs/eshu/`) | [docs/eshu/README.md](../eshu/README.md) | Linked from Eshu skills and the Eshu adapter |

Do not assume a generically named skill is portable — check
[skills/registry.md](../../skills/registry.md) for the layer split and T1–T3
portability tests.

## Harness support

Run `./install.sh --help` for the live flag reference, scopes, and defaults.
With `--global` and no harness name, `install.sh` auto-detects installed
harnesses (falling back to all only when none are detected); pass `--all` or
explicit names (`claude`, `codex`, `opencode`, `muse`, `cursor`, `agy`) to
override.

| Harness | Skills | Roles | Hooks | Rules |
| --- | --- | --- | --- | --- |
| Claude Code | plugin or installer | installer | plugin registers via `hooks/hooks.json`, or `--hooks` | yes (`--rules --repo`) |
| Codex, OpenCode, Cursor | installer | installer | `--hooks` plus harness wiring | no |
| Muse | installer | installer | `--hooks` (writes registration) | no |
| Antigravity (`agy`) | installer (`~/.gemini/config/skills`, repo `.agents/skills`) | installer (`~/.gemini/config/agents`, repo `.agy/agents`) + `agy-exec` | `--hooks --repo` or `--hooks --global agy` (writes registration) | no |

Every hook fails open outside its scope, so installing the plugin does not
affect unrelated repos. See [hooks/README.md](../../hooks/README.md) for
per-harness adapters (such as `hooks/codex/` and `hooks/agy/`).

## Generated files

Subagent role source of truth is `agents/roles.json`.
`agents/agent-roles.py generate` renders the per-harness mirror files and
`agents/agent-roles.py check` fails on drift.

## Runtime needs

`bash` and `python3` (plus Node >= 18 if invoking via `npx`). Hooks are plain
bash and python3 scripts; the installer is bash with python3 helpers for config
merges. There is no `go.mod`, `Dockerfile`, or `Makefile`, and nothing to
deploy.
