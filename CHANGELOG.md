# Changelog

All notable changes to `eshu-agent-kit` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.1] - 2027-01-02

### Added
- Migrated vulnerability-intelligence collector skills into `skills/eshu/`: `cve-records`, `kev-and-epss`, `nvd-api`, `osv-and-ghsa`, and `source-change` (`#233`).
- Added the `public-hygiene.sh` pre-commit and pre-push guard hook and modernized skills, rules, and hooks for 5-layer polyrepo testing (`#231`).
- Added local SQLite code-graph onboarding script (`scripts/setup-local-codegraph.sh`) and 3-tier MCP routing documentation (`#227`).
- Added `SECURITY.md`, `CHANGELOG.md`, `NOTICE`, `LICENSE` (MIT), `CODEOWNERS`, organization issue templates, and weekly Dependabot config for GitHub Actions (`#222`, `#223`, `#225`, `#232`).

### Changed
- Synced `.claude-plugin/marketplace.json` and `.claude-plugin/plugin.json` descriptions to the exact repository counts: 34 skills (8 portable core, 26 Eshu-specific) and 11 subagent roles.
- Bumped `VERSION`, `package.json`, and `.claude-plugin/plugin.json` to `0.3.1`, and updated versioned install examples in `README.md` and `docs/guides/install-and-configure.md`.
- Upgraded `README.md` with an explicit Trust Box, Portable Core vs. Eshu-internal harness breakdown, and links to local `SECURITY.md`, `CHANGELOG.md`, and `NOTICE`.
- Humanized PR templates and enforced PR title shape checks in `publish` (`#234`).
- Scrubbed tracker references and test PII, resolved fill-in placeholders, distilled telemetry rules, and modernized telemetry/doc skills for multi-repo layouts (`#228`, `#230`, `#232`).

### Fixed
- Preserved rename detection and carried escape-hatch lines in `proof-gate.sh` (`#224`).

### Dependencies
- Bumped GitHub Actions group dependencies (`#226`).

## [0.3.0] - 2026-12-20

### Added
- Added owner push-order minting and scheduled-prompt guard hooks (`owner-order-mint.sh`, `scheduled-prompt-guard.sh`) with harness-scoped boundaries and Antigravity/Muse parity (`#214`, `#215`).
- Added the shared Go Layer 1-2 repo gates preset under `templates/go-repo-gates/` (`#197`).
- Added sandboxed execution-graded evals for Go and storage skills (`#196`) and N-condition orphan-commit ablation with cross-family judging (`#186`).
- Expanded the enforcement ladder in `papercut` and `correct` to 7 layers with push-down triage (`#195`).
- Added interactive harness model discovery and selection during global agent installs (`#202`).
- Added `pr-performance-evidence` verification in `proof-gate.sh`, honest `not_run` proof rows with reasons (`#208`), deletion contract and PG18 guardrails (`#212`), and the Go patch toolchain bump playbook in `security-scan-gates` (`#220`).

### Changed
- Enforced `sleep >=60s` deny, compaction tool-discipline, leaf tool-discipline, governed-skill pre-load, and tighter skill triggers (`#217`, `#218`).
- Required mixed-NULL reader proofs for deferred migrations (`#213`).

### Fixed
- Hid repo-installed kit files in `.git/info/exclude` with ownership-safe uninstall instead of editing tracked `.gitignore` files (`#211`).
- Hardened `proof-gate.sh` DSN skip guard, LF-only parsing, trusted-ref delegation (`#210`), and CTE `AS` clause detection for single-word `removed-sql-refs` (`#216`).
- Fixed Antigravity `--gemini-dir` stand-down check (`#214`) and `from-papercut` `--skill` selection before L7 skip count (`#200`).
- Untracked committed Python bytecode cache files and ignored them (`#209`).

## [0.2.0] - 2026-11-28

### Added
- Added versioned runtime staging (`~/.local/share/eshu-agent-kit/versions/<tag>/`), `--doctor` health checks, the `npx` entrypoint (`bin/eshu-agent-kit.mjs`), git author push guard, and the `v0.2.0` release workflow (`#161`).
- Added portable core skills (`skills/core/`) and extracted standalone `debrief` to `linuxdynasty/debrief`.
- Added the portable PR watcher (`scripts/watch-pr.sh`), cross-harness watch hooks, cold cross-family reviewer support, and unanswered P0/P1 thread push blocking.

### Fixed
- Replaced agent symlinks atomically during install to prevent 0-byte truncation (`#160`).
- Exempted `papercut` from `skill-nudge.sh` (`#159`) and routed PR proof to the PR body while allowing issue-comment `DEFER` URLs (`#158`).
- Hardened `watch-pr.sh` stderr/JSON separation, command classification, flag parsing, and recurrence alerts.

[0.3.1]: https://github.com/eshu-hq/eshu-agent-kit/releases
[0.3.0]: https://github.com/eshu-hq/eshu-agent-kit/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/eshu-hq/eshu-agent-kit/releases/tag/v0.2.0
