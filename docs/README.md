# eshu-agent-kit docs

Shared skills, subagent roles, hooks, and rules for coding agents in eshu-hq
repos, installed by version instead of copy-pasted per repo.

## Guides and reference

| Doc | What's in it |
| --- | --- |
| [Install and configure](guides/install-and-configure.md) | Installer modes, uninstall, aliases, and per-harness behavior |
| [Local SQLite code-graph setup](guides/local-codegraph-setup.md) | One-command zero-Docker SQLite index, git hooks, and stdio MCP snippet |
| [Pin a product repo](guides/pin-a-product-repo.md) | Pin a kit version and upgrade a repo overlay |
| [Go repo gates](guides/go-repo-gates.md) | Adopt the shared Go lint, depguard, and dead-code baseline |
| [Replay evals](guides/replay-evals.md) | Measure whether a loaded skill changes agent outcomes |
| [Trigger evals](guides/trigger-evals.md) | Measure whether a skill description triggers routing |
| [Reference](reference/README.md) | Components, harness support, generated files, runtime needs |
| [Architecture](architecture/README.md) | How skills, roles, hooks, and rules fit together |
| [ADR-0001: Pin and link, never copy](decisions/ADR-0001-pin-and-link-never-copy.md) | Why product repos pin a kit version instead of vendoring |
| [Contributing](../CONTRIBUTING.md) | CI lanes locally and what proof a change needs |

## Component docs

| Doc | What's in it |
| --- | --- |
| [Vendored process docs](eshu/README.md) | Process docs referenced by Eshu skills and the adapter |
| [Hooks](../hooks/README.md) | Every hook, its trigger, and wiring per harness |
| [Rules](../rules/README.md) | Path-scoped rules contract and lint |
| [Skill registry](../skills/registry.md) | Rename/layer map and `skills/core/` portability tests |
| [Repo overlay template](../templates/repo-overlay/README.md) | Pin and pointer files a product repo copies in |

Back to the [repo README](../README.md).
