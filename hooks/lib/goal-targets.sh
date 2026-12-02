#!/usr/bin/env bash
# Sourced by goal-continue.sh -- not run on its own.
#
# Mechanical DONE target verification (`TARGETS:` leading metadata). Short-circuits
# in bash when a goal has no leading TARGETS: line so goals without targets pay
# zero Python startup cost.

GT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GT_PY="${GT_LIB_DIR}/goal-targets.py"
export GT_LIB_DIR GT_PY

# Return 0 iff <goal_file> contains a leading-block TARGETS: metadata line.
# Leading block: repeatable CONSENT:/TARGETS:, at most one SESSION:, at most
# one DONE/done. First ordinary line terminates the metadata block.
gt_has_targets() { # goal_file
	local line trimmed seen_session=0 seen_done=0
	[ -f "${1:-}" ] || return 1
	while IFS= read -r line || [ -n "${line}" ]; do
		trimmed="${line#"${line%%[![:space:]]*}"}"
		case "${trimmed}" in
		[Tt][Aa][Rr][Gg][Ee][Tt][Ss]:*) return 0 ;;
		[Cc][Oo][Nn][Ss][Ee][Nn][Tt]:*) continue ;;
		SESSION:*)
			[ "${seen_session}" -eq 0 ] || return 1
			seen_session=1
			continue
			;;
		DONE* | done*)
			[ "${seen_done}" -eq 0 ] || return 1
			seen_done=1
			continue
			;;
		*) return 1 ;;
		esac
	done <"$1"
	return 1
}

# Verify mechanical DONE targets. Returns 0 when allowed (no TARGETS: or all
# targets pass), non-zero when blocked (after emitting ONE block JSON object to
# stdout and a one-line audit summary to stderr). Never touches nudge counters.
gt_done_gate() { # goal_file cwd
	local goal_file="${1:-}" cwd="${2:--}" out="" rc=0
	[ -n "${goal_file}" ] || return 0
	gt_has_targets "${goal_file}" || return 0
	if ! command -v python3 >/dev/null 2>&1 || [ ! -f "${GT_PY}" ]; then
		printf '{"decision":"block","reason":"Cannot verify mechanical DONE TARGETS: python3 or goal-targets.py is unavailable."}\n'
		printf 'goal-continue: DONE refused; TARGETS verifier unavailable for %s\n' "${goal_file}" >&2
		return 1
	fi
	out="$(python3 "${GT_PY}" gate "${goal_file}" --cwd "${cwd}")" || rc=$?
	if [ -n "${out}" ]; then
		printf '%s\n' "${out}"
		return 1
	fi
	if [ "${rc}" -ne 0 ]; then
		printf '{"decision":"block","reason":"Mechanical DONE TARGETS verifier failed (exit %s); refusing DONE fail-closed."}\n' "${rc}"
		printf 'goal-continue: DONE refused; TARGETS verifier exited %s without block JSON\n' "${rc}" >&2
		return 1
	fi
	return 0
}

# Unified DONE gate for all three DONE paths in goal-continue.sh:
#   1. Run gt_done_gate; if it blocks, return immediately (do not run
#      gi_done_gate and do not emit goal-done).
#   2. Otherwise run gi_done_gate; emit goal-done only when emit_event=1 and
#      gi_done_gate did not block.
goal_run_done_gates() { # goal_file cwd session_id transcript emit_event
	local goal_file="${1:-}" cwd="${2:--}" session_id="${3:-}" transcript="${4:-}" emit_event="${5:-0}"
	local gi_out=""
	[ -n "${goal_file}" ] || return 0
	gt_done_gate "${goal_file}" "${cwd}" || return 0
	gi_out="$(gi_done_gate "${goal_file}" "${cwd}" "${session_id}" "${transcript}")"
	if [ -n "${gi_out}" ]; then
		printf '%s\n' "${gi_out}"
		return 0
	fi
	if [ "${emit_event}" = "1" ]; then
		command -v si_event >/dev/null 2>&1 && si_event "goal-done" "${session_id}"
	fi
	return 0
}
