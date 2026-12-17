#!/usr/bin/env bash
# Sourced by hooks/agy/* (.agy/hooks/*) -- not run on its own.
#
# Every agy adapter prints at most one JSON object and exits 0: agy does not
# understand the kit's exit-2 + stderr block, and a hook crash may fail open
# or closed (unverified), so no path here may print anything but a verdict.
# Neutral is EMPTY output (live: agy 1.5.18 treats a PreToolUse `{}` as a
# deny); "allow" is never emitted (agy treats it as an automatic
# approval that would bypass the user's permission prompts).
#
# Tree layout this resolves, from the calling wrapper's own location:
#   repo install   <repo>/.agy/hooks/*.sh  -> <repo>/.claude/hooks/*.sh
#   global tree    ~/.gemini/config/agent-kit-hooks/.agy/hooks/*.sh (same shape)
#   kit checkout   <kit>/hooks/agy/*.sh    -> <kit>/hooks/*.sh

# BASH_SOURCE[1] is the wrapper that sourced this file; [0] is this file.
_kit_agy_src="${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}"
KIT_AGY_SCRIPT_DIR="$(cd "$(dirname "${_kit_agy_src}")" 2>/dev/null && pwd)"
KIT_AGY_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
KIT_AGY_TREE_ROOT="$(cd "${KIT_AGY_SCRIPT_DIR}/../.." 2>/dev/null && pwd)"
unset _kit_agy_src

agy_sibling() { # <sibling-basename> -> path of the shared kit core hook
	local cand
	for cand in "${KIT_AGY_TREE_ROOT}/core/$1" "${KIT_AGY_TREE_ROOT}/.claude/hooks/$1" "${KIT_AGY_SCRIPT_DIR}/../$1"; do
		[ -x "${cand}" ] && [ -f "${cand}" ] && {
			printf '%s\n' "${cand}"
			return 0
		}
	done
	return 1
}

agy_core_lib_dir() {
	local cand
	for cand in "${KIT_AGY_TREE_ROOT}/core/lib" "${KIT_AGY_TREE_ROOT}/.claude/hooks/lib" "${KIT_AGY_SCRIPT_DIR}/../lib"; do
		[ -d "${cand}" ] && {
			printf '%s\n' "${cand}"
			return 0
		}
	done
	return 1
}

# agy_global_peer <name> <event> -- 0 when a working GLOBAL install already
# covers this wrapper, so the REPO copy (KIT_GLOBAL_HOOK unset) may stand down.
# The global copy never stands down and never reads a path from the payload:
# a workspace can at worst add a firing, never silence a guard. Every check
# reads $HOME (or the invoking agy process's --gemini-dir) only and ANY doubt
# or exception returns 1 (fire):
#  - HOME is set, non-empty and absolute (no fallback: agy may have read another);
#  - if any invoking agy ancestor (walking to PID 1 within the same HOME)
#    passed --gemini-dir <dir> pointing elsewhere (e.g. T3 Code's isolated
#    userdata dir), check <dir>/config/hooks.json instead of blindly trusting
#    ~/.gemini/config/hooks.json (a symlink there is accepted only when it
#    resolves to the non-symlink ~/.gemini/config/hooks.json; if absent,
#    return 1 so the repo copy fires);
#  - the active hooks.json parses as strictly as Go (no NaN/Infinity/out-of-range
#    numbers/BOM) and has no two keys equal after casefold at ANY level (Go
#    matches struct keys case-insensitively; this also covers a top-level case
#    variant of the kit key, so do not narrow it to the kit key only);
#  - its eshu-agent-kit-global key deep-equals the WHOLE generated global key
#    (every event, group, matcher, command, timeout, no extra member such as
#    `enabled`), rebuilt here from the kit template; scripts/lib/install-hooks-agy.sh
#    builds the same strings and uninstall deep-compares them, pinned by test 10;
#  - the global tree has executable .agy/hooks/<name>.sh and .claude/hooks/<name>.sh
#    and readable lib/agy-root.sh and lib/agy-translate.py (symlinks into the
#    kit are the design and are accepted).
agy_global_peer() {
	python3 -I -c '
import copy, json, os, re, shlex, subprocess, sys
name, mine = sys.argv[1:3]
def pairs(items):
    keys = [k.casefold() for k, _ in items]
    if len(keys) != len(set(keys)):
        raise ValueError("case-folded duplicate key")
    return dict(items)
def strict(path):
    with open(path, encoding="utf-8") as fh:
        d = json.load(fh, parse_int=float, object_pairs_hook=pairs)
    json.dumps(d, allow_nan=False)
    return d
def _proc_parent_argv(pid):
    try:
        with open("/proc/%d/stat" % pid, "rb") as fh:
            stat = fh.read()
        end = stat.rfind(b")")
        if end < 0:
            return 0, []
        fields = stat[end + 2:].split()
        ppid = int(fields[1]) if len(fields) > 1 else 0
        with open("/proc/%d/cmdline" % pid, "rb") as fh:
            raw = fh.read()
        argv = [p.decode("utf-8", "replace") for p in raw.split(b"\x00") if p]
        return ppid, argv
    except OSError:
        pass
    try:
        r = subprocess.run(["ps", "-o", "ppid=,args=", "-p", str(pid)],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2)
        if r.returncode != 0:
            return 0, []
        line = r.stdout.decode("utf-8", "replace").strip()
        m = re.match(r"(\d+)\s+(.*)", line, re.S)
        if not m:
            return 0, []
        ppid, args_s = int(m.group(1)), m.group(2)
        try:
            argv = shlex.split(args_s)
        except ValueError:
            argv = args_s.split()
        return ppid, argv
    except Exception:
        return 0, []
def _gemini_dir_from_argv(argv):
    for i in range(1, len(argv)):
        tok = argv[i]
        if tok == "--gemini-dir" and i + 1 < len(argv):
            return argv[i + 1]
        if tok.startswith("--gemini-dir="):
            return tok.split("=", 1)[1]
    return ""
def _proc_home(pid):
    try:
        with open("/proc/%d/environ" % pid, "rb") as fh:
            for item in fh.read().split(b"\x00"):
                if item.startswith(b"HOME="):
                    return item[5:].decode("utf-8", "replace")
    except OSError:
        return None
    return None
def _invoking_gemini_dir(cur_home):
    pw_dir = ""
    try:
        import pwd
        pw_dir = pwd.getpwuid(os.getuid()).pw_dir
    except Exception:
        pass
    hermetic_home = bool(pw_dir and os.path.realpath(cur_home) != os.path.realpath(pw_dir)
                         and not os.path.realpath(cur_home).startswith(os.path.realpath(pw_dir) + os.sep))
    pid = os.getppid()
    seen = set()
    for _ in range(64):
        if pid <= 1 or pid in seen:
            break
        seen.add(pid)
        ppid, argv = _proc_parent_argv(pid)
        gdir = _gemini_dir_from_argv(argv)
        if gdir:
            ph = _proc_home(pid)
            if ph is not None:
                if ph == cur_home:
                    return gdir
            else:
                if hermetic_home and os.path.realpath(gdir).startswith(os.path.realpath(pw_dir) + os.sep):
                    pid = ppid
                    continue
                return gdir
        pid = ppid
    return ""
try:
    home = os.environ.get("HOME") or ""
    if not os.path.isabs(home):
        raise SystemExit(1)
    default_gemini = os.path.join(home, ".gemini")
    default_path = os.path.join(default_gemini, "config", "hooks.json")
    tree = os.path.join(default_gemini, "config", "agent-kit-hooks")
    gdir = _invoking_gemini_dir(home)
    if gdir:
        if not os.path.isabs(gdir):
            raise SystemExit(1)
        if os.path.realpath(gdir) == os.path.realpath(default_gemini):
            path = default_path
            if os.path.islink(path) or not os.path.isfile(path):
                raise SystemExit(1)
        else:
            active_path = os.path.join(gdir, "config", "hooks.json")
            if os.path.islink(active_path):
                if (os.path.islink(default_path) or not os.path.isfile(default_path)
                        or os.path.realpath(active_path) != os.path.realpath(default_path)):
                    raise SystemExit(1)
                path = default_path
            elif os.path.isfile(active_path):
                path = active_path
            else:
                raise SystemExit(1)
    else:
        path = default_path
        if os.path.islink(path) or not os.path.isfile(path):
            raise SystemExit(1)
    want = copy.deepcopy(strict(os.path.join(os.path.dirname(os.path.realpath(mine)), "hooks.json"))["eshu-agent-kit"])
    for groups in want.values():
        for g in groups:
            for hd in g["hooks"] if isinstance(g.get("hooks"), list) else [g]:
                base = re.search(r"/([A-Za-z0-9_-]+\.sh)", hd["command"]).group(1)
                hd["command"] = "h=%s; [ -x \"$h\" ] || exit 0; KIT_GLOBAL_HOOK=1 exec \"$h\"" % shlex.quote(os.path.join(tree, ".agy", "hooks", base))
    if strict(path).get("eshu-agent-kit-global") != want:
        raise SystemExit(1)
    core_dir = "core" if os.path.isdir(os.path.join(tree, "core")) else ".claude/hooks"
    if name != "session-start":
        for rel in (".agy/hooks/" + name + ".sh", core_dir + "/" + name + ".sh"):
            f = os.path.join(tree, rel)
            if not (os.path.isfile(f) and os.access(f, os.X_OK)):
                raise SystemExit(1)
    else:
        f = os.path.join(tree, ".agy/hooks/session-start.sh")
        if not (os.path.isfile(f) and os.access(f, os.X_OK)):
            raise SystemExit(1)
    for rel in (".agy/hooks/lib/agy-root.sh", ".agy/hooks/lib/agy-translate.py", ".agy/hooks/lib/agy-state.py"):
        f = os.path.join(tree, rel)
        if not (os.path.isfile(f) and os.access(f, os.R_OK)):
            raise SystemExit(1)
    kit_lib = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(mine))), "lib")
    if os.path.isdir(kit_lib):
        for entry in os.listdir(kit_lib):
            if os.path.isfile(os.path.join(kit_lib, entry)):
                f = os.path.join(tree, core_dir, "lib", entry)
                if not (os.path.isfile(f) and os.access(f, os.R_OK)):
                    raise SystemExit(1)
    raise SystemExit(0)
except SystemExit:
    raise
except Exception:
    raise SystemExit(1)
' "$1" "${KIT_AGY_SCRIPT_DIR}/$1.sh" 2>/dev/null
}

# _agy_pipeline <name> <kind> <event> <payload> -- sets `verdict` (the caller's
# local) or leaves it empty for neutral.
_agy_pipeline() {
	local name="$1" kind="$2" event="$3" payload="$4" sib="" in tmp rc core_lib state_dir
	command -v python3 >/dev/null 2>&1 || return 0
	if [ "${kind}" != "session-start" ]; then
		sib="$(agy_sibling "${name}.sh")" || return 0
	fi
	# Repo copy only: stand down beside a working global install. skill-nudge is
	# the one wrapper whose copies differ (the global one skips a repo
	# .agents/nudge-table.sh), so it still runs and the sibling exits at once
	# unless that table exists.
	if [ "${KIT_GLOBAL_HOOK:-}" != "1" ] && agy_global_peer "${name}"; then
		[ "${name}" = skill-nudge ] || return 0
		export KIT_GLOBAL_PEER=1
	fi
	core_lib="$(agy_core_lib_dir 2>/dev/null || true)"
	state_dir="$(printf '%s' "${payload}" | python3 -I -B -c '
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("agy_state", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
try:
    d = json.loads(sys.stdin.read())
except Exception:
    raise SystemExit(0)
if isinstance(d, dict) and d.get("conversationId"):
    print(mod.resolve_state_dir(d))
' "${KIT_AGY_LIB_DIR}/agy-state.py" 2>/dev/null)" || state_dir=""
	export KIT_HARNESS=agy
	[ -n "${state_dir}" ] && export KIT_STATE_DIR="${state_dir}"
	[ -n "${core_lib}" ] && export KIT_CORE_LIB_DIR="${core_lib}"
	in="$(printf '%s' "${payload}" | python3 -I -B "${KIT_AGY_LIB_DIR}/agy-translate.py" in "${kind}" 2>/dev/null)" || return 0
	[ -n "${in}" ] || return 0
	tmp="$(mktemp -d 2>/dev/null)" || return 0
	printf '%s' "${in}" >"${tmp}/in"
	: >"${tmp}/out"
	: >"${tmp}/err"
	rc=0
	if [ -n "${sib}" ]; then
		# For goal-refresh on non-new-turn invocations, skip running goal-refresh.sh
		# (avoid unnecessary work), still draining outbox & checking drift in build_out.
		if [ "${kind}" != "goal-refresh" ] || [[ "${in}" == *'"_agy_new_turn": true'* ]]; then
			printf '%s' "${in}" | "${sib}" >"${tmp}/out" 2>"${tmp}/err"
			rc=$?
		fi
	fi
	verdict="$(KIT_AGY_IN="${tmp}/in" python3 -I -B "${KIT_AGY_LIB_DIR}/agy-translate.py" out "${kind}" "${rc}" "${tmp}/out" "${tmp}/err" 2>/dev/null)"
	rm -rf "${tmp}"
	return 0
}

# agy_run <name> <kind> <event> -- the single exit path of every wrapper.
agy_run() {
	local verdict="" payload
	payload="$(cat 2>/dev/null)" || payload=""
	_agy_pipeline "$1" "$2" "$3" "${payload}" || true
	case "${verdict}" in
	"{}") ;;
	"{"*) printf '%s\n' "${verdict}" ;;
	*) ;;
	esac
	exit 0
}
