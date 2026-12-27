# eshu-agent-kit

Status: v0.3.0, the pinned release in [VERSION](VERSION). Releases are
SemVer git tags with verified tarballs, and a repo records the tag it uses in one pin file.

This is one shared kit of skills, subagent roles, hooks, and rules for
every coding agent that works in eshu-hq repos. You install it by
version instead of copy-pasting it into each repo. A few terms, before
they show up below: a skill is a written procedure an agent loads for a
kind of task. A hook is a small script the agent tool (the harness, such
as Claude Code or Codex) runs on its own at set moments, like before an
edit. A subagent role is a named helper-agent definition with its own
instructions and model.

```mermaid
flowchart LR
    KIT["eshu-agent-kit (this repo)<br/>skills · roles · hooks · rules"] -->|"install.sh or plugin,<br/>at a pinned version"| H["Agent harness on a machine<br/>Claude Code · Codex · OpenCode · Muse · Cursor · Antigravity"]
    H --> A["Agent working in an<br/>eshu-hq product repo"]
    R["Product repo overlay:<br/>.agent-kit-version + AGENTS.md pointers"] -.->|"says which kit<br/>version to install"| H
```

This repo is the single source of shared agent material, and the
installer (or the Claude Code plugin) links it into whichever harness
you run, at the version your repo pins. The kit runs no service and
stores no Eshu data.

## When it fits, and when it doesn't

Use the kit when an agent works in an eshu-hq repo and should follow the
shared procedures: driving an issue to a merged PR, reviewing code to the
shared bar, keeping long sessions resumable, and living with
hook-enforced guardrails.

Don't copy kit files into a product repo, and don't treat the
`skills/eshu/` procedures as generic advice for unrelated codebases.
They cite Eshu surfaces by design. Pin a version, run the installer,
and that's the whole integration.

## Shortest path in

On Claude Code, install it as a versioned marketplace plugin. That gets
you the skills plus automatic hook registration:

```sh
claude plugin marketplace add eshu-hq/eshu-agent-kit
claude plugin install eshu-agent-kit@eshu-agent-kit
```

On any harness, install a versioned copy without managing a local clone (stages `~/.local/share/eshu-agent-kit/versions/<tag>/` and auto-detects installed harnesses):

```sh
# Universal curl installer (bash + python3)
curl -fsSL https://raw.githubusercontent.com/eshu-hq/eshu-agent-kit/main/install.sh | bash -s -- --global

# Universal npx installer (Node >= 18, pinned by SemVer tag)
npx -y github:eshu-hq/eshu-agent-kit#v0.3.0 --global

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
| [Vendored process docs](docs/eshu/README.md) | The process docs the skills link to: some kit-owned, some kit-authored or extracts, the rest mirrored from Eshu, with their sync rule |
| [Skill registry](skills/registry.md) | The rename and layer map, plus the portability tests a skill passes before it can move to `skills/core/` |
| [Repo overlay template](templates/repo-overlay/README.md) | The pin and pointer files a product repo copies in |
| [Contributing](CONTRIBUTING.md) | CI lanes and what proof a change needs |

## Related repos

Product repos under `eshu-hq` use this kit through their overlay pin.
[Eshu core](https://github.com/eshu-hq/eshu) is where most
`skills/eshu/` procedures apply, and it's still the source for the
`docs/eshu/` rows that mirror it (the kit owns the rest; see
[docs/eshu/README.md](docs/eshu/README.md)). See the 31-repo
[Repository Map](https://github.com/eshu-hq/eshu/blob/main/REPOSITORIES.md) for every repo in the org.

## Development

CI runs only the lanes a PR can affect, and `ci-complete` is the one
required check. You can run the lanes locally first with the commands in
[CONTRIBUTING.md](CONTRIBUTING.md), things like
`bash scripts/run-tests.sh` and `bash scripts/check-md-links.sh`.

## Contributing, security, and license

See [CONTRIBUTING.md](CONTRIBUTING.md) for lanes and proof expectations.
The license is MIT; see [LICENSE](LICENSE). Report security problems privately through [GitHub Private Vulnerability Reporting](https://github.com/eshu-hq/eshu/security/advisories/new); see the [organization security policy](https://github.com/eshu-hq/eshu/blob/main/SECURITY.md). Do not open a public issue for a vulnerability.
