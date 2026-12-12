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
	oid="$(kit_git hash-object --no-filters --stdin <"$path" 2>/dev/null)" || return 1
	[ -n "$oid" ] || return 1
	while read -r boid bpat || [ -n "$boid" ]; do
		if [ "$boid" = "$oid" ] && [ "$bpat" = "$pat" ]; then
			return 0
		fi
	done < <(printf '%s\n' "$blobs")
	return 1
}

# kit_blob_owned_at <path> -- kit_blob_owned with the target-relative
# path derived from a copied location's suffix, for callers holding
# only the installed path (uninstall after an in-place kit upgrade).
kit_blob_owned_at() {
	local rel
	case "$1" in
	*/.agents/agents/*) rel=".agents/agents/$(basename "$1")" ;;
	*/.agents/hooks.json) rel=".agents/hooks.json" ;;
	*/.muse/hooks.json) rel=".muse/hooks.json" ;;
	*) return 1 ;;
	esac
	kit_blob_owned "$1" "$rel"
}

# Print blob comment lines for <merged> patterns: hash a regular file
# backing the pattern in any worktree, else keep its recorded hash.
# Only copied locations can hold a kit-owned regular file, so symlink-
# only patterns skip every stat and ownership probe. Every worktree is
# probed (mixed kit versions each contribute their hash), live files
# are hashed in one git call, and recorded hashes are also kept when
# an unenumerable worktree may still hold an older copy.
kit_exclude_collect_blobs() {
	local target="$1" merged="$2" oldblobs="$3" pat rel trel root p boid bpat
	local roots="" preserve=0 tmpdir rc=0
	if [ -n "$target" ]; then
		if [ "${KIT_ROOTS_FOR:-}" != "$target" ]; then kit_worktree_roots "$target"; fi
		roots="${KIT_ROOTS:-}"
		preserve="${KIT_PRESERVE_UNSEEN:-0}"
		[ -n "$roots" ] || roots="$(kit_canon_dir "$target" 2>/dev/null || printf '%s' "$target")"
	fi
	tmpdir="$(mktemp -d)" || return 1
	touch "$tmpdir/cand" "$tmpdir/paths" "$tmpdir/copied" "$tmpdir/found" "$tmpdir/unfound" "$tmpdir/out"
	while IFS= read -r pat || [ -n "$pat" ]; do
		case "$pat" in
		*/ | '') continue ;;
		*/.agents/hooks.json | */.muse/hooks.json | */.agents/agents/*) ;;
		*)
			if [ "$preserve" = 1 ]; then printf '%s\n' "$pat" >>"$tmpdir/unfound"; fi
			continue
			;;
		esac
		rel="$(kit_unescape_path "${pat#/}")"
		trel="${rel#"${KIT_BLOBS_PREFIX:-}"}"
		case "$trel" in
		.agents/hooks.json | .muse/hooks.json | .agents/agents/*) ;;
		*)
			if [ "$preserve" = 1 ]; then printf '%s\n' "$pat" >>"$tmpdir/unfound"; fi
			continue
			;;
		esac
		printf '%s\n' "$pat" >>"$tmpdir/copied"
		if [ -n "$roots" ]; then
			while IFS= read -r root || [ -n "$root" ]; do
				[ -n "$root" ] || continue
				p="$root/$rel"
				if [ -f "$p" ] && [ ! -L "$p" ]; then
					printf '%s\t%s\n' "$pat" "$p" >>"$tmpdir/cand"
					printf '%s\n' "$p" >>"$tmpdir/paths"
				fi
			done < <(printf '%s' "$roots")
		fi
	done <"$merged"
	if [ -s "$tmpdir/paths" ]; then
		if ! kit_git hash-object --no-filters --stdin-paths <"$tmpdir/paths" >"$tmpdir/oids" 2>/dev/null ||
			[ "$(grep -c '' "$tmpdir/oids")" != "$(grep -c '' "$tmpdir/paths")" ]; then
			while IFS= read -r p || [ -n "$p" ]; do
				kit_git hash-object --no-filters --stdin <"$p" 2>/dev/null || printf '\n'
			done <"$tmpdir/paths" >"$tmpdir/oids"
		fi
		paste "$tmpdir/oids" "$tmpdir/cand" >"$tmpdir/raw"
		awk 'BEGIN { FS = "\t" } !seen[$1 FS $2]++' "$tmpdir/raw" >"$tmpdir/uniq"
		# Prove ownership once per distinct content hash: for a
		# copied location the proof depends only on content and
		# pattern, so one representative stands for every root
		# holding those bytes. A consumer replacement kept alive
		# by a sibling is never recorded as the kit blob.
		while IFS="$(printf '\t')" read -r boid bpat p || [ -n "$boid" ]; do
			[ -n "$boid" ] && [ -n "$bpat" ] || continue
			rel="$(kit_unescape_path "${bpat#/}")"
			trel="${rel#"${KIT_BLOBS_PREFIX:-}"}"
			if kit_owned_at "$p" "$trel"; then
				printf '# eshu-agent-kit:blob %s %s\n' "$boid" "$bpat" >>"$tmpdir/out"
				printf '%s\n' "$bpat" >>"$tmpdir/found"
			fi
		done <"$tmpdir/uniq"
	fi
	while IFS= read -r pat || [ -n "$pat" ]; do
		[ -n "$pat" ] || continue
		grep -F -x -q -- "$pat" "$tmpdir/found" || printf '%s\n' "$pat" >>"$tmpdir/unfound"
	done <"$tmpdir/copied"
	if [ -s "$oldblobs" ]; then
		cat "$tmpdir/unfound" >"$tmpdir/wantold"
		if [ "$preserve" = 1 ]; then cat "$tmpdir/found" >>"$tmpdir/wantold"; fi
		if [ -s "$tmpdir/wantold" ]; then
			while read -r boid bpat || [ -n "$boid" ]; do
				if grep -F -x -q -- "$bpat" "$tmpdir/wantold"; then
					printf '# eshu-agent-kit:blob %s %s\n' "$boid" "$bpat" >>"$tmpdir/out"
				fi
			done <"$oldblobs"
		fi
	fi
	LC_ALL=C sort -u "$tmpdir/out" || rc=$?
	rm -rf "$tmpdir"
	return "$rc"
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
