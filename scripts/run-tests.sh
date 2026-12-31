#!/usr/bin/env bash
# scripts/run-tests.sh
#
# Execute the self-hosted suites end to end. This is the body the CI
# shell-tests lane runs; run it locally the same way before pushing.
#
# Usage: bash scripts/run-tests.sh
# Exit 0 when every suite passes, 1 naming each failing suite otherwise.
#
# Suite layout: scripts/tests/ and hooks/tests/ hold standalone suites, plus
# three sourced helper files (hooks/tests/test-goal-continue-hook-cases.sh,
# -budget-cases.sh, and test-goal-targets-sidecar-cases.sh) that parent suites
# source. Helpers are not standalone suites, so this runner enumerates suites
# explicitly instead of globbing test-*.sh; a new standalone suite must be added
# here (enforced by scripts/tests/test-suite-registration.sh). Skipped cases
# inside a suite must cite an open issue; a skipped suite must do the same.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

suites=(
	scripts/tests/test-suite-registration.sh
	scripts/tests/test-file-line-cap.sh
	scripts/tests/test-shell-hygiene.sh
	scripts/tests/test-registry-sync.sh
	scripts/tests/test-kit-content-parity.sh
	scripts/tests/test-claude-rules-lint.sh
	scripts/tests/test-rules-lint.sh
	scripts/tests/test-check-md-links.sh
	scripts/tests/test-go-repo-gates-template.sh
	scripts/tests/test-skill-lint.sh
	scripts/tests/test-skill-lint-links.sh
	scripts/tests/test-core-portable.sh
	scripts/tests/test-show-me-your-work-log.sh
	scripts/tests/test-global-install.sh
	scripts/tests/test-global-harness-selection.sh
	scripts/tests/test-global-muse-hooks.sh
	scripts/tests/test-global-agy-hooks.sh
	scripts/tests/test-agy-hooks.sh
	scripts/tests/test-agy-compact-and-gemini-dir.sh
	scripts/tests/test-harness-continuity-waves.sh
	scripts/tests/test-agy-skill-submodule-paths.sh
	scripts/tests/test-agy-agent-tools.sh
	scripts/tests/test-codex-hooks.sh
	scripts/tests/test-global-claude-hooks.sh
	scripts/tests/test-global-opencode-hooks.sh
	scripts/tests/test-repo-install.sh
	scripts/tests/test-install-clean-tree.sh
	scripts/tests/test-install-clean-tree-r4.sh
	scripts/tests/test-repo-alias-install.sh
	scripts/tests/test-install-prune.sh
	scripts/tests/test-install-ux.sh
	scripts/tests/test-install-models.sh
	scripts/tests/test-install-uninstall.sh
	scripts/tests/test-versioned-install.sh
	scripts/tests/test-papercut-cli.sh
	scripts/tests/test-file-papercut-layers.sh
	scripts/tests/test-replay-eval.sh
	scripts/tests/test-replay-exec-eval.sh
	scripts/tests/test-replay-codex-opencode.sh
	scripts/tests/test-replay-ablate.sh
	scripts/tests/test-trigger-eval.sh
	scripts/tests/test-code-mode-scripts.sh
	scripts/tests/test-code-mode-wave3.sh
	scripts/tests/test-reviewd-parity-preflight.sh
	scripts/tests/test-replay-history.sh
	scripts/tests/test-eval-suites.sh
	scripts/tests/test-eval-flywheel.sh
	scripts/tests/test-watch-pr.sh
	scripts/tests/test-cross-review.sh
	scripts/tests/test-setup-local-codegraph.sh
	scripts/tests/test-polyrepo-hygiene.sh
	hooks/tests/test-doc-staleness-hook.sh
	hooks/tests/test-goal-refresh-nudge-cases.sh
	hooks/tests/test-goal-continue-hook.sh
	hooks/tests/test-goal-issues-defer-url.sh
	hooks/tests/test-goal-targets.sh
	hooks/tests/test-command-deny.sh
	hooks/tests/test-command-deny-evasion.sh
	hooks/tests/test-command-deny-prefilter.sh
	hooks/tests/test-owner-order-grammar.sh
	hooks/tests/test-owner-order-guards.sh
	hooks/tests/test-owner-order-tokens.sh
	hooks/tests/test-scheduled-prompt-guard.sh
	hooks/tests/test-worktree-edit-guard.sh
	hooks/tests/test-guard-live-gate.sh
	hooks/tests/test-issue-shape-guard.sh
	hooks/tests/test-proof-gate.sh
	hooks/tests/test-proof-gate-perf-evidence.sh
	hooks/tests/test-public-hygiene.sh
	hooks/tests/test-muse-wrappers.sh
	hooks/tests/test-pr-watch-hooks.sh
	hooks/tests/test-skill-nudge-docs.sh
	hooks/tests/test-skill-nudge-bash.sh
	hooks/tests/test-skill-nudge-bash-forms.sh
	hooks/tests/test-skill-nudge-interp.sh
	hooks/tests/test-skill-nudge-trust.sh
	hooks/tests/test-stop-failure.sh
	skills/eshu/publish/scripts/test-check-shape.sh
)

failed=()
for suite in "${suites[@]}"; do
	printf '=== %s ===\n' "${suite}"
	if bash "${KIT_DIR}/${suite}"; then
		printf 'PASS %s\n' "${suite}"
	else
		printf 'FAIL %s\n' "${suite}" >&2
		failed+=("${suite}")
	fi
done

if [ "${#failed[@]}" -gt 0 ]; then
	printf 'FAIL run-tests: %s\n' "${failed[*]}" >&2
	exit 1
fi
printf 'PASS run-tests: %s suites green\n' "${#suites[@]}"
