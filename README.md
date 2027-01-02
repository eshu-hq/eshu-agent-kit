# eshu-agent-kit

Status: v0.3.1, the pinned release in [VERSION](VERSION). Releases are
SemVer git tags with verified tarballs, and a repo records the tag it uses in one pin file.

This is one shared kit of **34 skills** (8 portable core, 26 Eshu-specific),
**11 subagent roles**, hooks, and path-scoped rules for every coding agent
that works in eshu-hq repos. You install it by version instead of
copy-pasting it into each repo. A few terms before they show up below: a
skill is a written procedure an agent loads for a kind of task. A hook is a
small script the agent tool (the harness, such as Claude Code or Codex) runs
on its own at set moments, like before an edit. A subagent role is a named
helper-agent definition with its own instructions and model.

```mermaid
flowchart LR
    KIT["eshu-agent-kit (this repo)<br/>34 skills · 11 roles · hooks · rules"] -->|"install.sh or plugin,<br/>at a pinned version"| H["Agent harness on a machine<br/>Claude Code · Codex · OpenCode · Muse · Cursor · Antigravity"]
    H --> A["Agent working in an<br/>eshu-hq product repo"]
    R["Product repo overlay:<br/>.agent-kit-version + AGENTS.md pointers"] -.->|"says which kit<br/>version to install"| H
```

This repo is the single source of shared agent material, and the
installer (or the Claude Code plugin) links it into whichever harness
you run, at the version your repo pins. The kit runs no service and
stores no Eshu data.

## Trust box

What this kit reads, what it installs or emits, and what it never touches:

| Boundary | Exact behavior |
| --- | --- |
| **What it reads** | Local git metadata (`origin` URL, `HEAD`, linked worktrees, `.git/info/exclude`), `.agent-kit-version`, optional repo marker/table files (`.agents/require-worktree`, `.agents/nudge-table.sh`), harness hook JSON payloads on stdin, GitHub PR/thread metadata via `gh pr view` and `gh api graphql` when `pr-watch-guard.sh` checks a `git push`, and installed harness model catalogs during interactive `--global` agent setup. |
| **What it installs / emits** | Symlinks or atomic copies of skills, role files, hooks, and rules into selected harness or repo directories; immutable staged copies under `~/.local/share/eshu-agent-kit/versions/<tag>/` (respecting `XDG_DATA_HOME` and `ESHU_AGENT_KIT_DATA_DIR`); `.agent-kit-version` and a managed block in `.git/info/exclude` in `--repo` mode; local goal, resume, and skill-marker files during active sessions; and content-free usage events (skill names, outcome labels, counters, timestamps, truncated session ID) in `skills-usage.jsonl` unless `ESHU_SKILLS_TELEMETRY_OFF=1`. |
| **What it never touches** | Eshu APIs, databases, cluster credentials, prompt or file contents in telemetry, tracked `.gitignore` files, or existing non-kit user files and modified copies during install/uninstall. Eshu-scoped hooks fail open outside Eshu-family checkouts (except `pr-watch-guard.sh`, which runs on `git push` in any repo when installed). |

Global hook installs (`--hooks --global`) are opt-in and never execute
repo-supplied code (such as a repo's `.agents/nudge-table.sh`). See
[Hooks](hooks/README.md) for the exact trust model per harness.

## Portable core vs. Eshu-internal harness

The kit ships two distinct layers in one versioned package. Check
[skills/registry.md](skills/registry.md) for the layer map and the T1–T3
portability tests a skill must pass before it can move to `skills/core/`.

| Layer | Contents | Works on any repo? |
| --- | --- | --- |
| **Portable core** | `skills/core/` (8 skills: `architect`, `correct`, `explain`, `goal-creator`, `interrogate`, `ketchup`, `papercut`, `show-me-your-work`) plus opt-in generic guards (`worktree-edit-guard.sh` when `.agents/require-worktree` is set, the owner-order path guard in `command-deny.sh`, and `pr-watch-guard.sh`, which checks git author identity and unanswered P0/P1 PR threads via `gh` on `git push` in any repo) | Yes for `skills/core/` (zero coupling to Eshu product surfaces, CI gate names, or `eshu-hq` paths). The three listed hooks work on any repo but retain Eshu-specific default paths or hints (`resolve-review-threads`, `/tmp/pr-watch`, `eshu-review/owner-orders`). |
| **Eshu-internal harness** | `skills/eshu/` (26 skills covering code review, rigor, release, observability, vulnerability-intelligence collectors, and Eshu workflows), `agents/` (11 subagent roles), `rules/` (path-scoped Claude Code rules), `docs/eshu/` (process docs), and Eshu-scoped hooks (`skill-nudge.sh`, `guard-live-gate.sh`, `proof-gate.sh`, `public-hygiene.sh`, `issue-shape-guard.sh`, `owner-order-mint.sh`, `eshu-doc-staleness.sh`) | No. These cite Eshu surfaces, CI conventions, and `eshu-hq` repositories by design, and fail open outside Eshu-family checkouts. |

## When it fits, and when it doesn't

Use the full kit when an agent works in an `eshu-hq` repo and should follow
the shared procedures: driving an issue to a merged PR, reviewing code to the
shared bar, keeping long sessions resumable, and living with hook-enforced
guardrails. Use `skills/core/` on its own when you want portable planning,
design, interrogation, decision-trail, or catch-up workflows in any repo.

Don't copy kit files into a product repo, and don't treat the
`skills/eshu/` procedures as generic advice for unrelated codebases.
Pin a version, run the installer, and that's the whole integration.

## Shortest path in

On Claude Code, install it as a versioned marketplace plugin. That gets
you all 34 skills plus automatic hook registration:

```sh
claude plugin marketplace add eshu-hq/eshu-agent-kit
claude plugin install eshu-agent-kit@eshu-agent-kit
```

On any harness, install a versioned copy without managing a local clone (stages `~/.local/share/eshu-agent-kit/versions/<tag>/` and auto-detects installed harnesses):

```sh
# Universal curl installer (bash + python3)
curl -fsSL https://raw.githubusercontent.com/eshu-hq/eshu-agent-kit/main/install.sh | bash -s -- --global

# Universal npx installer (Node >= 18, pinned by SemVer tag)
npx -y github:eshu-hq/eshu-agent-kit#v0.3.1 --global

# Or from a local checkout
./install.sh --global              # auto-detected harnesses (pass --all for all 6)
./install.sh --repo /path/to/repo  # skills into one repo + writes its version pin
./install.sh --doctor              # verify harnesses, staged versions, and git identity
```

[Install and configure](docs/guides/install-and-configure.md) covers
the other modes (`--agents`, `--hooks`, `--rules`), the model prompts,
and what happens when a path is already taken.
[Reference](docs/reference/README.md) lists the components and harness support.

## Documentation

| Doc | What's in it |
| --- | --- |
| [Docs index](docs/README.md) | Every docs section, grouped |
| [Install and configure](docs/guides/install-and-configure.md) | Installer modes, uninstall, aliases, and per-harness behavior |
| [Local SQLite code-graph setup](docs/guides/local-codegraph-setup.md) | One-command zero-Docker SQLite index, git hooks, and stdio MCP snippet |
| [Pin a product repo](docs/guides/pin-a-product-repo.md) | Pinning a kit version and upgrading a repo overlay |
| [Reference](docs/reference/README.md) | Kit components and how support differs per harness |
| [Architecture](docs/architecture/README.md) | How skills, roles, hooks, and rules fit together |
| [Hooks](hooks/README.md) | Every hook, its trigger, and the manual wiring blocks |
| [Rules](rules/README.md) | The path-scoped rules contract and its lint |
| [Vendored process docs](docs/eshu/README.md) | Process docs the skills link to: ownership and sync rules |
| [Skill registry](skills/registry.md) | The rename and layer map, plus the portability tests for `skills/core/` |
| [Repo overlay template](templates/repo-overlay/README.md) | The pin and pointer files a product repo copies in |
| [Changelog](CHANGELOG.md) | Release notes for `v0.3.1`, `v0.3.0`, and `v0.2.0` |
| [Contributing](CONTRIBUTING.md) | CI lanes and what proof a change needs |
| [Security policy](SECURITY.md) | Private vulnerability reporting and response SLAs |
| [Third-party notices](NOTICE) | Attribution for MIT-licensed adaptations and dependencies |

## Related repos

Product repos under `eshu-hq` use this kit through their overlay pin.
[Eshu core](https://github.com/eshu-hq/eshu) is where most
`skills/eshu/` procedures apply, and it's still the source for the
`docs/eshu/` rows that mirror it (the kit owns the rest; see
[docs/eshu/README.md](docs/eshu/README.md)). See the
[Repository Map](https://github.com/eshu-hq/eshu/blob/main/REPOSITORIES.md) for every repo in the org.

## Development

CI runs only the lanes a PR can affect, and `ci-complete` is the one
required check. You can run the lanes locally first with the commands in
[CONTRIBUTING.md](CONTRIBUTING.md), things like
`bash scripts/run-tests.sh` and `bash scripts/check-md-links.sh`.

## Contributing, security, and license

See [CONTRIBUTING.md](CONTRIBUTING.md) for lanes and proof expectations, and
[CHANGELOG.md](CHANGELOG.md) for release history. The license is MIT; see
[LICENSE](LICENSE) and [NOTICE](NOTICE) for third-party attributions. Report
security problems privately through this repository's Security tab or via
[GitHub Private Vulnerability Reporting](https://github.com/eshu-hq/eshu/security/advisories/new);
see [SECURITY.md](SECURITY.md) for response SLAs and coordinated disclosure
guidelines. Do not open a public issue for a vulnerability.
