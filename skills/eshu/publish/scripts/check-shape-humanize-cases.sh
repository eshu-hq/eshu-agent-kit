#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Sourced by test-check-shape.sh: tests for PR --title checks, identifier
# density, bloated At-a-glance cells, and trailing-colon evidence headings.

run_title() { # run_title <title> [file]
	local title="$1" file="${2:-}" out rc
	set +e
	if [ -n "${file}" ]; then
		out="$(bash "${checker}" --pr --title "${title}" "${file}" 2>&1)"
	else
		out="$(bash "${checker}" --pr --title "${title}" 2>&1)"
	fi
	rc=$?
	set -e
	printf '%s\n%s' "${out}" "${rc}"
}

expect_title() { # expect_title <name> <want-rc> <want-text> <title> [file]
	local name="$1" want_rc="$2" want_text="$3" title="$4" file="${5:-}" res rc out
	res="$(run_title "${title}" "${file}")"
	rc="${res##*$'\n'}"
	out="${res%$'\n'*}"
	if [ "${rc}" -ne "${want_rc}" ]; then
		echo "FAIL ${name}: exit ${rc}, want ${want_rc}"
		echo "${out}" | sed 's/^/    /'
		fail=$((fail + 1))
		return
	fi
	if [ -n "${want_text}" ] && ! printf '%s' "${out}" | rg -q -F -- "${want_text}"; then
		echo "FAIL ${name}: output lacks '${want_text}'"
		echo "${out}" | sed 's/^/    /'
		fail=$((fail + 1))
		return
	fi
	echo "ok   ${name}"
	pass=$((pass + 1))
}

expect_title_not() { # expect_title_not <name> <want-rc> <bad-text> <title> [file]
	local name="$1" want_rc="$2" bad_text="$3" title="$4" file="${5:-}" res rc out
	res="$(run_title "${title}" "${file}")"
	rc="${res##*$'\n'}"
	out="${res%$'\n'*}"
	if [ "${rc}" -ne "${want_rc}" ] || printf '%s' "${out}" | rg -q -F -- "${bad_text}"; then
		echo "FAIL ${name}: exit ${rc} (want ${want_rc}), or output has '${bad_text}'"
		echo "${out}" | sed 's/^/    /'
		fail=$((fail + 1))
		return
	fi
	echo "ok   ${name}"
	pass=$((pass + 1))
}

# --- Title checks (with body and title-only mode).
expect_title "title: bare ticket fails with body" 1 "FAIL title" "fix #123" "${good}"
expect_title "title: scoped bare ticket fails title-only" 1 "FAIL title" "fix(poller): #123"
expect_title "title: private identifier fails title-only" 1 "FAIL private-identifier" "fix(deploy): update ops""-qa host"
expect_title "title: empty title fails" 1 "FAIL title" "   "
expect_title "title: over 80 chars warns" 0 "WARN title" "feat(engine): add an extremely long compound title that lists three separate subsystems and internal flags" "${good}"
expect_title "title: >1 backticked identifier warns" 0 "WARN title" 'fix(review): update `ActivateResolutionGeneration` and `ReplaceRepoDependency`' "${good}"
expect_title "title: >=2 long internal symbols warns" 0 "WARN title" "fix(review): call ActivateResolutionGeneration after RetractOrphanedCrossRepo" "${good}"
expect_title_not "title: crisp human title is quiet" 0 "WARN title" "fix(relationship): activate retracted generations so stale edges delete" "${good}"
expect_title_not "title: short title-only passes" 0 "FAIL" "fix(poller): cancel superseded reviews on repush"

# --- Readability warnings in PR body.
printf 'Calls `foo`, `bar`, `baz`, and `qux` on every tick.\n' | with dense-prose
expect "density: >3 backticked identifiers in one prose sentence warns" 0 "WARN density" pr "${tmp}/dense-prose.md"
printf 'Calls `foo`, `bar`, and `baz` on every tick.\n' | with ok-prose
expect_not "density: 3 backticked identifiers in one sentence is quiet" 0 "WARN density" pr "${tmp}/ok-prose.md"
printf '<details>\n<summary>Details</summary>\n\nCalls `foo`, `bar`, `baz`, and `qux`.\n\n</details>\n' | with dense-details
expect_not "density: >3 backticks inside <details> is quiet" 0 "WARN density" pr "${tmp}/dense-details.md"

cat >"${tmp}/bloated-glance.md" <<'EOF'
Refs #42.

**Fix duplicate active generation in the projector write-gate live test.**

| At a glance | |
|---|---|
| Broken | The active-reprojection subtest of the projector write-gate live test failed on PostgreSQL 18.6 with a duplicate key violation because the helper already seeded an active generation for the same scope and never superseded it before inserting a second active generation. |
| Fix | Supersede the baseline generation first. |

**NOT_CHECKED:** hosted CI.
EOF
expect "glance-cell: >180 byte At a glance cell warns" 0 "WARN glance-cell" pr "${tmp}/bloated-glance.md"
expect_not "glance-cell: pr-good stays quiet" 0 "WARN glance-cell" pr "${good}"

printf '## Performance Evidence:\n\n- 3.9 ms\n' | with colon-heading
expect "heading: trailing-colon evidence heading warns" 0 "WARN heading" pr "${tmp}/colon-heading.md"
expect_not "heading: pr-good stays quiet" 0 "WARN heading" pr "${good}"
