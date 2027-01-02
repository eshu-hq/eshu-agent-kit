# Contributing

Every change proves itself before merge. CI runs only the lanes a PR can affect
(see [`.github/workflows/ci.yml`](https://github.com/eshu-hq/eshu-agent-kit/blob/main/.github/workflows/ci.yml) for the path
filters; changes to `agents/agent-roles.py`, `agents/roles.json`, or
`.agy/agents/**` trigger `shell`, `shell-tests`, and `docs`); `ci-complete` is
the single required check. Tag pushes (`refs/tags/v*`) also run `release-check`,
which verifies that the tag matches `VERSION`, `package.json`, and
`.claude-plugin/plugin.json`. A weekly schedule re-runs the docs link check and
opens or updates an issue on failure.

## Run the lanes locally

```sh
# shell lane: errors fail, warnings stay visible
shellcheck --severity=error $(git ls-files '*.sh')
shfmt --diff $(git ls-files '*.sh')
awk -v cap=500 'FNR>cap{print FILENAME":"FNR}' $(git ls-files '*.sh')

# shell-tests lane: all self-hosted suites end to end (including agent-role checks)
bash scripts/run-tests.sh

# docs lane: staleness drift, links, lints, roles, 500-line cap, registry sync, attribution
bash scripts/check-docs-stale.sh --all && test ! -s .eshu-doc-state/stale.jsonl
bash scripts/check-md-links.sh
bash scripts/layer-lint.sh
bash scripts/skill-lint.sh
python3 agents/agent-roles.py check
bash scripts/rules-lint.sh
bash scripts/tests/test-file-line-cap.sh
bash scripts/tests/test-registry-sync.sh
bash scripts/tests/test-shell-hygiene.sh --attribution-only
```

## Ground rules

- New standalone test suites go in `scripts/tests/` or `hooks/tests/` and must
  be listed in `scripts/run-tests.sh`. A skipped test cites an open issue.
- Fix findings in the change that owns the check rather than silently excluding
  them. The 500-line cap is hard across `.sh`, `.md`, and `.py` files with no
  allowlist; split files before crossing it.
- Keep Eshu coupling out of `core/` (enforced by `scripts/layer-lint.sh`), and
  omit AI attribution from commits, PRs, and docs.
