# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
# Keep a repo install invisible to `git status` (#206). Sourced by
# install.sh; extracted to keep the entrypoint under the 500-line cap.
# shellcheck shell=bash
#
# Only exact kit-owned entries found on disk are recorded, never whole
# parent directories, so consumer files under the same trees stay
# visible. Entries live in a per-prefix managed block in the repo's
# .git/info/exclude (local, never committed; resolved into the common
# git dir so linked worktrees share it). The tracked .gitignore is
# never touched and .agent-kit-version stays visible for committing.

KIT_EXCLUDE_BEGIN="# >>> eshu-agent-kit installed paths (managed by install.sh; do not edit) >>>"
KIT_EXCLUDE_END="# <<< eshu-agent-kit installed paths <<<"
KIT_EXCLUDE_START="# eshu-agent-kit:start "
KIT_EXCLUDE_STOP="# eshu-agent-kit:end "

kit_git() {
	env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git "$@"
}

kit_exclude_file() {
	local target="$1" rel
	command -v git >/dev/null 2>&1 || return 0
	[ -d "$target" ] || return 0
	[ "$(kit_git -C "$target" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || return 0
	rel="$(kit_git -C "$target" rev-parse --git-path info/exclude 2>/dev/null)" || return 0
	[ -n "$rel" ] || return 0
	case "$rel" in
	/*) printf '%s\n' "$rel" ;;
	*) printf '%s/%s\n' "$target" "$rel" ;;
	esac
}

kit_exclude_prefix() {
	kit_git -C "$1" rev-parse --show-prefix 2>/dev/null || printf ''
}

kit_exclude_key() {
	local prefix="$1"
	prefix="${prefix%/}"
	if [ -z "$prefix" ]; then
		printf 'root\n'
	else
		printf '%s\n' "$prefix"
	fi
}

kit_escape_path() {
	local s="$1"
	s="${s//\\/\\\\}"
	s="${s//\[/\\\[}"
	s="${s//\]/\\\]}"
	s="${s//\*/\\\*}"
	s="${s//\?/\\\?}"
	printf '%s' "$s"
}

kit_exclude_resolve_dest() {
	local dest="$1" raw dir
	while [ -L "$dest" ]; do
		raw="$(readlink "$dest")" || break
		case "$raw" in
		/*) dest="$raw" ;;
		*)
			dir="$(dirname "$dest")"
			dest="$dir/$raw"
			;;
		esac
	done
	printf '%s\n' "$dest"
}

kit_exclude_validate() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_BEGIN="$KIT_EXCLUDE_BEGIN" KIT_EXCLUDE_END="$KIT_EXCLUDE_END" \
		KIT_EXCLUDE_START="$KIT_EXCLUDE_START" KIT_EXCLUDE_STOP="$KIT_EXCLUDE_STOP" awk '
		BEGIN { legacy = 0; cur = ""; bad = 0
			sb = ENVIRON["KIT_EXCLUDE_BEGIN"]; se = ENVIRON["KIT_EXCLUDE_END"]
			sp = ENVIRON["KIT_EXCLUDE_START"]; ep = ENVIRON["KIT_EXCLUDE_STOP"] }
		$0 == sb { if (legacy || cur != "") bad = 1; legacy = 1; next }
		$0 == se { if (!legacy) bad = 1; legacy = 0; next }
		index($0, sp) == 1 { if (legacy || cur != "") bad = 1
			cur = substr($0, length(sp) + 1); next }
		index($0, ep) == 1 { if (cur == "" || substr($0, length(ep) + 1) != cur) bad = 1
			cur = ""; next }
		END { if (legacy || cur != "" || bad) exit 1 }
	' "$1"
}

# Print file without the legacy block and without the block for <key>.
kit_exclude_strip_key() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_BEGIN="$KIT_EXCLUDE_BEGIN" KIT_EXCLUDE_END="$KIT_EXCLUDE_END" \
		KIT_EXCLUDE_START="$KIT_EXCLUDE_START" KIT_EXCLUDE_STOP="$KIT_EXCLUDE_STOP" \
		KIT_EXCLUDE_KEY="$2" awk '
		BEGIN { skip = 0
			sb = ENVIRON["KIT_EXCLUDE_BEGIN"]; se = ENVIRON["KIT_EXCLUDE_END"]
			sp = ENVIRON["KIT_EXCLUDE_START"]; ep = ENVIRON["KIT_EXCLUDE_STOP"]
			key = ENVIRON["KIT_EXCLUDE_KEY"] }
		$0 == sb { skip = 1; next }
		$0 == se { skip = 0; next }
		index($0, sp) == 1 { if (substr($0, length(sp) + 1) == key) skip = 2
			if (skip) next; print; next }
		index($0, ep) == 1 { if (skip == 2) { skip = 0; next }
			if (!skip) print; next }
		!skip { print }
	' "$1"
}

kit_exclude_block_entries() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_START="$KIT_EXCLUDE_START" KIT_EXCLUDE_STOP="$KIT_EXCLUDE_STOP" \
		KIT_EXCLUDE_KEY="$2" awk '
		BEGIN { inside = 0; sp = ENVIRON["KIT_EXCLUDE_START"]
			ep = ENVIRON["KIT_EXCLUDE_STOP"]; key = ENVIRON["KIT_EXCLUDE_KEY"] }
		index($0, sp) == 1 { inside = (substr($0, length(sp) + 1) == key); next }
		index($0, ep) == 1 { inside = 0; next }
		inside { print }
	' "$1"
}

kit_exclude_atomic_write() {
	local dest="$1" content="$2" dir tmp mode
	dest="$(kit_exclude_resolve_dest "$dest")"
	dir="$(dirname "$dest")"
	mkdir -p "$dir" || return 1
	if [ -e "$dest" ] && [ ! -w "$dest" ]; then
		echo "error: exclude file is not writable: $dest" >&2
		return 1
	fi
	mode="0644"
	if [ -e "$dest" ]; then
		mode="$(stat -c %a "$dest" 2>/dev/null || stat -f %Lp "$dest" 2>/dev/null || printf '644')"
		case "$mode" in *[!0-9]* | '') mode="0644" ;; esac
	fi
	tmp="$(mktemp "$dir/.kit-exclude-XXXXXX")" || return 1
	if ! cat "$content" >"$tmp" || ! chmod "$mode" "$tmp" || ! mv -f "$tmp" "$dest"; then
		rm -f "$tmp"
		echo "error: failed to update $dest" >&2
		return 1
	fi
}

# kit_exclude_owned <path> [kit-source] -- ownership proof shared with
# prune/uninstall when available, with a self-contained fallback.
kit_exclude_owned() {
	local e="$1" src="${2:-}" raw resolved dir kit_real=""
	if [ -L "$e" ]; then
		if declare -F prune_owns_entry >/dev/null 2>&1; then
			prune_owns_entry "$e"
			return $?
		fi
		raw="$(readlink "$e")" || return 1
		case "$raw" in
		/*) dir="$(dirname "$raw")" ;;
		*) dir="$(dirname "$e")/$(dirname "$raw")" ;;
		esac
		resolved=""
		if [ -d "$dir" ]; then
			resolved="$(cd "$dir" 2>/dev/null && pwd -P)/$(basename "$raw")"
		fi
		if [ -n "${KIT_DIR:-}" ] && [ -d "$KIT_DIR" ]; then
			kit_real="$(cd "$KIT_DIR" 2>/dev/null && pwd -P)"
		fi
		case "$resolved" in
		"${KIT_DIR:-/nonexistent}"/* | "$kit_real"/*) return 0 ;;
		?*) return 1 ;;
		esac
		case "$raw" in
		*/eshu-agent-kit*/* | eshu-agent-kit*/*) return 0 ;;
		esac
		return 1
	elif [ -f "$e" ]; then
		if declare -F prune_owns_entry >/dev/null 2>&1 && prune_owns_entry "$e"; then
			return 0
		fi
		if [ -n "$src" ] && [ -f "$src" ] && cmp -s "$e" "$src"; then
			return 0
		fi
		return 1
	elif [ -d "$e" ]; then
		if declare -F uninstall_alias_dir >/dev/null 2>&1; then
			uninstall_alias_dir "$e"
			return $?
		fi
		[ -f "$e/.kit-alias" ]
		return $?
	fi
	return 1
}

kit_exclude_kit_dir() {
	if [ -n "${KIT_DIR:-}" ]; then
		printf '%s\n' "$KIT_DIR"
	else
		(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd -P)
	fi
}

# Print one owned entry as target-relative path (dirs get trailing /).
kit_exclude_emit() {
	local target="$1" path="$2" rel
	rel="${path#"$target"/}"
	if [ -d "$path" ] && [ ! -L "$path" ]; then
		printf '%s/\n' "$rel"
	else
		printf '%s\n' "$rel"
	fi
}

kit_scan_tree() {
	local target="$1" rel="$2" srcdir="${3:-}" dir e src
	dir="$target/$rel"
	[ -d "$dir" ] || return 0
	for e in "$dir"/*; do
		[ -e "$e" ] || [ -L "$e" ] || continue
		src=""
		[ -n "$srcdir" ] && src="$srcdir/$(basename "$e")"
		if kit_exclude_owned "$e" "$src"; then
			kit_exclude_emit "$target" "$e"
		fi
	done
}

kit_scan_file() {
	local target="$1" rel="$2" src="${3:-}" path
	path="$target/$rel"
	[ -e "$path" ] || [ -L "$path" ] || return 0
	if [ "$rel" = ".agents/hooks.json" ]; then
		if [ -f "$path" ] && grep -q 'eshu-agent-kit' "$path" 2>/dev/null; then
			printf '%s\n' "$rel"
		fi
		return 0
	fi
	if kit_exclude_owned "$path" "$src"; then
		printf '%s\n' "$rel"
	fi
}

# kit_installed_entries <target> -- exact owned paths present on disk.
kit_installed_entries() {
	local target="$1" kit
	kit="$(kit_exclude_kit_dir)"
	[ -d "$target" ] || return 0
	kit_scan_tree "$target" .agents/skills
	kit_scan_tree "$target" .agents/agents "$kit/agents"
	kit_scan_tree "$target" .claude/skills
	kit_scan_tree "$target" .claude/agents "$kit/.claude/agents"
	kit_scan_tree "$target" .claude/hooks "$kit/hooks"
	kit_scan_tree "$target" .claude/hooks/lib "$kit/hooks/lib"
	kit_scan_tree "$target" .claude/rules "$kit/rules"
	kit_scan_tree "$target" .codex/skills
	kit_scan_tree "$target" .codex/agents "$kit/.codex/agents"
	kit_scan_tree "$target" .codex/hooks "$kit/hooks/codex"
	kit_scan_tree "$target" .cursor/agents "$kit/.cursor/agents"
	kit_scan_tree "$target" .cursor/hooks "$kit/hooks/cursor"
	kit_scan_tree "$target" .agy/agents "$kit/.agy/agents"
	kit_scan_tree "$target" .agy/hooks "$kit/hooks/agy"
	kit_scan_tree "$target" .agy/hooks/lib "$kit/hooks/agy/lib"
	kit_scan_tree "$target" .opencode/agent "$kit/.opencode/agent"
	kit_scan_tree "$target" .muse/hooks "$kit/hooks/muse"
	kit_scan_tree "$target" .muse/hooks/lib "$kit/hooks/muse/lib"
	kit_scan_file "$target" .agents/roles.json "$kit/agents/roles.json"
	kit_scan_file "$target" .agents/hooks.json
	kit_scan_file "$target" .muse/hooks.json "$kit/hooks/muse/hooks.json"
	kit_scan_file "$target" scripts/agent-roles.py "$kit/agents/agent-roles.py"
	kit_scan_file "$target" scripts/check-docs-stale.sh "$kit/scripts/check-docs-stale.sh"
	kit_scan_file "$target" scripts/watch-pr.sh "$kit/scripts/watch-pr.sh"
	kit_scan_file "$target" scripts/cross-review.sh "$kit/scripts/cross-review.sh"
	kit_scan_file "$target" scripts/claude-rules-lint.sh "$kit/scripts/claude-rules-lint.sh"
}

# Convert target-relative entries to escaped repo-relative patterns.
kit_exclude_patterns() {
	local prefix="$1" rel
	while IFS= read -r rel || [ -n "$rel" ]; do
		[ -n "$rel" ] || continue
		printf '/%s\n' "$(kit_escape_path "$prefix$rel")"
	done
}

kit_remaining_patterns() {
	local target="$1" prefix="$2" wt sub line
	sub="${prefix%/}"
	{
		kit_installed_entries "$target" | kit_exclude_patterns "$prefix"
		while IFS= read -r line || [ -n "$line" ]; do
			case "$line" in
			worktree\ *)
				wt="${line#worktree }"
				if [ -n "$sub" ]; then
					kit_installed_entries "$wt/$sub" | kit_exclude_patterns "$prefix"
				else
					kit_installed_entries "$wt" | kit_exclude_patterns "$prefix"
				fi
				;;
			esac
		done < <(kit_git -C "$target" worktree list --porcelain 2>/dev/null)
	} | LC_ALL=C sort -u
}

# Locked read-modify-write of one prefix block. Mode install unions
# existing entries with <patterns-file>; uninstall replaces the block
# with exactly <patterns-file> (removing it when that file is empty).
kit_exclude_update_block() {
	local file="$1" key="$2" mode="$3" patterns="$4"
	local dest lock
	dest="$(kit_exclude_resolve_dest "$file")"
	lock="${dest}.kit-lock"
	(
		acquired=0
		# shellcheck disable=SC2329 # invoked via the EXIT trap below
		cleanup() {
			if [ "$acquired" = 1 ]; then
				rmdir "$lock" 2>/dev/null || true
			fi
		}
		trap cleanup EXIT
		mkdir -p "$(dirname "$dest")" || exit 1
		i=0
		while ! mkdir "$lock" 2>/dev/null; do
			i=$((i + 1))
			if [ "$i" -ge 100 ]; then
				echo "error: timed out waiting for exclude lock: $lock" >&2
				exit 1
			fi
			sleep 0.1
		done
		acquired=1
		if ! kit_exclude_validate "$dest"; then
			echo "error: malformed eshu-agent-kit block in $dest (missing end marker); refusing to edit" >&2
			exit 1
		fi
		workdir="$(mktemp -d)" || exit 1
		trap 'cleanup; rm -rf "$workdir"' EXIT
		kit_exclude_strip_key "$dest" "$key" >"$workdir/content"
		if [ "$mode" = install ]; then
			kit_exclude_block_entries "$dest" "$key" >"$workdir/old"
			cat "$workdir/old" "$patterns" | LC_ALL=C sort -u >"$workdir/merged"
		else
			LC_ALL=C sort -u "$patterns" >"$workdir/merged"
		fi
		if [ -s "$workdir/merged" ]; then
			{
				printf '%s%s\n' "$KIT_EXCLUDE_START" "$key"
				cat "$workdir/merged"
				printf '%s%s\n' "$KIT_EXCLUDE_STOP" "$key"
			} >>"$workdir/content"
		fi
		kit_exclude_atomic_write "$dest" "$workdir/content" || exit 1
	)
}

exclude_installed_paths() {
	local target="$1" file prefix key patterns
	file="$(kit_exclude_file "$target")"
	[ -n "$file" ] || return 0
	prefix="$(kit_exclude_prefix "$target")"
	key="$(kit_exclude_key "$prefix")"
	patterns="$(mktemp)" || return 1
	kit_installed_entries "$target" | kit_exclude_patterns "$prefix" | LC_ALL=C sort -u >"$patterns"
	if ! kit_exclude_update_block "$file" "$key" install "$patterns"; then
		rm -f "$patterns"
		echo "error: failed to update $file" >&2
		return 1
	fi
	rm -f "$patterns"
}

unexclude_installed_paths() {
	local target="$1" file prefix key patterns
	file="$(kit_exclude_file "$target")"
	[ -n "$file" ] && [ -e "$file" ] || return 0
	prefix="$(kit_exclude_prefix "$target")"
	key="$(kit_exclude_key "$prefix")"
	patterns="$(mktemp)" || return 1
	kit_remaining_patterns "$target" "$prefix" >"$patterns"
	if ! kit_exclude_update_block "$file" "$key" uninstall "$patterns"; then
		rm -f "$patterns"
		echo "error: failed to update $file" >&2
		return 1
	fi
	rm -f "$patterns"
}
