#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Hermetic tests for skills/core/show-me-your-work/scripts/log.sh.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOG_SH="${KIT_DIR}/skills/core/show-me-your-work/scripts/log.sh"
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

# 1. Bad argument count exits 1 with usage on stderr.
if ! err="$(bash "${LOG_SH}" only two args 2>&1)" && grep -q '^usage: log.sh' <<<"${err}"; then
	ok "bad argument count exits 1 with usage"
else
	no "bad argument count exits 1 with usage"
fi

# 2. Creates parent dirs, writes header once, and appends rows with 6 tab-separated columns.
tsv="${work}/nested/decisions.tsv"
if bash "${LOG_SH}" "${tsv}" start "goal: demo" "kickoff" "sha=abc" "started" &&
	bash "${LOG_SH}" "${tsv}" verify "keep patch" "tests pass" "run.log" "ok" &&
	[ "$(wc -l <"${tsv}" | tr -d ' ')" -eq 3 ] &&
	[ "$(head -n 1 "${tsv}")" = "$(printf 'ts\tphase\tdecision\twhy\tevidence\tresult')" ] &&
	awk -F'\t' 'NF != 6 { exit 1 }' "${tsv}"; then
	ok "creates parent dir, writes single header, and appends valid 6-column rows"
else
	no "creates parent dir, writes single header, and appends valid 6-column rows"
fi

# 3. Strips embedded tabs/newlines and neutralizes formula injection prefixes (=, +, -, @).
tsv2="${work}/sanitize.tsv"
if bash "${LOG_SH}" "${tsv2}" "=CMD()" "+1+1" "-flag" "@SUM(A1)" "$(printf 'line1\tcol\nline2')" &&
	[ "$(wc -l <"${tsv2}" | tr -d ' ')" -eq 2 ] &&
	row="$(tail -n 1 "${tsv2}")" &&
	awk -F'\t' '
		NF != 6 { exit 1 }
		$2 != "'\''=CMD()" { exit 1 }
		$3 != "'\''+1+1" { exit 1 }
		$4 != "'\''-flag" { exit 1 }
		$5 != "'\''@SUM(A1)" { exit 1 }
		$6 != "line1 col line2" { exit 1 }
	' <<<"${row}"; then
	ok "sanitizes tabs/newlines and neutralizes spreadsheet formula prefixes"
else
	no "sanitizes tabs/newlines and neutralizes spreadsheet formula prefixes"
fi

# 4. Appending constraint / DERIVED: rows keeps 6 columns and formula-safe evidence.
tsv3="${work}/constraints.tsv"
if bash "${LOG_SH}" "${tsv3}" start "goal: constraints" "kickoff" "sha=123" "started" &&
	bash "${LOG_SH}" "${tsv3}" constraint "DERIVED: avoid flag drift" "breaks CLI" "-strict-mode" "active" &&
	bash "${LOG_SH}" "${tsv3}" constraint "DERIVED: escape formulas" "sheet safety" "=ERR(1)" "active" &&
	[ "$(wc -l <"${tsv3}" | tr -d ' ')" -eq 4 ] &&
	awk -F'\t' 'NF != 6 { exit 1 }' "${tsv3}" &&
	awk -F'\t' '
		NR == 3 && $2 == "constraint" && $3 == "DERIVED: avoid flag drift" && $5 == "'\''-strict-mode" && $6 == "active" { ok1 = 1 }
		NR == 4 && $2 == "constraint" && $3 == "DERIVED: escape formulas" && $5 == "'\''=ERR(1)" && $6 == "active" { ok2 = 1 }
		END { exit !(ok1 && ok2) }
	' "${tsv3}"; then
	ok "appends constraint DERIVED rows with 6 columns and formula-safe evidence"
else
	no "appends constraint DERIVED rows with 6 columns and formula-safe evidence"
fi

# 5. --constraints prints active DERIVED rows (<decision>\t<evidence>) in first-seen order
#    and ignores non-constraint rows and constraint rows without the DERIVED: prefix.
if bash "${LOG_SH}" "${tsv3}" verify "DERIVED: not a constraint phase" "ignored" "verify.log" "ok" &&
	bash "${LOG_SH}" "${tsv3}" constraint "note: lacks DERIVED prefix" "ignored" "note.txt" "active" &&
	bash "${LOG_SH}" "${tsv3}" constraint "DERIVED: avoid flag drift" "updated evidence" "cmd: lint --strict" "active" &&
	out="$(bash "${LOG_SH}" --constraints "${tsv3}")" &&
	expected="$(printf 'DERIVED: avoid flag drift\tcmd: lint --strict\nDERIVED: escape formulas\t'\''=ERR(1)')" &&
	[ "${out}" = "${expected}" ]; then
	ok "--constraints prints active DERIVED rows in first-seen order and ignores non-matching rows"
else
	no "--constraints prints active DERIVED rows in first-seen order and ignores non-matching rows"
fi

# 6. Append-only superseding removes the superseded constraint from --constraints without editing prior rows.
before_lines="$(wc -l <"${tsv3}" | tr -d ' ')"
if bash "${LOG_SH}" "${tsv3}" constraint "DERIVED: avoid flag drift" "fixed upstream" "commit abc999" "superseded" &&
	after_lines="$(wc -l <"${tsv3}" | tr -d ' ')" &&
	[ "${after_lines}" -eq "$((before_lines + 1))" ] &&
	awk -F'\t' 'NR == 3 && $3 == "DERIVED: avoid flag drift" && $6 == "active" { found = 1 } END { exit !found }' "${tsv3}" &&
	out="$(bash "${LOG_SH}" --constraints "${tsv3}")" &&
	expected="$(printf 'DERIVED: escape formulas\t'\''=ERR(1)')" &&
	[ "${out}" = "${expected}" ]; then
	ok "append-only superseding hides retired constraint without modifying prior rows"
else
	no "append-only superseding hides retired constraint without modifying prior rows"
fi

# 7. Empty matches (header + non-constraint rows only) exit 0 with empty stdout.
tsv_empty="${work}/no-constraints.tsv"
if bash "${LOG_SH}" "${tsv_empty}" start "goal: empty" "kickoff" "sha=000" "started" &&
	bash "${LOG_SH}" "${tsv_empty}" verify "all good" "checks pass" "test.log" "ok" &&
	out="$(bash "${LOG_SH}" --constraints "${tsv_empty}")" &&
	[ -z "${out}" ]; then
	ok "--constraints exits 0 with empty stdout when no constraints match"
else
	no "--constraints exits 0 with empty stdout when no constraints match"
fi

# 8. Missing/unreadable logfile or wrong arg count with --constraints exits 1 with stderr error.
unreadable="${work}/unreadable.tsv"
printf 'ts\tphase\tdecision\twhy\tevidence\tresult\n' >"${unreadable}"
chmod 000 "${unreadable}"
missing_ok=0
if ! err_missing="$(bash "${LOG_SH}" --constraints "${work}/does-not-exist.tsv" 2>&1)" && [ -n "${err_missing}" ]; then
	missing_ok=1
fi
arg_ok=0
if ! err_args="$(bash "${LOG_SH}" --constraints 2>&1)" && grep -q '^usage: log.sh' <<<"${err_args}"; then
	arg_ok=1
fi
unreadable_ok=1
if [ "$(id -u)" -ne 0 ]; then
	if bash "${LOG_SH}" --constraints "${unreadable}" >/dev/null 2>&1; then
		unreadable_ok=0
	fi
fi
chmod 600 "${unreadable}"
if [ "${missing_ok}" -eq 1 ] && [ "${arg_ok}" -eq 1 ] && [ "${unreadable_ok}" -eq 1 ]; then
	ok "--constraints exits 1 on missing/unreadable logfile or bad arg count"
else
	no "--constraints exits 1 on missing/unreadable logfile or bad arg count"
fi

# 9. Bundled decision-log-template.tsv stays strictly 6 columns and yields its active DERIVED example.
template="${KIT_DIR}/skills/core/show-me-your-work/references/decision-log-template.tsv"
if awk -F'\t' 'NF != 6 { exit 1 }' "${template}" &&
	tpl_out="$(bash "${LOG_SH}" --constraints "${template}")" &&
	grep -q '^DERIVED: ' <<<"${tpl_out}"; then
	ok "decision-log-template.tsv has 6 columns and yields an active DERIVED example"
else
	no "decision-log-template.tsv has 6 columns and yields an active DERIVED example"
fi

# 10. --constraints safely reads filenames containing '=' (no awk variable-assignment injection).
tsv_eq="sha=abc.tsv"
if (cd "${work}" &&
	bash "${LOG_SH}" "${tsv_eq}" constraint "DERIVED: quote file paths" "awk operand safety" "scripts/log.sh:48" "active") &&
	out="$(cd "${work}" && bash "${LOG_SH}" --constraints "${tsv_eq}")" &&
	expected="$(printf 'DERIVED: quote file paths\tscripts/log.sh:48')" &&
	[ "${out}" = "${expected}" ]; then
	ok "--constraints reads logfile paths containing '=' safely"
else
	no "--constraints reads logfile paths containing '=' safely"
fi

# 11. --constraints exits 0 with empty stdout on a 0-byte empty logfile.
tsv_zero="${work}/zero.tsv"
: >"${tsv_zero}"
if out="$(bash "${LOG_SH}" --constraints "${tsv_zero}")" && [ -z "${out}" ]; then
	ok "--constraints exits 0 with empty stdout on a 0-byte logfile"
else
	no "--constraints exits 0 with empty stdout on a 0-byte logfile"
fi

# 12. Re-activating a previously superseded constraint restores it in first-seen order with new evidence.
if bash "${LOG_SH}" "${tsv3}" constraint "DERIVED: avoid flag drift" "re-enabled for branch" "commit def456" "active" &&
	out="$(bash "${LOG_SH}" --constraints "${tsv3}")" &&
	expected="$(printf 'DERIVED: avoid flag drift\tcommit def456\nDERIVED: escape formulas\t'\''=ERR(1)')" &&
	[ "${out}" = "${expected}" ]; then
	ok "re-activating a superseded constraint restores it in first-seen order with updated evidence"
else
	no "re-activating a superseded constraint restores it in first-seen order with updated evidence"
fi

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL show-me-your-work-log: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS show-me-your-work-log: %d checks green\n' "${passed}"
