#!/usr/bin/env bash
# Sourced by goal-continue.sh and goal-refresh.sh -- not run on its own.
#
# Mechanical DONE target verification (`TARGETS:` leading metadata) plus a
# recorded sidecar under ${TMPDIR:-/tmp} (blocks stripping/weakening TARGETS:
# from the goal file while the sidecar survives; like other same-UID hook
# state, no file in ${TMPDIR:-/tmp} stops a shell-capable agent that deletes
# the sidecar too). Short-circuits in bash when neither the goal file has
# leading TARGETS: nor a recorded sidecar exists (zero Python startup cost).

GT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GT_PY="${GT_LIB_DIR}/goal-targets.py"
export GT_LIB_DIR GT_PY

# Resolve a goal file path canonically (resolving directory symlinks like macOS
# /var -> /private/var) in pure bash so producer and Stop hook share one key.
gt_canonical_path() { # path
	local p="${1:-}" dir base
	[ -n "${p}" ] || return 1
	dir="$(dirname "${p}")"
	base="$(basename "${p}")"
	if [ -d "${dir}" ]; then
		dir="$(cd "${dir}" 2>/dev/null && pwd -P)" || dir="$(dirname "${p}")"
	fi
	printf '%s/%s' "${dir}" "${base}"
}

gt_path_key() { # canonical_path
	if command -v sha256sum >/dev/null 2>&1; then
		printf '%s' "$1" | sha256sum | awk '{print substr($1,1,32)}'
	elif command -v shasum >/dev/null 2>&1; then
		printf '%s' "$1" | shasum -a 256 | awk '{print substr($1,1,32)}'
	else
		printf '%s' "$1" | cksum | awk '{print $1 "-" $2}'
	fi
}

# Pure-bash fast check (zero forks) for whether any target sidecar exists.
gt_any_sidecar_exists() {
	local f
	for f in "${TMPDIR:-/tmp}"/claude-goal-targets-*; do
		if [ -L "${f}" ] || [ -e "${f}" ]; then
			return 0
		fi
	done
	return 1
}

gt_sidecar_path() { # goal_file
	local canon key
	canon="$(gt_canonical_path "${1:-}")" || return 1
	key="$(gt_path_key "${canon}")" || return 1
	printf '%s/claude-goal-targets-%s' "${TMPDIR:-/tmp}" "${key}"
}

# Return 0 iff <goal_file> contains a leading-block TARGETS: metadata line.
# Leading block: blank lines, repeatable CONSENT:/TARGETS:, at most one
# SESSION:, at most one DONE/done. First ordinary line ends metadata.
gt_has_targets() { # goal_file
	local line trimmed seen_session=0 seen_done=0
	[ -f "${1:-}" ] || return 1
	while IFS= read -r line || [ -n "${line}" ]; do
		trimmed="${line#"${line%%[![:space:]]*}"}"
		case "${trimmed}" in
		[Tt][Aa][Rr][Gg][Ee][Tt][Ss]:*) return 0 ;;
		[Cc][Oo][Nn][Ss][Ee][Nn][Tt]:* | '') continue ;;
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

# Emit leading-block TARGETS:... lines (normalized keyword prefix) one per line.
gt_extract_raw_targets() { # goal_file
	local line trimmed seen_session=0 seen_done=0
	[ -f "${1:-}" ] || return 0
	while IFS= read -r line || [ -n "${line}" ]; do
		trimmed="${line#"${line%%[![:space:]]*}"}"
		case "${trimmed}" in
		[Tt][Aa][Rr][Gg][Ee][Tt][Ss]:*) printf 'TARGETS:%s\n' "${trimmed#*:}" ;;
		[Cc][Oo][Nn][Ss][Ee][Nn][Tt]:* | '') continue ;;
		SESSION:*)
			[ "${seen_session}" -eq 0 ] || break
			seen_session=1
			;;
		DONE* | done*)
			[ "${seen_done}" -eq 0 ] || break
			seen_done=1
			;;
		*) break ;;
		esac
	done <"$1"
}

gt_write_sidecar() { # sidecar content
	local sidecar="$1" content="$2"
	[ -n "${sidecar}" ] || return 1
	if [ -L "${sidecar}" ] || [ -d "${sidecar}" ]; then
		return 1
	fi
	if [ -e "${sidecar}" ] && [ ! -O "${sidecar}" ]; then
		return 1
	fi
	if [ -z "${content}" ]; then
		rm -f "${sidecar}" 2>/dev/null || true
		return 0
	fi
	(
		umask 077
		tmp="$(mktemp "${TMPDIR:-/tmp}/.claude-goal-targets-tmp-XXXXXX")" || exit 1
		if printf '%s\n' "${content}" >"${tmp}" && mv -f "${tmp}" "${sidecar}"; then
			exit 0
		fi
		rm -f "${tmp}" 2>/dev/null || true
		exit 1
	) 2>/dev/null
}

gt_clear_targets() { # goal_file
	local sidecar
	[ -n "${1:-}" ] || return 0
	gt_any_sidecar_exists || return 0
	sidecar="$(gt_sidecar_path "$1")" || return 0
	if [ ! -L "${sidecar}" ] && [ -f "${sidecar}" ] && [ -O "${sidecar}" ]; then
		rm -f "${sidecar}" 2>/dev/null || true
	fi
}

# Retire a goal via explicit human `/goal clear`: remove the sidecar and write
# a DONE tombstone with leading TARGETS: stripped so the abort succeeds cleanly.
gt_retire_clear() { # goal_file
	local f="$1" line trimmed seen_session=0 seen_done=0 in_meta=1
	gt_clear_targets "${f}"
	{
		printf 'DONE\n'
		while IFS= read -r line || [ -n "${line}" ]; do
			if [ "${in_meta}" -eq 1 ]; then
				trimmed="${line#"${line%%[![:space:]]*}"}"
				case "${trimmed}" in
				[Tt][Aa][Rr][Gg][Ee][Tt][Ss]:*) continue ;;
				[Cc][Oo][Nn][Ss][Ee][Nn][Tt]:* | '') ;;
				SESSION:*)
					if [ "${seen_session}" -eq 0 ]; then
						seen_session=1
					else
						in_meta=0
					fi
					;;
				DONE* | done*)
					if [ "${seen_done}" -eq 0 ]; then
						seen_done=1
					else
						in_meta=0
					fi
					;;
				*) in_meta=0 ;;
				esac
			fi
			printf '%s\n' "${line}"
		done <"${f}"
	} >"${f}.tmp" 2>/dev/null && mv "${f}.tmp" "${f}" 2>/dev/null || rm -f "${f}.tmp" 2>/dev/null || true
}

# Producer sync (human /goal write): replace sidecar with new leading TARGETS:,
# or remove any previous sidecar if the new human-authored goal declares none.
gt_sync_targets() { # goal_file
	local goal_file="${1:-}" raw sidecar
	[ -n "${goal_file}" ] || return 0
	if ! gt_has_targets "${goal_file}"; then
		gt_clear_targets "${goal_file}"
		return 0
	fi
	raw="$(gt_extract_raw_targets "${goal_file}")"
	[ -n "${raw}" ] || {
		gt_clear_targets "${goal_file}"
		return 0
	}
	sidecar="$(gt_sidecar_path "${goal_file}")" || return 0
	gt_write_sidecar "${sidecar}" "${raw}"
}

# Monotonic active-turn recording: union leading TARGETS: into the sidecar so
# later deletion/weakening in the agent-writable goal file cannot bypass DONE.
gt_record_targets() { # goal_file
	local goal_file="${1:-}" raw sidecar existing merged line changed=0
	[ -n "${goal_file}" ] || return 0
	gt_has_targets "${goal_file}" || return 0
	raw="$(gt_extract_raw_targets "${goal_file}")"
	[ -n "${raw}" ] || return 0
	sidecar="$(gt_sidecar_path "${goal_file}")" || return 0
	if [ -L "${sidecar}" ] || [ -d "${sidecar}" ]; then
		return 0
	fi
	if [ -e "${sidecar}" ]; then
		if [ ! -f "${sidecar}" ] || [ ! -O "${sidecar}" ] || [ ! -s "${sidecar}" ]; then
			return 0
		fi
	else
		gt_write_sidecar "${sidecar}" "${raw}"
		return 0
	fi
	existing="$(cat "${sidecar}" 2>/dev/null || true)"
	merged="${existing}"
	while IFS= read -r line; do
		[ -n "${line}" ] || continue
		case "
${merged}
" in
		*"
${line}
"*) ;;
		*)
			merged="${merged:+${merged}
}${line}"
			changed=1
			;;
		esac
	done < <(printf '%s\n' "${raw}")
	[ "${changed}" -eq 1 ] && gt_write_sidecar "${sidecar}" "${merged}"
	return 0
}

# Verify mechanical DONE targets (plus any recorded sidecar). Returns 0 when
# allowed, non-zero when blocked (after emitting ONE block JSON object to
# stdout and a one-line audit summary to stderr). Never touches nudge counters.
gt_done_gate() { # goal_file cwd
	local goal_file="${1:-}" cwd="${2:--}" out="" rc=0 has_file=0 sidecar=""
	[ -n "${goal_file}" ] || return 0
	gt_has_targets "${goal_file}" && has_file=1
	if [ "${has_file}" -eq 0 ]; then
		gt_any_sidecar_exists || return 0
		sidecar="$(gt_sidecar_path "${goal_file}")" || sidecar=""
		if [ ! -L "${sidecar}" ] && [ ! -e "${sidecar}" ]; then
			return 0
		fi
	elif gt_any_sidecar_exists; then
		sidecar="$(gt_sidecar_path "${goal_file}")" || sidecar=""
		if [ ! -L "${sidecar}" ] && [ ! -e "${sidecar}" ]; then
			sidecar=""
		fi
	fi
	if ! command -v python3 >/dev/null 2>&1 || [ ! -f "${GT_PY}" ]; then
		printf '{"decision":"block","reason":"Cannot verify mechanical DONE TARGETS: python3 or goal-targets.py is unavailable."}\n'
		printf 'goal-continue: DONE refused; TARGETS verifier unavailable for %s\n' "${goal_file}" >&2
		return 1
	fi
	if [ -n "${sidecar}" ]; then
		out="$(python3 "${GT_PY}" gate "${goal_file}" --cwd "${cwd}" --sidecar "${sidecar}")" || rc=$?
	else
		out="$(python3 "${GT_PY}" gate "${goal_file}" --cwd "${cwd}")" || rc=$?
	fi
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
#   1. Run gt_done_gate; if it blocks, return immediately (preserve sidecar,
#      skip gi_done_gate and goal-done telemetry).
#   2. Otherwise run gi_done_gate; only after BOTH gates allow DONE, clear the
#      tamper-evident sidecar and emit goal-done when emit_event=1.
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
	gt_clear_targets "${goal_file}"
	if [ "${emit_event}" = "1" ]; then
		command -v si_event >/dev/null 2>&1 && si_event "goal-done" "${session_id}"
	fi
	return 0
}
