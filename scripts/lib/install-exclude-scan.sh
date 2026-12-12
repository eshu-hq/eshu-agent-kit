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

# True only when .muse/hooks.json is a kit-only document, in any kit
# version: exactly a "hooks" object whose every command execs a
# .muse/hooks/*.sh wrapper. install.sh copies this file once and
# preserves it afterwards, so byte-compare against an upgraded kit
# would wrongly unhide the preserved copy; shape, not bytes, proves it.
kit_muse_hooks_json_kit_only() {
	local path="$1"
	[ -f "$path" ] && [ ! -L "$path" ] || return 1
	command -v python3 >/dev/null 2>&1 || return 1
	python3 - "$path" <<'PYEOF'
import json, re, sys
try:
    data = json.loads(open(sys.argv[1], "rb").read().decode("utf-8"))
except Exception:
    sys.exit(1)
cmd = re.compile(r'^r=\$\(git rev-parse --show-toplevel 2>/dev/null\) \|\| exit 0; exec "\$r/\.muse/hooks/[A-Za-z0-9_-]+\.sh"$')
ok = isinstance(data, dict) and list(data) == ["hooks"] and isinstance(data["hooks"], dict) and bool(data["hooks"])
if ok:
    for groups in data["hooks"].values():
        if not isinstance(groups, list) or not groups:
            ok = False
            break
        for g in groups:
            hs = g.get("hooks") if isinstance(g, dict) else None
            if not isinstance(hs, list) or not hs or not set(g) <= {"matcher", "hooks"}:
                ok = False
                break
            for h in hs:
                if not isinstance(h, dict) or not set(h) <= {"type", "command"} or h.get("type") != "command" or not cmd.match(str(h.get("command", ""))):
                    ok = False
                    break
            if not ok:
                break
        if not ok:
            break
sys.exit(0 if ok else 1)
PYEOF
}

# Print the kit root a sibling agent symlink in <target> was installed
# from, proved by kit-only files at an ancestor of its resolved target.
kit_installing_kit_root() {
	local target="$1" base="$2" cand link raw dir d i
	for cand in ".claude/agents/$base" ".agy/agents/$base" ".cursor/agents/$base" ".opencode/agent/$base"; do
		link="$target/$cand"
		[ -L "$link" ] || continue
		raw="$(readlink "$link")" || continue
		case "$raw" in
		/*) dir="$(dirname "$raw")" ;;
		*) dir="$(dirname "$link")/$(dirname "$raw")" ;;
		esac
		[ -d "$dir" ] || continue
		d="$(cd "$dir" 2>/dev/null && pwd -P)" || continue
		i=0
		while [ "$i" -lt 8 ]; do
			if [ -f "$d/install.sh" ] && [ -f "$d/scripts/lib/install-exclude.sh" ]; then
				printf '%s\n' "$d"
				return 0
			fi
			[ "$d" = / ] && break
			d="$(dirname "$d")"
			i=$((i + 1))
		done
	done
	return 1
}

# kit_owned_at <path> <target-rel> -- ownership proof matching how
# install.sh delivers that location: symlink-only everywhere except
# .agents/agents (copied) and the two generated hooks.json documents.
# A regular file at a symlink-only path is a preserved consumer file,
# never kit-owned, even if byte-identical. A copied agent file is
# owned when it byte-matches this kit or the kit that installed it
# (found via a sibling symlink), so a kit upgrade stays clean while a
# user-edited copy becomes visible again.
kit_owned_at() {
	local path="$1" rel="$2" kit base target oldkit
	case "$rel" in
	.agents/hooks.json)
		kit="$(kit_exclude_kit_dir)"
		kit_hooks_json_kit_only "$path" "$kit"
		;;
	.muse/hooks.json) kit_muse_hooks_json_kit_only "$path" ;;
	.agents/agents/*)
		if [ -L "$path" ]; then
			kit_exclude_owned "$path" ""
			return $?
		fi
		kit="$(kit_exclude_kit_dir)"
		base="$(basename "$path")"
		if kit_exclude_owned "$path" "$kit/agents/$base"; then
			return 0
		fi
		target="${path%"/$rel"}"
		oldkit="$(kit_installing_kit_root "$target" "$base" 2>/dev/null || true)"
		[ -n "$oldkit" ] && [ -f "$oldkit/agents/$base" ] && cmp -s "$path" "$oldkit/agents/$base"
		;;
	*) kit_exclude_owned "$path" "" ;;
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
