# Architecture

This repo is the single source of shared agent material. The installer
(or the Claude Code plugin) links it into whichever harness you run, at
the version your repo pins.

## The pieces

- **`skills/`** — written procedures split into `skills/core/` (portable) and
  `skills/eshu/` (Eshu-coupled). [skills/registry.md](../../skills/registry.md)
  is the single source of truth for the layer map, rename table, and
  portability tests.
- **`agents/`** — subagent role definitions. `agents/roles.json` is the source
  of truth; `agents/agent-roles.py` renders per-harness mirrors and fails on
  drift.
- **`hooks/`** — lifecycle scripts the harness runs at set moments. Every hook
  fails open outside its scope. Inventory, adapters, and wiring live in
  [hooks/README.md](../../hooks/README.md).
- **`rules/`** — path-scoped rules for Claude Code, validated in this kit by
  `scripts/rules-lint.sh` (and in consuming repos by
  `scripts/claude-rules-lint.sh`). See [rules/README.md](../../rules/README.md).
- **`docs/eshu/`** — process docs linked by Eshu skills so links resolve inside
  the kit. Ownership and sync rules live in [docs/eshu/README.md](../eshu/README.md).
- **`templates/repo-overlay/`** — pin and pointer files a product repo copies
  in. Product repos own their overlay; this repo owns the shared material
  ([AGENTS.md](https://github.com/eshu-hq/eshu-agent-kit/blob/main/AGENTS.md)).

## Boundaries

- Keep every skill, agent, rule, and hook portable first. Eshu coupling
  lives in `skills/eshu/` and named adapters, never in `core/`.
- Never copy kit material into a product repo. Pin a version, run `install.sh`.
- The kit is files — markdown, JSON, and scripts. It calls no Eshu API,
  reads no Eshu database, runs no service, and stores no Eshu data.
