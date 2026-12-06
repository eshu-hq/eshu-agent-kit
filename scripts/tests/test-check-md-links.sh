#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Hermetic RED/GREEN tests for scripts/check-md-links.sh:
#   - real repository passes (exit 0)
#   - RED: hardcoded .md:<line> citation in docs/ fails (exit 1)
#   - RED: hardcoded .md:<line> citation in rules/ fails (exit 1)
#   - RED: broken relative link fails (exit 1)
#   - GREEN: URL containing .md:<line> passes (exit 0)
#   - GREEN: clean relative heading link passes (exit 0)
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHECKER="${KIT_DIR}/scripts/check-md-links.sh"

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

init_repo() {
	local dir="$1"
	mkdir -p "${dir}/docs"
	git -C "${dir}" init -q
}

# 1. Real repository passes.
out="$(bash "${CHECKER}" 2>&1)"
code=$?
if [ "${code}" = "0" ] && [[ "${out}" == *"md-links: every relative .md link resolves"* ]]; then
	ok "real repo passes check-md-links.sh"
else
	no "real repo passes check-md-links.sh (exit=${code}: ${out})"
fi

# 2. RED: hardcoded merge-bar.md:125 in docs/README.md fails.
r1="${work}/red-line-cite"
init_repo "${r1}"
printf '# Docs\n\nSee merge-bar.md:125 for details.\n' >"${r1}/docs/README.md"
git -C "${r1}" add docs/README.md
out="$(bash "${CHECKER}" "${r1}" 2>&1)"
code=$?
if [ "${code}" = "1" ] && [[ "${out}" == *"hardcoded .md:<line> citations"* ]]; then
	ok "RED: hardcoded .md:<line> citation in docs/ fails with clear message"
else
	no "RED: hardcoded .md:<line> citation in docs/ fails (exit=${code}: ${out})"
fi

# 3. RED: hardcoded merge-bar.md:125 in rules/docs.md fails.
r1b="${work}/red-line-cite-rules"
init_repo "${r1b}"
mkdir -p "${r1b}/rules"
printf '# Rules\n\nSee merge-bar.md:125 for details.\n' >"${r1b}/rules/docs.md"
git -C "${r1b}" add rules/docs.md
out="$(bash "${CHECKER}" "${r1b}" 2>&1)"
code=$?
if [ "${code}" = "1" ] && [[ "${out}" == *"hardcoded .md:<line> citations"* ]]; then
	ok "RED: hardcoded .md:<line> citation in rules/ fails with clear message"
else
	no "RED: hardcoded .md:<line> citation in rules/ fails (exit=${code}: ${out})"
fi

# 4. RED: broken relative link [x](missing.md) fails.
r2="${work}/red-broken-link"
init_repo "${r2}"
printf '# Docs\n\nSee [x](missing.md).\n' >"${r2}/docs/README.md"
git -C "${r2}" add docs/README.md
out="$(bash "${CHECKER}" "${r2}" 2>&1)"
code=$?
if [ "${code}" = "1" ] && [[ "${out}" == *"dangling relative links"* ]]; then
	ok "RED: broken relative link fails with dangling relative links message"
else
	no "RED: broken relative link fails (exit=${code}: ${out})"
fi

# 5. GREEN: URL containing .md:12 passes.
r3="${work}/green-url"
init_repo "${r3}"
printf '# Docs\n\nReference: https://example.com/a.md:12\n' >"${r3}/docs/README.md"
git -C "${r3}" add docs/README.md
out="$(bash "${CHECKER}" "${r3}" 2>&1)"
code=$?
if [ "${code}" = "0" ]; then
	ok "GREEN: URL containing .md:12 passes"
else
	no "GREEN: URL containing .md:12 passes (exit=${code}: ${out})"
fi

# 6. GREEN: clean heading link [x](other.md#heading) passes.
r4="${work}/green-heading"
init_repo "${r4}"
printf '# Other\n\n## Heading\n' >"${r4}/docs/other.md"
printf '# Docs\n\nSee [x](other.md#heading).\n' >"${r4}/docs/README.md"
git -C "${r4}" add docs/other.md docs/README.md
out="$(bash "${CHECKER}" "${r4}" 2>&1)"
code=$?
if [ "${code}" = "0" ]; then
	ok "GREEN: clean relative heading link passes"
else
	no "GREEN: clean relative heading link passes (exit=${code}: ${out})"
fi

printf '\ncheck-md-links: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
