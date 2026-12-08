#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Verifies the versioned Go Layer 1-2 gate template:
#   - templates/go-repo-gates/.golangci.yml parses as YAML, uses the
#     golangci-lint v2 schema, and enables the documented linter set
#   - every template shell script passes bash -n (and shellcheck when installed)
#   - hermetic RED/GREEN probes fail on broken YAML and pass on the template
#   - a real golangci-lint binary loads the starter config on a probe module
#     (skipped when golangci-lint or go is absent, mirroring shellcheck)
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GATES_DIR="${KIT_DIR}/templates/go-repo-gates"
CONFIG="${GATES_DIR}/.golangci.yml"

passed=0
failed=0
ok() {
	printf 'ok - %s\n' "$1"
	passed=$((passed + 1))
}
no() {
	printf 'not ok - %s\n' "$1"
	failed=$((failed + 1))
}

# 1. Template directory and documented members exist.
if [ -d "${GATES_DIR}" ]; then
	ok "templates/go-repo-gates exists"
else
	no "templates/go-repo-gates exists (missing ${GATES_DIR})"
fi

for member in ".golangci.yml" "scripts/verify-go-deadcode.sh" "pre-push.sh" "README.md"; do
	if [ -f "${GATES_DIR}/${member}" ]; then
		ok "template ships ${member}"
	else
		no "template ships ${member} (missing ${GATES_DIR}/${member})"
	fi
done

# 2. Starter config parses as YAML with the golangci-lint v2 schema.
out="$(
	python3 - "${CONFIG}" <<'EOF' 2>&1
import sys
import yaml
path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    cfg = yaml.safe_load(fh)
assert isinstance(cfg, dict), "top level must be a mapping"
assert str(cfg.get("version")) == "2", "version must be \"2\" (golangci-lint v2 schema)"
linters = cfg.get("linters", {})
assert linters.get("default") == "none", "linters.default must be none (explicit opt-in)"
enabled = linters.get("enable", [])
assert isinstance(enabled, list) and enabled, "linters.enable must be a non-empty list"
print("yaml-ok:" + ",".join(sorted(enabled)))
EOF
)"
code=$?
if [ "${code}" = "0" ]; then
	ok "starter .golangci.yml parses as YAML with v2 schema"
else
	no "starter .golangci.yml parses as YAML with v2 schema (${out})"
fi

# 3. Enabled linters match the documented set.
expected="depguard errcheck exhaustive govet nolintlint staticcheck unused wrapcheck"
enabled="$(python3 -c 'import sys,yaml; print(" ".join(sorted(yaml.safe_load(open(sys.argv[1]))["linters"]["enable"])))' "${CONFIG}" 2>/dev/null || true)"
if [ "${enabled}" = "${expected}" ]; then
	ok "enabled linters match the documented set"
else
	no "enabled linters match the documented set (got: ${enabled}; want: ${expected})"
fi

# 4. The guide documents the same linter set.
missing=0
for linter in depguard errcheck exhaustive govet nolintlint staticcheck unused wrapcheck; do
	if ! rg -q --fixed-strings "${linter}" "${KIT_DIR}/docs/guides/go-repo-gates.md" 2>/dev/null; then
		missing=1
		no "guide documents linter ${linter}"
	fi
done
if [ "${missing}" = "0" ]; then
	ok "guide documents the full linter set"
fi

# 5. Every template shell script passes bash -n.
sh_files="$(find "${GATES_DIR}" -name '*.sh' -type f 2>/dev/null || true)"
if [ -z "${sh_files}" ]; then
	no "template shell scripts pass bash -n (no *.sh files found)"
else
	bad=0
	while IFS= read -r f; do
		if ! bash -n "${f}" 2>&1; then
			bad=1
			no "bash -n passes: ${f}"
		fi
	done <<<"${sh_files}"
	if [ "${bad}" = "0" ]; then
		ok "template shell scripts pass bash -n"
	fi
fi

# 6. Template shell scripts pass shellcheck when it is installed.
if [ -z "${sh_files}" ]; then
	printf 'skip - no template shell scripts to shellcheck\n'
elif command -v shellcheck >/dev/null 2>&1; then
	# shellcheck disable=SC2086
	if shellcheck --severity=error ${sh_files} >/dev/null 2>&1; then
		ok "shellcheck --severity=error passes on template scripts"
	else
		no "shellcheck --severity=error passes on template scripts"
	fi
else
	printf 'skip - shellcheck not installed on PATH\n'
fi

# 7. RED: broken YAML fails the parse probe.
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
printf 'linters: [unclosed\n' >"${work}/broken.yml"
if python3 -c 'import sys,yaml; yaml.safe_load(open(sys.argv[1]))' "${work}/broken.yml" >/dev/null 2>&1; then
	no "RED: broken YAML fails the parse probe"
else
	ok "RED: broken YAML fails the parse probe"
fi

# 8. Starter config loads in a real golangci-lint binary when installed.
if command -v golangci-lint >/dev/null 2>&1 && command -v go >/dev/null 2>&1; then
	probe="$(mktemp -d)"
	sed 's|MODULE|example.com/probe|g' "${CONFIG}" >"${probe}/.golangci.yml"
	(
		cd "${probe}" &&
			go mod init example.com/probe >/dev/null 2>&1 &&
			printf 'package main\n\nfunc main() {}\n' >main.go &&
			golangci-lint run ./... >/dev/null 2>&1
	)
	code=$?
	rm -rf "${probe}"
	if [ "${code}" = "0" ]; then
		ok "golangci-lint run loads the starter config on a probe module"
	else
		no "golangci-lint run loads the starter config on a probe module (exit ${code})"
	fi
	probe_test="$(mktemp -d)"
	sed 's|MODULE|example.com/probe|g' "${CONFIG}" >"${probe_test}/.golangci.yml"
	(
		cd "${probe_test}" &&
			go mod init example.com/probe >/dev/null 2>&1 &&
			printf 'package main\n\nfunc main() {}\n' >main.go &&
			cat >exhaustive_test.go <<'GOEOF'
package main

import "testing"

type Direction string

const (
	North Direction = "north"
	South Direction = "south"
)

func describe(d Direction) int {
	switch d {
	case North:
		return 1
	}
	return 0
}

func TestDescribe(t *testing.T) {
	if describe(North) != 1 {
		t.Fail()
	}
}
GOEOF
		golangci-lint run ./... >/dev/null 2>&1
	)
	code=$?
	rm -rf "${probe_test}"
	if [ "${code}" = "0" ]; then
		ok "golangci-lint run stays green on an exhaustive violation in _test.go (excluded)"
	else
		no "golangci-lint run stays green on an exhaustive violation in _test.go (excluded) (exit ${code})"
	fi
	probe_nontest="$(mktemp -d)"
	sed 's|MODULE|example.com/probe|g' "${CONFIG}" >"${probe_nontest}/.golangci.yml"
	(
		cd "${probe_nontest}" &&
			go mod init example.com/probe >/dev/null 2>&1 &&
			printf 'package main\n\nfunc main() {}\n' >main.go &&
			cat >exhaustive_bad.go <<'GOEOF'
package main

type Direction string

const (
	North Direction = "north"
	South Direction = "south"
)

func describe(d Direction) int {
	switch d {
	case North:
		return 1
	}
	return 0
}

var _ = describe
GOEOF
		golangci-lint run ./... >/dev/null 2>&1
	)
	code=$?
	rm -rf "${probe_nontest}"
	if [ "${code}" != "0" ]; then
		ok "golangci-lint run flags the same exhaustive violation in a non-test .go file"
	else
		no "golangci-lint run flags the same exhaustive violation in a non-test .go file (exit ${code})"
	fi
else
	printf 'skip - golangci-lint or go not installed on PATH\n'
fi

# 9. Exclusion path pins test-file semantics (hermetic, no binary needed).
excl_out="$(
	python3 - "${CONFIG}" <<'EOF' 2>&1
import re
import sys
import yaml
path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    cfg = yaml.safe_load(fh)
rules = cfg.get("linters", {}).get("exclusions", {}).get("rules", [])
assert isinstance(rules, list) and rules, "exclusions.rules must be a non-empty list"
paths = [
    r.get("path")
    for r in rules
    if isinstance(r, dict)
    and "wrapcheck" in (r.get("linters") or [])
    and "exhaustive" in (r.get("linters") or [])
]
assert paths, "exclusions.rules must pin a path for wrapcheck+exhaustive"
for p in paths:
    rx = re.compile(p)
    assert rx.search("a/b/x_test.go"), "exclusion path %r must match a/b/x_test.go" % p
    assert not rx.search("a/b/x.go"), "exclusion path %r must not match a/b/x.go" % p
print("exclusion-ok:" + ",".join(paths))
EOF
)"
code=$?
if [ "${code}" = "0" ]; then
	ok "exclusion path pins _test.go semantics (${excl_out})"
else
	no "exclusion path pins _test.go semantics (${excl_out})"
fi

# 10. Deadcode install strings stay pinned to a single expected version.
deadcode_expected="v0.53.0"
deadcode_files=(
	"${KIT_DIR}/docs/guides/go-repo-gates.md"
	"${GATES_DIR}/pre-push.sh"
	"${GATES_DIR}/scripts/verify-go-deadcode.sh"
)
deadcode_bad=""
if rg -q 'deadcode@latest' "${deadcode_files[@]}" 2>/dev/null; then
	deadcode_bad="deadcode@latest found (must stay pinned to ${deadcode_expected})"
else
	deadcode_versions="$(rg -o --no-filename 'deadcode@[A-Za-z0-9._-]+' "${deadcode_files[@]}" 2>/dev/null || true)"
	if [ -z "${deadcode_versions}" ]; then
		deadcode_bad="no deadcode@ install string found (want deadcode@${deadcode_expected})"
	else
		while IFS= read -r token; do
			[ -z "${token}" ] && continue
			ver="${token#deadcode@}"
			if [ "${ver}" != "${deadcode_expected}" ]; then
				deadcode_bad="unpinned ${token} (want deadcode@${deadcode_expected})"
				break
			fi
		done <<<"${deadcode_versions}"
	fi
fi
if [ -z "${deadcode_bad}" ]; then
	ok "deadcode install strings stay pinned to ${deadcode_expected}"
else
	no "deadcode install strings stay pinned to ${deadcode_expected} (${deadcode_bad})"
fi

printf '\ngo-repo-gates-template: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
