#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/harness-paths.sh -- Shared harness-scoped directory resolver.
# Sourced by core hooks and wrappers so each harness writes strictly within its
# own directory boundaries instead of hardcoding `.claude/` or `/tmp/claude-*`.
#
# Harness boundaries:
#   agy      : ${KIT_STATE_DIR} (artifactDirectoryPath/scratch/agent-kit) or
#              ${XDG_STATE_HOME:-$HOME/.local/state}/agy/agent-kit/<sid>
#   muse     : ${XDG_STATE_HOME:-$HOME/.local/state}/muse/agent-kit/<sid>
#   codex    : ${CODEX_HOME:-$HOME/.codex}/state/agent-kit/<sid>
#   opencode : ${XDG_STATE_HOME:-$HOME/.local/state}/opencode/agent-kit/<sid>
#   claude   : ${XDG_STATE_HOME:-$HOME/.local/state}/claude/agent-kit/<sid>
#              (preserves <cwd>/.claude/active-goal.<sid> for Claude goals and
#               reads legacy /tmp/claude-skill-loaded-* markers for compat)
# shellcheck shell=bash

kit_harness() {
	case "${KIT_HARNESS:-claude}" in
	agy | muse | claude | codex | opencode) printf '%s\n' "${KIT_HARNESS:-claude}" ;;
	*) printf 'claude\n' ;;
	esac
}

kit_safe_sid() {
	printf '%s' "${1:-na}" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-80
}

kit_sid12() {
	printf '%s' "${1:-na}" | tr -cd 'A-Za-z0-9_-' | cut -c1-12
}

# kit_state_dir <session-id> -- per-session state dir outside any git tree.
kit_state_dir() {
	local sid_safe harness base
	if [ -n "${KIT_STATE_DIR:-}" ]; then
		printf '%s\n' "${KIT_STATE_DIR%/}"
		return 0
	fi
	sid_safe="$(kit_safe_sid "${1:-na}")"
	[ -n "${sid_safe}" ] || sid_safe="na"
	harness="$(kit_harness)"
	if [ -n "${HOME:-}" ]; then
		case "${harness}" in
		codex) base="${CODEX_HOME:-${HOME}/.codex}/state/agent-kit" ;;
		*) base="${XDG_STATE_HOME:-${HOME}/.local/state}/${harness}/agent-kit" ;;
		esac
	else
		base="${TMPDIR:-/tmp}/agent-kit-${harness}"
	fi
	printf '%s/%s\n' "${base%/}" "${sid_safe}"
}

kit_skill_marker_dir() {
	printf '%s/skills\n' "$(kit_state_dir "$1")"
}

kit_skill_override_path() {
	local harness sid12
	harness="$(kit_harness)"
	if [ "${harness}" = "claude" ] && [ -z "${KIT_STATE_DIR:-}" ]; then
		sid12="$(kit_sid12 "$1")"
		printf '/tmp/claude-skill-override-%s\n' "${sid12:-na}"
		return 0
	fi
	printf '%s/skill-override\n' "$(kit_state_dir "$1")"
}

kit_skill_is_overridden() {
	local sid="$1" p sid12
	p="$(kit_skill_override_path "${sid}")"
	[ -f "${p}" ] && return 0
	if [ "$(kit_harness)" = "claude" ]; then
		sid12="$(kit_sid12 "${sid}")"
		[ -f "/tmp/claude-skill-override-${sid12}" ] && return 0
	fi
	return 1
}

# kit_skill_is_loaded <session-id> <skill-id> -- checks harness state dir first,
# and in Claude mode also checks legacy /tmp/claude-skill-loaded-* markers.
kit_skill_is_loaded() {
	local sid="$1" id="$2" canon mdir sid12 cand
	canon="${id#eshu-}"
	mdir="$(kit_skill_marker_dir "${sid}")"
	for cand in "${id}" "${canon}" "eshu-${canon}"; do
		[ -f "${mdir}/${cand}" ] && return 0
	done
	if [ "$(kit_harness)" = "claude" ]; then
		sid12="$(kit_sid12 "${sid}")"
		for cand in "${id}" "${canon}" "eshu-${canon}"; do
			[ -f "/tmp/claude-skill-loaded-${sid12}-${cand}" ] && return 0
		done
	fi
	return 1
}

# kit_goal_write_path <cwd> <session-id> -- where `/goal` writes this session's
# active goal. Non-Claude harnesses write inside their harness state dir outside
# git; Claude keeps `<cwd>/.claude/active-goal.<sid>` (Claude's own boundary).
kit_goal_write_path() {
	local cwd="${1:-}" sid="${2:-}" sid_safe harness
	if [ -n "${CLAUDE_GOAL_FILE:-}" ]; then
		printf '%s\n' "${CLAUDE_GOAL_FILE}"
		return 0
	fi
	if [ -n "${KIT_GOAL_FILE:-}" ]; then
		printf '%s\n' "${KIT_GOAL_FILE}"
		return 0
	fi
	harness="$(kit_harness)"
	if [ "${harness}" = "claude" ] && [ -z "${KIT_STATE_DIR:-}" ]; then
		sid_safe="$(kit_safe_sid "${sid}")"
		printf '%s/.claude/active-goal.%s\n' "${cwd}" "${sid_safe}"
		return 0
	fi
	printf '%s/active-goal\n' "$(kit_state_dir "${sid}")"
}

# kit_user_goal_paths -- newline-delimited user-wide read-only default goals.
kit_user_goal_paths() {
	[ -n "${HOME:-}" ] || return 0
	case "$(kit_harness)" in
	agy)
		printf '%s/.gemini/config/active-goal\n' "${HOME}"
		printf '%s/.agents/active-goal\n' "${HOME}"
		;;
	muse)
		printf '%s/muse/active-goal\n' "${XDG_CONFIG_HOME:-${HOME}/.config}"
		printf '%s/.agents/active-goal\n' "${HOME}"
		;;
	codex)
		printf '%s/active-goal\n' "${CODEX_HOME:-${HOME}/.codex}"
		printf '%s/.agents/active-goal\n' "${HOME}"
		;;
	opencode)
		printf '%s/opencode/active-goal\n' "${XDG_CONFIG_HOME:-${HOME}/.config}"
		printf '%s/.agents/active-goal\n' "${HOME}"
		;;
	*)
		printf '%s/.claude/active-goal\n' "${HOME}"
		printf '%s/.agents/active-goal\n' "${HOME}"
		;;
	esac
}

# kit_is_user_goal_path <path> -- 0 when path is a machine-wide goal file.
kit_is_user_goal_path() {
	local target="${1:-}" cand paths
	[ -n "${target}" ] || return 1
	paths="$(kit_user_goal_paths)"
	while IFS= read -r cand; do
		[ -n "${cand}" ] && [ "${target}" = "${cand}" ] && return 0
	done <<<"${paths}"
	[ -n "${HOME:-}" ] && [ "${target}" = "${HOME}/.claude/active-goal" ] && return 0
	return 1
}

# kit_goal_candidates <session-id> <cwd> -- ordered active-goal lookup list.
kit_goal_candidates() {
	local sid="${1:-}" cwd="${2:-}" sid_safe harness
	sid_safe="$(kit_safe_sid "${sid}")"
	harness="$(kit_harness)"
	[ -n "${CLAUDE_GOAL_FILE:-}" ] && printf '%s\n' "${CLAUDE_GOAL_FILE}"
	[ -n "${KIT_GOAL_FILE:-}" ] && printf '%s\n' "${KIT_GOAL_FILE}"
	if [ "${harness}" != "claude" ] || [ -n "${KIT_STATE_DIR:-}" ]; then
		printf '%s/active-goal\n' "$(kit_state_dir "${sid}")"
	fi
	if [ -n "${cwd}" ] && [ "${cwd}" != "-" ]; then
		[ "${harness}" != "claude" ] && printf '%s/.%s/active-goal.%s\n' "${cwd}" "${harness}" "${sid_safe}"
		printf '%s/.claude/active-goal.%s\n' "${cwd}" "${sid_safe}"
		[ "${harness}" != "claude" ] && printf '%s/.%s/active-goal\n' "${cwd}" "${harness}"
		printf '%s/.agents/active-goal\n' "${cwd}"
		printf '%s/.claude/active-goal\n' "${cwd}"
	fi
	kit_user_goal_paths
}

# kit_resume_note_path <cwd> <session-id> -- at-most-once resume note location.
kit_resume_note_path() {
	local cwd="${1:-}" sid="${2:-}" sid_safe harness
	harness="$(kit_harness)"
	if [ "${harness}" = "claude" ] && [ -z "${KIT_STATE_DIR:-}" ]; then
		sid_safe="$(kit_safe_sid "${sid}")"
		printf '%s/.claude/active-goal.%s.resume\n' "${cwd}" "${sid_safe}"
		return 0
	fi
	printf '%s/resume-note\n' "$(kit_state_dir "${sid}")"
}

# kit_reload_verb [harness] -- harness-accurate instruction for loading a skill.
kit_reload_verb() {
	case "${1:-$(kit_harness)}" in
	agy) printf 'call read_file on its SKILL.md\n' ;;
	muse) printf 'call read_skill\n' ;;
	codex | opencode) printf 'read its SKILL.md\n' ;;
	*) printf 'invoke via the Skill tool\n' ;;
	esac
}
