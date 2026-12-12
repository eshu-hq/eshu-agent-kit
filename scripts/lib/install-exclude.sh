# Keep a repo install invisible to `git status` (#206). Sourced by
# install.sh; extracted to keep the entrypoint under the 500-line cap.
# shellcheck shell=bash
#
# A repo install materializes kit-owned symlinks and copies across the
# harness trees and scripts/. A consumer whose tracked .gitignore misses
# any of them then has a dirty tree, which voids gates that require a
# clean one (review-attest). The installer owns these paths, so it
# records them in the repo's .git/info/exclude: that file is local
# (never committed), and `git rev-parse --git-path` resolves it into
# the common git dir, so one block also covers every linked worktree.
# The tracked .gitignore is the consumer's file and is never touched.
# .agent-kit-version is the deliberate exception: it is the consumer's
# version pin of record and stays visible so it can be committed.

KIT_EXCLUDE_BEGIN="# >>> eshu-agent-kit installed paths (managed by install.sh; do not edit) >>>"
KIT_EXCLUDE_END="# <<< eshu-agent-kit installed paths <<<"

# kit_exclude_file <target> -- print the target repo's info/exclude path,
# or nothing when the target is not inside a git work tree.
kit_exclude_file() {
	local target="$1" rel
	command -v git >/dev/null 2>&1 || return 0
	[ -d "$target" ] || return 0
	[ "$(git -C "$target" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || return 0
	rel="$(git -C "$target" rev-parse --git-path info/exclude 2>/dev/null)" || return 0
	[ -n "$rel" ] || return 0
	case "$rel" in
	/*) printf '%s\n' "$rel" ;;
	*) printf '%s/%s\n' "$target" "$rel" ;;
	esac
}

# kit_exclude_strip <file> -- print the file without any managed block.
kit_exclude_strip() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_BEGIN="$KIT_EXCLUDE_BEGIN" KIT_EXCLUDE_END="$KIT_EXCLUDE_END" awk '
		$0 == ENVIRON["KIT_EXCLUDE_BEGIN"] { skip = 1; next }
		$0 == ENVIRON["KIT_EXCLUDE_END"] { skip = 0; next }
		!skip { print }
	' "$1"
}

# kit_exclude_write <file> <content-file> -- replace the exclude file's
# contents, writing through any symlink instead of replacing it.
kit_exclude_write() {
	mkdir -p "$(dirname "$1")"
	cat "$2" >"$1"
}

# exclude_installed_paths <target> -- (re)write the managed block naming
# every path a repo install can create, anchored at the target. Patterns
# for parts that were not installed match nothing, and tracked files are
# never affected, so one full block is safe for every part combination.
exclude_installed_paths() {
	local target="$1" file prefix tmp p
	file="$(kit_exclude_file "$target")"
	[ -n "$file" ] || return 0
	prefix="$(git -C "$target" rev-parse --show-prefix 2>/dev/null)" || prefix=""
	tmp="$(mktemp)" || return 1
	kit_exclude_strip "$file" >"$tmp"
	{
		printf '%s\n' "$KIT_EXCLUDE_BEGIN"
		for p in \
			.agents/skills/ .agents/agents/ .agents/roles.json .agents/hooks.json \
			.claude/skills/ .claude/agents/ .claude/hooks/ .claude/rules/ \
			.codex/skills/ .codex/agents/ .codex/hooks/ \
			.cursor/agents/ .cursor/hooks/ \
			.agy/agents/ .agy/hooks/ \
			.opencode/agent/ \
			.muse/hooks/ .muse/hooks.json \
			scripts/agent-roles.py scripts/check-docs-stale.sh \
			scripts/watch-pr.sh scripts/cross-review.sh \
			scripts/claude-rules-lint.sh; do
			printf '/%s%s\n' "$prefix" "$p"
		done
		printf '%s\n' "$KIT_EXCLUDE_END"
	} >>"$tmp"
	if ! kit_exclude_write "$file" "$tmp"; then
		rm -f "$tmp"
		echo "error: failed to update $file" >&2
		return 1
	fi
	rm -f "$tmp"
}

# unexclude_installed_paths <target> -- drop the managed block, keeping
# every line the operator wrote around it.
unexclude_installed_paths() {
	local target="$1" file tmp
	file="$(kit_exclude_file "$target")"
	[ -n "$file" ] && [ -f "$file" ] || return 0
	tmp="$(mktemp)" || return 1
	kit_exclude_strip "$file" >"$tmp"
	if ! kit_exclude_write "$file" "$tmp"; then
		rm -f "$tmp"
		echo "error: failed to update $file" >&2
		return 1
	fi
	rm -f "$tmp"
}
