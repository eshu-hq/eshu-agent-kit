# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
# Disk scan for exact kit-owned entries (#206). Sourced by
# install-exclude.sh; split out to keep both files under the cap.
# shellcheck shell=bash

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
	local target="$1" rel="$2" dir e
	dir="$target/$rel"
	[ -d "$dir" ] || return 0
	for e in "$dir"/*; do
		[ -e "$e" ] || [ -L "$e" ] || continue
		if kit_owned_at "$e" "$rel/$(basename "$e")"; then
			kit_exclude_emit "$target" "$e"
		fi
	done
}

# True only when .agents/hooks.json deep-equals a kit-only document:
# exactly the kit key with the generated value, no consumer content.
kit_hooks_json_kit_only() {
	local path="$1" tpl="$2/hooks/agy/hooks.json"
	[ -f "$path" ] && [ ! -L "$path" ] && [ -f "$tpl" ] || return 1
	command -v python3 >/dev/null 2>&1 || return 1
	KIT_HOOK_KEY="${KIT_HOOK_KEY:-}" python3 - "$path" "$tpl" <<'PYEOF'
import copy, json, os, re, shlex, sys
path, tpl = sys.argv[1:3]
def no_dupes(pairs):
    if len(pairs) != len(set(k for k, _ in pairs)):
        raise ValueError("dup")
    return dict(pairs)
try:
    data = json.loads(open(path, "rb").read().decode("utf-8"), object_pairs_hook=no_dupes)
    tmpl = json.load(open(tpl))
except Exception:
    sys.exit(1)
TKEY = "eshu-agent-kit"
base = (os.environ.get("KIT_HOOK_KEY") or TKEY).strip() or TKEY
if not isinstance(data, dict) or list(data) != [base] or TKEY not in tmpl:
    sys.exit(1)
def handlers(key):
    for groups in key.values():
        if isinstance(groups, list):
            for g in groups:
                if isinstance(g, dict):
                    yield from (g["hooks"] if isinstance(g.get("hooks"), list) else [g])
def want(legacy):
    key = copy.deepcopy(tmpl[TKEY])
    fb = "{ printf %s; exit 0; }" % shlex.quote("{}") if legacy else "exit 0"
    for h in handlers(key):
        m = re.search(r"/([A-Za-z0-9_-]+\.sh)", str(h.get("command", "")))
        if not m:
            sys.exit(1)
        h["command"] = "h=%s; [ -x \"$h\" ] || %s; exec \"$h\"" % (shlex.quote("../.agy/hooks/" + m.group(1)), fb)
    return key
sys.exit(0 if data[base] in (want(False), want(True)) else 1)
PYEOF
}

# Print recorded "<oid> <pattern>" pairs from the block for <key>.
# Blob lines are comments inside the block, never pattern lines.
kit_exclude_block_blobs() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_START="$KIT_EXCLUDE_START" KIT_EXCLUDE_STOP="$KIT_EXCLUDE_STOP" \
		KIT_EXCLUDE_KEY="$2" awk '
		BEGIN { inside = 0; sp = ENVIRON["KIT_EXCLUDE_START"]
			ep = ENVIRON["KIT_EXCLUDE_STOP"]; key = ENVIRON["KIT_EXCLUDE_KEY"]
			bp = "# eshu-agent-kit:blob " }
		index($0, sp) == 1 { k = substr($0, length(sp) + 1)
			inside = (k == key); next }
		index($0, ep) == 1 { inside = 0; next }
		inside && index($0, bp) == 1 { print substr($0, length(bp) + 1) }
	' "$1"
}

# True when a regular file's current blob hash is the hash recorded
# for its pattern when the kit installed it. A consumer-written or
# user-edited file has a different hash, so it stays visible; an
# untouched file from an older kit version still matches, so a
# partial reinstall after a kit upgrade stays clean.
kit_blob_owned() {
	local path="$1" rel="$2" target file prefix key pat oid boid bpat blobs=""
	[ -f "$path" ] && [ ! -L "$path" ] || return 1
	if [ -n "${KIT_BLOBS_FILE:-}" ] && [ -f "$KIT_BLOBS_FILE" ]; then
		blobs="$(cat "$KIT_BLOBS_FILE")"
		prefix="${KIT_BLOBS_PREFIX:-}"
	else
		target="${path%"/$rel"}"
		file="$(kit_exclude_file "$target")"
		[ -n "$file" ] || return 1
		prefix="$(kit_exclude_prefix "$target")"
		key="$(kit_exclude_key "$prefix")"
		blobs="$(kit_exclude_block_blobs "$file" "$key")"
	fi
	[ -n "$blobs" ] || return 1
	pat="/$(kit_escape_path "$prefix$rel")"
	oid="$(kit_git -C "$(dirname "$path")" hash-object -- "$path" 2>/dev/null)" || return 1
	[ -n "$oid" ] || return 1
	while read -r boid bpat || [ -n "$boid" ]; do
		if [ "$boid" = "$oid" ] && [ "$bpat" = "$pat" ]; then
			return 0
		fi
	done < <(printf '%s\n' "$blobs")
	return 1
}

# Print blob comment lines for <merged> patterns: hash a regular file
# backing the pattern in any worktree, else keep its recorded hash.
kit_exclude_collect_blobs() {
	local target="$1" merged="$2" oldblobs="$3" pat rel trel root p oid boid bpat found roots
	roots=""
	if [ -n "$target" ]; then
		kit_worktree_roots "$target"
		roots="${KIT_ROOTS:-}"
		[ -n "$roots" ] || roots="$(kit_canon_dir "$target" 2>/dev/null || printf '%s' "$target")"
	fi
	while IFS= read -r pat || [ -n "$pat" ]; do
		case "$pat" in */ | '') continue ;; esac
		found=0
		if [ -n "$roots" ]; then
			rel="$(kit_unescape_path "${pat#/}")"
			trel="${rel#"${KIT_BLOBS_PREFIX:-}"}"
			while IFS= read -r root || [ -n "$root" ]; do
				[ -n "$root" ] || continue
				p="$root/$rel"
				# Only hash a file proved kit-owned at that root, so a
				# consumer replacement kept alive by a sibling is never
				# recorded as the kit blob for this pattern.
				if [ -f "$p" ] && [ ! -L "$p" ] && kit_owned_at "$p" "$trel"; then
					oid="$(kit_git -C "$root" hash-object -- "$p" 2>/dev/null)" || oid=""
					if [ -n "$oid" ]; then
						printf '# eshu-agent-kit:blob %s %s\n' "$oid" "$pat"
						found=1
					fi
					break
				fi
			done < <(printf '%s' "$roots")
		fi
		if [ "$found" = 0 ] && [ -s "$oldblobs" ]; then
			while read -r boid bpat || [ -n "$boid" ]; do
				if [ "$bpat" = "$pat" ]; then
					printf '# eshu-agent-kit:blob %s %s\n' "$boid" "$bpat"
				fi
			done <"$oldblobs"
		fi
	done <"$merged" | LC_ALL=C sort -u
}

# kit_owned_at <path> <target-rel> -- ownership proof matching how
# install.sh delivers that location: symlink-only everywhere except
# .agents/agents (copied) and the two generated hooks.json documents.
# A regular file at a symlink-only path is a preserved consumer file,
# never kit-owned, even if byte-identical. A copied file is owned
# when it matches this kit or the blob hash recorded at install time,
# so a kit upgrade stays clean while an edited copy becomes visible.
kit_owned_at() {
	local path="$1" rel="$2" kit base
	case "$rel" in
	.agents/hooks.json)
		kit="$(kit_exclude_kit_dir)"
		kit_hooks_json_kit_only "$path" "$kit" || kit_blob_owned "$path" "$rel"
		;;
	.muse/hooks.json)
		kit="$(kit_exclude_kit_dir)"
		[ -f "$path" ] && [ ! -L "$path" ] && { cmp -s "$path" "$kit/hooks/muse/hooks.json" || kit_blob_owned "$path" "$rel"; }
		;;
	.agents/agents/*)
		if [ -L "$path" ]; then
			kit_exclude_owned "$path" ""
			return $?
		fi
		kit="$(kit_exclude_kit_dir)"
		base="$(basename "$path")"
		kit_exclude_owned "$path" "$kit/agents/$base" || kit_blob_owned "$path" "$rel"
		;;
	*)
		[ -L "$path" ] || [ -d "$path" ] || return 1
		kit_exclude_owned "$path" ""
		;;
	esac
}

kit_scan_file() {
	local target="$1" rel="$2" path
	path="$target/$rel"
	[ -e "$path" ] || [ -L "$path" ] || return 0
	if kit_owned_at "$path" "$rel"; then
		printf '%s\n' "$rel"
	fi
}

kit_part_enabled() { # <part> <parts> -- empty/all parts enables every part
	case " $2 " in
	*" all "* | *" $1 "*) return 0 ;;
	esac
	[ -z "${2// /}" ]
}

# kit_installed_entries <target> [parts] -- exact owned paths on disk.
# With parts given, only that part's trees are probed (#206 P3-2).
kit_installed_entries() {
	local target="$1" parts="${2-${KIT_EXCLUDE_PARTS:-all}}"
	[ -d "$target" ] || return 0
	if kit_part_enabled skills "$parts"; then
		kit_scan_tree "$target" .agents/skills
		kit_scan_tree "$target" .claude/skills
		kit_scan_tree "$target" .codex/skills
	fi
	if kit_part_enabled agents "$parts"; then
		kit_scan_tree "$target" .agents/agents
		kit_scan_tree "$target" .claude/agents
		kit_scan_tree "$target" .codex/agents
		kit_scan_tree "$target" .cursor/agents
		kit_scan_tree "$target" .agy/agents
		kit_scan_tree "$target" .opencode/agent
		kit_scan_file "$target" .agents/roles.json
		kit_scan_file "$target" scripts/agent-roles.py
	fi
	if kit_part_enabled hooks "$parts"; then
		kit_scan_tree "$target" .claude/hooks
		kit_scan_tree "$target" .claude/hooks/lib
		kit_scan_tree "$target" .codex/hooks
		kit_scan_tree "$target" .cursor/hooks
		kit_scan_tree "$target" .agy/hooks
		kit_scan_tree "$target" .agy/hooks/lib
		kit_scan_tree "$target" .muse/hooks
		kit_scan_tree "$target" .muse/hooks/lib
		kit_scan_file "$target" .agents/hooks.json
		kit_scan_file "$target" .muse/hooks.json
		kit_scan_file "$target" scripts/check-docs-stale.sh
		kit_scan_file "$target" scripts/watch-pr.sh
		kit_scan_file "$target" scripts/cross-review.sh
	fi
	if kit_part_enabled rules "$parts"; then
		kit_scan_tree "$target" .claude/rules
		kit_scan_file "$target" scripts/claude-rules-lint.sh
	fi
}
