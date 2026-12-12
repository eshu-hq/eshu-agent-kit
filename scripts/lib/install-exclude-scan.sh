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

kit_scan_file() {
	local target="$1" rel="$2" src="${3:-}" path kit
	path="$target/$rel"
	[ -e "$path" ] || [ -L "$path" ] || return 0
	if [ "$rel" = ".agents/hooks.json" ]; then
		kit="$(kit_exclude_kit_dir)"
		if kit_hooks_json_kit_only "$path" "$kit"; then
			printf '%s\n' "$rel"
		fi
		return 0
	fi
	if kit_exclude_owned "$path" "$src"; then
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
	local target="$1" parts="${2-${KIT_EXCLUDE_PARTS:-all}}" kit
	kit="$(kit_exclude_kit_dir)"
	[ -d "$target" ] || return 0
	if kit_part_enabled skills "$parts"; then
		kit_scan_tree "$target" .agents/skills
		kit_scan_tree "$target" .claude/skills
		kit_scan_tree "$target" .codex/skills
	fi
	if kit_part_enabled agents "$parts"; then
		kit_scan_tree "$target" .agents/agents "$kit/agents"
		kit_scan_tree "$target" .claude/agents "$kit/.claude/agents"
		kit_scan_tree "$target" .codex/agents "$kit/.codex/agents"
		kit_scan_tree "$target" .cursor/agents "$kit/.cursor/agents"
		kit_scan_tree "$target" .agy/agents "$kit/.agy/agents"
		kit_scan_tree "$target" .opencode/agent "$kit/.opencode/agent"
		kit_scan_file "$target" .agents/roles.json "$kit/agents/roles.json"
		kit_scan_file "$target" scripts/agent-roles.py "$kit/agents/agent-roles.py"
	fi
	if kit_part_enabled hooks "$parts"; then
		kit_scan_tree "$target" .claude/hooks "$kit/hooks"
		kit_scan_tree "$target" .claude/hooks/lib "$kit/hooks/lib"
		kit_scan_tree "$target" .codex/hooks "$kit/hooks/codex"
		kit_scan_tree "$target" .cursor/hooks "$kit/hooks/cursor"
		kit_scan_tree "$target" .agy/hooks "$kit/hooks/agy"
		kit_scan_tree "$target" .agy/hooks/lib "$kit/hooks/agy/lib"
		kit_scan_tree "$target" .muse/hooks "$kit/hooks/muse"
		kit_scan_tree "$target" .muse/hooks/lib "$kit/hooks/muse/lib"
		kit_scan_file "$target" .agents/hooks.json
		kit_scan_file "$target" .muse/hooks.json "$kit/hooks/muse/hooks.json"
		kit_scan_file "$target" scripts/check-docs-stale.sh "$kit/scripts/check-docs-stale.sh"
		kit_scan_file "$target" scripts/watch-pr.sh "$kit/scripts/watch-pr.sh"
		kit_scan_file "$target" scripts/cross-review.sh "$kit/scripts/cross-review.sh"
	fi
	if kit_part_enabled rules "$parts"; then
		kit_scan_tree "$target" .claude/rules "$kit/rules"
		kit_scan_file "$target" scripts/claude-rules-lint.sh "$kit/scripts/claude-rules-lint.sh"
	fi
}
