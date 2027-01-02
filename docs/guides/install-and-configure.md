# Install and configure

Run `./install.sh --help` for the full flag reference, part combinations (`--skills --agents --hooks --rules`), `--pick`, `--doctor`, and examples.

## Remote versioned install

```sh
curl -fsSL https://raw.githubusercontent.com/eshu-hq/eshu-agent-kit/main/install.sh | bash -s -- --version v0.3.1 --global
npx -y github:eshu-hq/eshu-agent-kit#v0.3.1 --global
```

Passing `--version <tag|latest|pin|main>`, `--stage`, `curl | bash`, or `npx` stages an immutable copy under `~/.local/share/eshu-agent-kit/versions/<tag>/` (respecting `XDG_DATA_HOME` and `ESHU_AGENT_KIT_DATA_DIR`), verifies `SHA256SUMS` on release tarballs (failing closed on mismatch, with shallow git-tag fallback), and updates `current` on global installs. Pass `--refresh` to re-fetch; upgrades prune stale links automatically unless `--no-prune` is passed.

## Uninstall behavior

```sh
./install.sh --uninstall --repo /path/to/repo [--force]
./install.sh --uninstall --global [harness...] [--force]
```

Removes only provably kit-owned artifacts (symlinks into the kit, marker files, byte-identical copies, matching `.agent-kit-version`). User files, modified copies, and external links always survive. Alias wrappers (`.kit-alias`) survive unless `--force` is passed.

Bare `--uninstall --global` leaves hook registrations in place (use explicit `--hooks --global <harness>` to undo); global uninstall never edits settings files holding model choices or hook entries (OpenCode JSONC, Muse `managed_hooks_path`, Claude `settings.json`), printing manual undo steps instead.

## Skill name aliases (`--aliases`)

Use `--repo DIR --aliases manifest.tsv` when a repo exposes kit skills under different harness names (e.g. `code-review` -> `eshu-code-review`; see [templates/repo-overlay/eshu-aliases.tsv](../../templates/repo-overlay/eshu-aliases.tsv), format `alias<TAB>source`).

- Materializes one wrapper dir per alias in `.claude/skills` and `.codex/skills` with rewritten frontmatter `name:`, copied `.md` files with alias cross-links, symlinked non-`.md` assets, and a `.kit-alias` marker.
- Renamed sources are skipped in `.agents/skills` (preventing duplicate generic twins); identical `alias==source` rows still link normally.
- Re-runs refresh matching `.kit-alias` wrappers; real colliding paths fail loudly and roll back fresh wrappers/symlinks. Removed aliases are reported as stale, never auto-deleted.

## Non-obvious installer & per-harness behavior

- **Auto-detection:** bare `--global` checks `$HOME` for existing harness dirs (`~/.claude`, `~/.codex`, `~/.config/opencode`, `~/.config/muse` / `~/.agents`, `~/.cursor`, `~/.gemini/config` / `~/.gemini/antigravity-cli`), falling back to all six if none exist. `--hooks --global <harness>` never auto-detects.
- **Models & upgrades:** `--global` writes agent files atomically (replacing legacy symlinks safely). Fresh installs default to [agents/roles.json](../../agents/roles.json); upgrades default to each harness's existing installed model. During global agent installs, the installer discovers available models per harness (`opencode models` with effort-variant hints from `~/.cache/opencode/models.json` on OpenCode, `~/.codex/models_cache.json` on Codex, and harness aliases/tiers elsewhere), warns when defaults are unavailable on that machine, and lets you pick by tier (`fast`/`workhorse`/`deep`/`arbiter`), per role, or keep defaults using numbered choices, `N#variant` (for example `2#high`), or `/query` search (for example `/copilot`, `/all`). On OpenCode, model choices merge into `~/.config/opencode/opencode.jsonc` (tolerates comments/trailing commas; exits nonzero without touching unparseable files).
- **Collisions & repo mode:** non-symlink existing skill paths are preserved and reported. `--repo` never prompts and writes [VERSION](../../VERSION) to `.agent-kit-version` (upgrade by bumping the pin and re-running).
- **Clean tree:** a repo install records only the exact kit-owned entries it created (never whole trees such as `.claude/skills/`, so consumer files there stay visible) in a per-prefix managed block in the repo's `.git/info/exclude` (resolved through the common git dir, so linked worktrees share it), so `git status` stays clean without the consumer gitignoring kit material. The tracked `.gitignore` is never touched, `.agent-kit-version` stays visible so the pin can be committed, and `--uninstall --repo` prunes only entries no worktree still holds, dropping the block when none remain.
- **Antigravity (`agy`):** global installs link `~/.gemini/config/skills` and write `~/.gemini/config/agents`. Repo mode links `.agents/skills` and `--agents --repo` links `.agy/agents` (keeping `.agents/agents` for Muse). Caveat: Antigravity scans workspace `.agents/agents/` ahead of `~/.gemini/config/agents/`, so Muse workspace copies shadow global `agy` agents of the same name. Headless runs use `agents/agent-roles.py agy-exec ROLE TASK`. Hooks are opt-in: `--hooks --repo` merges `eshu-agent-kit` into `.agents/hooks.json`; `--hooks --global agy` merges into `~/.gemini/config/hooks.json`. See [hooks/README.md](../../hooks/README.md).

## Local SQLite code-graph onboarding

To index a repo into Eshu's zero-Docker embedded SQLite code graph, install git
auto-refresh hooks, and print the stdio MCP config for Claude Code, Codex, or
Antigravity in one command:

```sh
bash scripts/setup-local-codegraph.sh --worktree /path/to/repo --client claude
```

See [Local SQLite code-graph setup](local-codegraph-setup.md) for prerequisites,
`--go-typecheck`, `--no-hooks`, `--dry-run`, and the 3-tier tool-routing guide.
