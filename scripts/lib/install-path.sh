# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
# Path helpers, forkless where the per-entry install loops call them. A repo
# install walks every kit entry in every worktree, and one `$(basename)`
# per entry cost several hundred processes per run. Sourced by
# install-prune.sh and install-exclude.sh.
# shellcheck shell=bash

# kit_trim <path> -- set KIT_TRIMMED to <path> without trailing slashes,
# keeping a lone "/". The kit's skill links end in a slash.
kit_trim() {
	KIT_TRIMMED="$1"
	while [[ $KIT_TRIMMED == ?*/ ]]; do
		KIT_TRIMMED="${KIT_TRIMMED%/}"
	done
}

# kit_base <path> -- set KIT_BASE to what `basename` would print.
kit_base() {
	kit_trim "$1"
	KIT_BASE="${KIT_TRIMMED##*/}"
	[ -n "$KIT_BASE" ] || KIT_BASE="$KIT_TRIMMED"
}

# kit_parent <path> -- set KIT_PARENT to what `dirname` would print.
kit_parent() {
	kit_trim "$1"
	case "$KIT_TRIMMED" in
	*/*)
		kit_trim "${KIT_TRIMMED%/*}"
		KIT_PARENT="${KIT_TRIMMED:-/}"
		;;
	*) KIT_PARENT=. ;;
	esac
}

# Escape git-ignore metacharacters in one literal path.
kit_escape_path() {
	local s="$1"
	s="${s//\\/\\\\}"
	s="${s//\[/\\\[}"
	s="${s//\]/\\\]}"
	s="${s//\*/\\\*}"
	s="${s//\?/\\\?}"
	printf '%s' "$s"
}

# Undo kit_escape_path for one stored pattern.
kit_unescape_path() {
	local s="$1" out="" i=0 c
	case "$s" in *\\*) ;; *)
		printf '%s' "$s"
		return 0
		;;
	esac
	while [ "$i" -lt "${#s}" ]; do
		c="${s:i:1}"
		if [ "$c" = "\\" ] && [ "$((i + 1))" -lt "${#s}" ]; then
			i=$((i + 1))
			c="${s:i:1}"
		fi
		out="${out}${c}"
		i=$((i + 1))
	done
	printf '%s' "$out"
}
