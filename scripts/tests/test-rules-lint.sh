#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Behavioural mirror for scripts/rules-lint.sh.
#
# Builds synthetic temp roots to prove RED/GREEN behavior for each rule check:
#   - clean synthetic rules/ dir passes (and skips rules/README.md)
#   - missing line-1 frontmatter fails
#   - empty or missing paths: fails (including unrelated YAML lists)
#   - >25 lines fails (while 25 lines passes)
#   - relative markdown link escaping rules/ (`](../`) fails
# Also runs rules-lint.sh against the real repository tree.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LINT="${KIT_DIR}/scripts/rules-lint.sh"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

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

# 1. Clean synthetic rules/ dir passes (and ignores rules/README.md).
clean="${work}/clean"
mkdir -p "${clean}/rules"
cat >"${clean}/rules/README.md" <<'EOF'
# Rules Index (intentionally un-scoped, >25 lines, with ../ link)
See [adapter](../templates/repo-overlay/eshu-adapter.md).
EOF
for i in $(seq 1 30); do
	printf 'index line %d\n' "${i}" >>"${clean}/rules/README.md"
done

cat >"${clean}/rules/block.md" <<'EOF'
---
paths:
  - "go/**/*.go"
---

# Block rule

Load `golang-engineering`.
EOF

cat >"${clean}/rules/flow.md" <<'EOF'
---
paths: ["docs/**/*.md"]
---

# Flow rule

Cite sections by heading, not line number.
EOF

# Boundary case: exactly 25 lines must pass.
{
	printf -- '---\npaths:\n  - "scripts/**/*.sh"\n---\n\n# Boundary\n'
	for i in $(seq 1 19); do
		printf 'line %d\n' "${i}"
	done
} >"${clean}/rules/exact25.md"

out="$(bash "${LINT}" "${clean}" 2>&1)"
code=$?
if [ "${code}" = "0" ] && [[ "${out}" == *"OK rules-lint passed"* ]]; then
	ok "clean synthetic rules/ dir passes (including README skip and 25-line boundary)"
else
	no "clean synthetic rules/ dir passes (exit=${code}: ${out})"
fi

# 2. Missing line-1 frontmatter fails.
nofm="${work}/nofm"
mkdir -p "${nofm}/rules"
printf '# No frontmatter\n\npaths:\n  - "docs/**/*.md"\n' >"${nofm}/rules/bad.md"
out="$(bash "${LINT}" "${nofm}" 2>&1)"
code=$?
if [ "${code}" != "0" ] && [[ "${out}" == *"line 1 must be"* ]]; then
	ok "missing line-1 frontmatter fails with clear reason"
else
	no "missing line-1 frontmatter fails (exit=${code}: ${out})"
fi

# 3. Frontmatter with empty paths: (and unrelated list) fails.
nopaths="${work}/nopaths"
mkdir -p "${nopaths}/rules"
cat >"${nopaths}/rules/empty.md" <<'EOF'
---
paths:
tags:
  - "not-a-path"
---

# Empty paths
EOF
out="$(bash "${LINT}" "${nopaths}" 2>&1)"
code=$?
if [ "${code}" != "0" ] && [[ "${out}" == *'non-empty "paths:" list'* ]]; then
	ok "empty paths: list fails even when another YAML list follows"
else
	no "empty paths: list fails (exit=${code}: ${out})"
fi

# 4. Over 25 lines fails.
over25="${work}/over25"
mkdir -p "${over25}/rules"
{
	printf -- '---\npaths:\n  - "docs/**/*.md"\n---\n\n# Too long\n'
	for i in $(seq 1 20); do
		printf 'extra line %d\n' "${i}"
	done
} >"${over25}/rules/long.md"
out="$(bash "${LINT}" "${over25}" 2>&1)"
code=$?
if [ "${code}" != "0" ] && [[ "${out}" == *"exceeds 25-line cap"* ]]; then
	ok "26-line rule fails with 25-line cap reason"
else
	no "26-line rule fails (exit=${code}: ${out})"
fi

# 5. Relative markdown link escaping rules/ (`](../`) fails.
escape="${work}/escape"
mkdir -p "${escape}/rules"
cat >"${escape}/rules/dangling.md" <<'EOF'
---
paths:
  - "go/**/*.go"
---

# Escaping link

See [Eshu adapter](../templates/repo-overlay/eshu-adapter.md).
EOF
out="$(bash "${LINT}" "${escape}" 2>&1)"
code=$?
if [ "${code}" != "0" ] && [[ "${out}" == *"escapes rules/"* ]]; then
	ok "relative ../ link escaping rules/ fails with clear reason"
else
	no "relative ../ link escaping rules/ fails (exit=${code}: ${out})"
fi

# 6. Real repository passes rules-lint.sh.
out="$(bash "${LINT}" 2>&1)"
code=$?
if [ "${code}" = "0" ] && [[ "${out}" == *"OK rules-lint passed"* ]]; then
	ok "real repo rules/ passes rules-lint.sh"
else
	no "real repo rules/ passes rules-lint.sh (exit=${code}: ${out})"
fi

printf '\nrules-lint mirror: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
