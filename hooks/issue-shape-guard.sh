#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/issue-shape-guard.sh - PreToolUse guard for GitHub issue hygiene.
#
# Blocks `gh issue create` and body/title-editing `gh issue edit` commands in
# Eshu-family repos when:
#   - the issue body fails `check-shape.sh --issue` (missing bold lead, missing
#     ## Problem or ## Acceptance criteria, overlong paragraph, unexplained
#     session shorthand outside <details>/backticks/fences, or private-ID leak),
#   - or the issue title (or a --template body) carries a private identifier.
#
# Fail-open contract: exits 0 outside Eshu-family repos, on missing python3/rg,
# on non-issue commands, on label/milestone-only edits, on piped stdin
# (`cmd | gh issue ... --body-file -`) or dynamic unresolvable paths/vars, and
# when KIT_ISSUE_SHAPE_GUARD_OFF=1 or CLAUDE_HOOK_ALLOW=1 is set in the
# environment or as a leading command-segment assignment.
set -uo pipefail

[ "${KIT_ISSUE_SHAPE_GUARD_OFF:-0}" = "1" ] && exit 0
[ "${CLAUDE_HOOK_ALLOW:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0
command -v rg >/dev/null 2>&1 || exit 0

payload="$(cat)"
[ -n "${payload}" ] || exit 0

# Fast-path skip before spawning python3.
case "${payload}" in
*gh*issue*) ;;
*) exit 0 ;;
esac

# Resolve trusted kit root strictly from this script's real path (never from
# payload cwd), so global hook installs never execute untrusted target-repo code.
resolve_kit_root() {
	python3 - "${BASH_SOURCE[0]}" "${CLAUDE_PLUGIN_ROOT:-}" <<'PY' 2>/dev/null || true
import os, sys
here = os.path.realpath(sys.argv[1])
cand = os.path.dirname(os.path.dirname(here))
if os.path.isfile(os.path.join(cand, "skills", "eshu", "publish", "scripts", "check-shape.sh")):
    print(cand)
elif sys.argv[2] and os.path.isfile(os.path.join(sys.argv[2], "skills", "eshu", "publish", "scripts", "check-shape.sh")):
    print(sys.argv[2])
PY
}

KIT_ROOT="$(resolve_kit_root)"
[ -n "${KIT_ROOT}" ] || exit 0
CHECKER="${KIT_ROOT}/skills/eshu/publish/scripts/check-shape.sh"
PATTERN_LIB="${KIT_ROOT}/skills/eshu/publish/scripts/lib/private-identifier-pattern.sh"
PARSER="${KIT_ROOT}/hooks/lib/gh-issue-parse.py"
[ -f "${CHECKER}" ] && [ -f "${PATTERN_LIB}" ] && [ -f "${PARSER}" ] || exit 0

# shellcheck source=hooks/lib/skills-insights-events.sh
# shellcheck disable=SC1091
. "${KIT_ROOT}/hooks/lib/skills-insights-events.sh" 2>/dev/null || true
# shellcheck source=skills/eshu/publish/scripts/lib/private-identifier-pattern.sh
# shellcheck disable=SC1091
. "${PATTERN_LIB}" 2>/dev/null || exit 0

parsed_json="$(printf '%s' "${payload}" | python3 "${PARSER}" 2>/dev/null)" || exit 0
[ -n "${parsed_json}" ] || exit 0

# Check if target repo or cwd is in scope for Eshu issue hygiene without
# executing any code inside payload cwd. When -R/--repo is explicitly set,
# scope is decided strictly from that target repository (never falling through
# to cwd so cross-repo calls to unrelated repos always fail open).
in_scope() {
	local cwd="$1" repo="$2"
	if [ -n "${repo}" ]; then
		local repo_low
		repo_low="$(printf '%s' "${repo}" | tr '[:upper:]' '[:lower:]')"
		case "${repo_low}" in
		eshu-hq/* | *[/:]eshu-hq/*) return 0 ;;
		*) return 1 ;;
		esac
	fi
	if [ -n "${cwd}" ] && [ -d "${cwd}" ]; then
		local dir="${cwd}"
		while [ -n "${dir}" ] && [ "${dir}" != "/" ]; do
			if [ -f "${dir}/.agent-kit-version" ]; then
				return 0
			fi
			if [ -f "${dir}/VERSION" ] && [ -d "${dir}/skills/eshu" ]; then
				return 0
			fi
			dir="$(dirname "${dir}")"
		done
		local remote="" remote_low=""
		remote="$(git -C "${cwd}" config --get remote.origin.url 2>/dev/null || true)"
		remote_low="$(printf '%s' "${remote}" | tr '[:upper:]' '[:lower:]')"
		case "${remote_low}" in
		*[/:]eshu-hq/*) return 0 ;;
		esac
	fi
	return 1
}

scan_private_text() {
	local label="$1" text="$2"
	[ -n "${text}" ] || return 0
	local rc=0
	printf '%s\n' "${text}" | rg -q -e "${PRIVATE_IDENTIFIER_PATTERN}" || rc=$?
	if [ "${rc}" -eq 0 ]; then
		printf 'FAIL private-identifier: %s carries an environment or organization identifier; rephrase it (QA environment, production environment, repo-X)\n' "${label}"
		return 1
	fi
	return 0
}

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT
printf '%s' "${parsed_json}" >"${tmp_dir}/parsed.json"

eval_out="$(
	TMP_DIR="${tmp_dir}" python3 - <<'PY' 2>/dev/null
import json, os, shlex

tmp = os.environ["TMP_DIR"]
with open(os.path.join(tmp, "parsed.json"), encoding="utf-8") as fh:
    d = json.load(fh)
print("SID=" + shlex.quote(d.get("session_id", "")))
print("CWD=" + shlex.quote(d.get("cwd", "")))
matches = d.get("matches") or []
print(f"MATCH_COUNT={len(matches)}")
for idx, m in enumerate(matches):
    env = m.get("env") or {}
    off = "1" if env.get("KIT_ISSUE_SHAPE_GUARD_OFF") == "1" or env.get("CLAUDE_HOOK_ALLOW") == "1" else "0"
    mode = "issue-checklist" if env.get("KIT_ISSUE_SHAPE_MODE") == "checklist" else ""
    print(f"M_OFF_{idx}=" + shlex.quote(off))
    print(f"M_MODE_{idx}=" + shlex.quote(mode))
    print(f"M_SUBCMD_{idx}=" + shlex.quote(m.get("subcmd", "")))
    print(f"M_REPO_{idx}=" + shlex.quote(m.get("repo", "")))
    print(f"M_SKIP_STRUCT_{idx}=" + ("1" if m.get("skip_structure") else "0"))
    t_path = ""
    if m.get("title") is not None and not m.get("title_dynamic"):
        t_path = os.path.join(tmp, f"title_{idx}.txt")
        with open(t_path, "w", encoding="utf-8") as fh:
            fh.write(m["title"])
    print(f"M_TITLE_PATH_{idx}=" + shlex.quote(t_path))
    b_kind = m.get("body_kind", "none")
    b_path = ""
    if b_kind == "text":
        b_path = os.path.join(tmp, f"body_{idx}.md")
        with open(b_path, "w", encoding="utf-8") as fh:
            fh.write(m.get("body_value", ""))
    elif b_kind == "file":
        b_path = m.get("body_value", "")
    print(f"M_BODY_KIND_{idx}=" + shlex.quote(b_kind))
    print(f"M_BODY_PATH_{idx}=" + shlex.quote(b_path))
PY
)" || exit 0
[ -n "${eval_out}" ] || exit 0
eval "${eval_out}"

block_reasons=""
idx=0
while [ "${idx}" -lt "${MATCH_COUNT:-0}" ]; do
	eval "m_off=\$M_OFF_${idx}"
	eval "m_mode=\$M_MODE_${idx}"
	eval "m_subcmd=\$M_SUBCMD_${idx}"
	eval "m_repo=\$M_REPO_${idx}"
	eval "m_skip=\$M_SKIP_STRUCT_${idx}"
	eval "m_tpath=\$M_TITLE_PATH_${idx}"
	eval "m_bkind=\$M_BODY_KIND_${idx}"
	eval "m_bpath=\$M_BODY_PATH_${idx}"
	idx=$((idx + 1))

	[ "${m_off}" = "1" ] && continue
	in_scope "${CWD}" "${m_repo}" || continue

	if [ -n "${m_tpath}" ] && [ -f "${m_tpath}" ]; then
		t_err="$(scan_private_text "issue title" "$(cat "${m_tpath}")")" || {
			block_reasons="${block_reasons}${t_err}
"
		}
	fi

	body_file=""
	if [ "${m_bkind}" = "text" ]; then
		body_file="${m_bpath}"
	elif [ "${m_bkind}" = "file" ]; then
		case "${m_bpath}" in
		/*) body_file="${m_bpath}" ;;
		*)
			if [ -n "${CWD}" ]; then
				body_file="${CWD%/}/${m_bpath}"
			else
				body_file="${m_bpath}"
			fi
			;;
		esac
		[ -f "${body_file}" ] || body_file=""
	fi

	if [ -n "${body_file}" ] && [ -f "${body_file}" ]; then
		if [ "${m_skip}" = "1" ]; then
			b_err="$(scan_private_text "issue body" "$(cat "${body_file}")")" || {
				block_reasons="${block_reasons}${b_err}
"
			}
		else
			mode="${m_mode}"
			if [ -z "${mode}" ]; then
				if [ "${KIT_ISSUE_SHAPE_MODE:-}" = "checklist" ]; then
					mode="issue-checklist"
				else
					mode="issue"
				fi
			fi
			out=""
			rc=0
			out="$(bash "${CHECKER}" "--${mode}" "${body_file}" 2>&1)" || rc=$?
			if [ "${rc}" -ne 0 ]; then
				fails="$(printf '%s\n' "${out}" | rg '^FAIL ' || printf '%s\n' "${out}")"
				block_reasons="${block_reasons}gh issue ${m_subcmd} failed check-shape.sh --${mode}:
${fails}
"
			fi
		fi
	fi
done

if [ -n "${block_reasons}" ]; then
	command -v si_event >/dev/null 2>&1 && [ -n "${SID:-}" ] && si_event "issue-shape-block" "${SID}"
	printf 'issue-shape-guard: REFUSED `gh issue` call — draft failed publish shape/privacy validation:\n' >&2
	printf '%s' "${block_reasons}" >&2
	printf 'Fix every FAIL line (bold lead, ## Problem, ## Acceptance criteria, no private identifiers, no unexplained session shorthand outside <details>), then retry.\n' >&2
	printf 'For operational checklists set KIT_ISSUE_SHAPE_MODE=checklist; override with KIT_ISSUE_SHAPE_GUARD_OFF=1 or CLAUDE_HOOK_ALLOW=1 only if intentional.\n' >&2
	exit 2
fi

exit 0
