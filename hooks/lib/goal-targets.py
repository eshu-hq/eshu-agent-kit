#!/usr/bin/env python3
"""Mechanical DONE target verifier for goal files (`TARGETS:` leading metadata).

Subcommand: gate GOAL_FILE --cwd DIR [--sidecar PATH]
Env: CLAUDE_GOAL_TARGET_CALL_TIMEOUT (5.0), CLAUDE_GOAL_TARGET_TOTAL_TIMEOUT (15.0),
CLAUDE_GOAL_CHECKS_FILE (owner-only allowlist JSON path).
"""
import contextlib, json, math, os, re, signal, stat, subprocess, sys, time
from typing import Dict, List, Optional, Tuple


def _env_timeout(name: str, default: float) -> float:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        val = float(raw)
    except ValueError:
        return default
    return val if math.isfinite(val) and val > 0 else default


CALL_TIMEOUT = _env_timeout("CLAUDE_GOAL_TARGET_CALL_TIMEOUT", 5.0)
TOTAL_TIMEOUT = _env_timeout("CLAUDE_GOAL_TARGET_TOTAL_TIMEOUT", 15.0)

PR_RE = re.compile(r"^pr:(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)#)?([1-9][0-9]*)=(open|merged|closed)$")
ISSUE_RE = re.compile(r"^issue:(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)#)?([1-9][0-9]*)=(open|closed)$")
FILE_RE = re.compile(r"^file:([A-Za-z0-9._/+-]+)$")
BRANCH_RE = re.compile(r"^branch:([A-Za-z0-9._/-]+)$")
GIT_RE = re.compile(r"^git:(clean|pushed)$")
CHECK_RE = re.compile(r"^check:([A-Za-z0-9][A-Za-z0-9._-]{0,63})$")


def extract_target_lines(goal_file: str) -> List[str]:
    """Return raw values after 'TARGETS:' from the leading metadata block."""
    with open(goal_file, encoding="utf-8", errors="replace") as fh:
        lines = fh.read().splitlines()
    found: List[str] = []
    seen_session = False
    seen_done = False
    for line in lines:
        stripped = line.lstrip()
        if not stripped:
            continue
        low = stripped.lower()
        if low.startswith("targets:"):
            found.append(stripped.split(":", 1)[1])
            continue
        if low.startswith("consent:"):
            continue
        if stripped.startswith("SESSION:"):
            if seen_session:
                break
            seen_session = True
            continue
        if stripped.startswith("DONE") or stripped.startswith("done"):
            if seen_done:
                break
            seen_done = True
            continue
        break
    return found


def _is_control_relpath(rel: str) -> bool:
    norm = os.path.normpath(rel)
    parts = [p.casefold() for p in norm.split(os.sep) if p and p != "."]
    for i in range(len(parts) - 1):
        if parts[i] == ".claude" and parts[i + 1].startswith("active-goal"):
            return True
    return False


def _is_inside_dir(parent_real: str, candidate_path: str) -> bool:
    try:
        return os.path.commonpath([parent_real, candidate_path]) == parent_real
    except ValueError:
        return False


def parse_token(tok: str) -> Tuple[Optional[Tuple], Optional[str]]:
    """Validate one target token. Returns (parsed_tuple, error_message)."""
    m = PR_RE.match(tok)
    if m:
        repo, num, expected = m.groups()
        if repo and repo.startswith("-"):
            return None, "invalid repo name"
        return ("pr", tok, repo or "", num, expected), None

    m = ISSUE_RE.match(tok)
    if m:
        repo, num, expected = m.groups()
        if repo and repo.startswith("-"):
            return None, "invalid repo name"
        return ("issue", tok, repo or "", num, expected), None

    m = FILE_RE.match(tok)
    if m:
        rel = m.group(1)
        if rel.startswith(("/", "-")) or ".." in rel.split("/"):
            return None, "disallowed file path"
        if _is_control_relpath(rel):
            return None, "control file not allowed"
        return ("file", tok, rel), None

    m = BRANCH_RE.match(tok)
    if m:
        name = m.group(1)
        if name.startswith(("-", "/")) or name.endswith("/") or ".." in name:
            return None, "disallowed branch name"
        return ("branch", tok, name), None

    m = GIT_RE.match(tok)
    if m:
        return ("git", tok, m.group(1)), None

    m = CHECK_RE.match(tok)
    if m:
        return ("check", tok, m.group(1)), None

    return None, "malformed or unsupported target syntax"


def parse_all_targets(raw_lines: List[str]) -> Tuple[List[Tuple], List[Tuple[str, str]]]:
    """Validate every token before any subprocess runs."""
    parsed: List[Tuple] = []
    errors: List[Tuple[str, str]] = []
    for raw in raw_lines:
        if raw.strip() == "":
            errors.append(("TARGETS:", "empty TARGETS: line"))
            continue
        for part in raw.split(","):
            tok = part.strip()
            if not tok:
                errors.append((raw.strip() or "TARGETS:", "empty item in TARGETS: list"))
                continue
            item, err = parse_token(tok)
            if err is not None:
                errors.append((tok, err))
            else:
                parsed.append(item)
    return parsed, errors


def _kill_reap(proc: subprocess.Popen) -> None:
    with contextlib.suppress(OSError):
        os.killpg(proc.pid, signal.SIGKILL)
    with contextlib.suppress(OSError, subprocess.TimeoutExpired):
        proc.communicate(timeout=0.2)
    with contextlib.suppress(OSError, subprocess.TimeoutExpired):
        proc.wait(timeout=0.1)


def run_cmd(argv: List[str], cwd: str, remaining: float) -> Tuple[Optional[int], str, str]:
    """Run argv with shell=False in its own session; kill process group on timeout."""
    timeout = min(CALL_TIMEOUT, remaining)
    if not math.isfinite(timeout) or timeout <= 0:
        return None, "", "time budget exhausted"
    try:
        proc = subprocess.Popen(
            argv, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, start_new_session=True,
        )
    except OSError as exc:
        return None, "", str(exc)
    try:
        out_b, err_b = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        _kill_reap(proc)
        return None, "", "timed out after %.2gs" % timeout
    except Exception as exc:
        _kill_reap(proc)
        return None, "", "command error: %s" % exc
    return proc.returncode, out_b.decode("utf-8", "replace"), err_b.decode("utf-8", "replace")


def _one_line(text: str) -> str:
    return " ".join(text.split())


def check_file(rel: str, cwd: str, goal_file: str) -> Optional[str]:
    """Return None if rel is an existing non-empty regular file inside cwd."""
    real_cwd = os.path.realpath(cwd)
    joined = os.path.join(real_cwd, rel)
    real_target = os.path.realpath(joined)
    if real_target == real_cwd or not _is_inside_dir(real_cwd, real_target):
        return "path escapes repository working directory"
    if (
        os.path.basename(os.path.dirname(real_target)).casefold() == ".claude"
        and os.path.basename(real_target).casefold().startswith("active-goal")
    ):
        return "control file not allowed as file target"
    try:
        if os.path.exists(goal_file) and os.path.samefile(real_target, goal_file):
            return "goal file itself not allowed as file target"
    except OSError:
        pass
    try:
        st = os.stat(real_target)
    except OSError:
        return "file does not exist"
    if not stat.S_ISREG(st.st_mode):
        return "not a regular file"
    if st.st_size <= 0:
        return "file is empty"
    return None


def check_branch(name: str, cwd: str, remaining: float) -> Optional[str]:
    rc, out, err = run_cmd(
        ["git", "-C", cwd, "symbolic-ref", "--quiet", "--short", "HEAD"],
        cwd,
        remaining,
    )
    if rc is None:
        return err
    if rc != 0:
        detail = _one_line(err) or "detached HEAD or not a git repository"
        return "git branch check failed (%s)" % detail
    actual = out.strip()
    if actual != name:
        return "current branch is '%s', expected '%s'" % (actual, name)
    return None


def check_git(mode: str, cwd: str, start: float) -> Optional[str]:
    if mode == "clean":
        rem = TOTAL_TIMEOUT - (time.monotonic() - start)
        rc, out, err = run_cmd(["git", "-C", cwd, "status", "--porcelain"], cwd, rem)
        if rc is None:
            return err
        if rc != 0:
            return "git status failed (%s)" % (_one_line(err) or "exit %d" % rc)
        if out != "":
            return "working tree has uncommitted or untracked changes"
        return None

    rem = TOTAL_TIMEOUT - (time.monotonic() - start)
    rc_h, out_h, err_h = run_cmd(["git", "-C", cwd, "rev-parse", "HEAD"], cwd, rem)
    if rc_h is None:
        return err_h
    if rc_h != 0:
        return "git rev-parse HEAD failed (%s)" % (_one_line(err_h) or "exit %d" % rc_h)

    rem = TOTAL_TIMEOUT - (time.monotonic() - start)
    rc_u, out_u, err_u = run_cmd(["git", "-C", cwd, "rev-parse", "@{u}"], cwd, rem)
    if rc_u is None:
        return err_u
    if rc_u != 0:
        return "no upstream branch or rev-parse @{u} failed"
    head_sha = out_h.strip()
    up_sha = out_u.strip()
    if not head_sha or head_sha != up_sha:
        return "HEAD (%s) does not match upstream @{u} (%s)" % (head_sha[:8], up_sha[:8])
    return None


def check_gh_state(kind: str, repo: str, num: str, expected: str, cwd: str, remaining: float) -> Optional[str]:
    argv = ["gh", kind, "view", num]
    if repo:
        argv += ["-R", repo]
    argv += ["--json", "state"]
    rc, out, err = run_cmd(argv, cwd, remaining)
    if rc is None:
        return err
    if rc != 0:
        detail = _one_line(err) or "exit %d" % rc
        return "gh %s view failed (%s)" % (kind, detail)
    try:
        data = json.loads(out)
    except ValueError:
        return "gh %s view returned invalid JSON" % kind
    state = data.get("state") if isinstance(data, dict) else None
    if not isinstance(state, str):
        return "gh %s view response missing state" % kind
    if state.lower() != expected:
        return "actual state is '%s', expected '%s'" % (state.lower(), expected)
    return None


def _resolve_checks_path() -> Tuple[Optional[str], Optional[str]]:
    env_path = os.environ.get("CLAUDE_GOAL_CHECKS_FILE", "").strip()
    if env_path:
        return env_path, None
    xdg = os.environ.get("XDG_CONFIG_HOME", "").strip()
    if not xdg:
        home = os.environ.get("HOME", "").strip()
        if not home:
            return None, "HOME unset; cannot locate goal-checks.json"
        xdg = os.path.join(home, ".config")
    return os.path.join(xdg, "agent-kit", "goal-checks.json"), None


def load_checks_allowlist(cwd: str) -> Tuple[Optional[Dict[str, List[str]]], Optional[str]]:
    """Load and trust-verify the owner-only goal-checks.json allowlist."""
    checks_path, path_err = _resolve_checks_path()
    if path_err or not checks_path:
        return None, path_err or "checks allowlist path unavailable"
    if not os.path.isabs(checks_path):
        return None, "checks allowlist path must be absolute"
    real_cwd = os.path.realpath(cwd)
    parent_real = os.path.realpath(os.path.dirname(checks_path))
    logical_real = os.path.join(parent_real, os.path.basename(checks_path))
    real_checks = os.path.realpath(checks_path)
    if _is_inside_dir(real_cwd, real_checks) or _is_inside_dir(real_cwd, logical_real):
        return None, "checks allowlist must not reside inside working directory"
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(real_checks, flags)
    except OSError:
        return None, "checks allowlist missing or unreadable: %s" % checks_path
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None, "checks allowlist is not a regular file"
        if st.st_uid != os.geteuid():
            return None, "checks allowlist not owned by current user"
        if (st.st_mode & 0o022) != 0:
            return None, "checks allowlist is group/world-writable"
        with os.fdopen(fd, "r", encoding="utf-8") as fh:
            fd = -1
            data = json.load(fh)
    except (OSError, ValueError):
        return None, "checks allowlist is unreadable or invalid JSON"
    finally:
        if fd >= 0:
            with contextlib.suppress(OSError):
                os.close(fd)
    if not isinstance(data, dict):
        return None, "checks allowlist must be a JSON object"
    return data, None


def check_allowlisted(name: str, cwd: str, remaining: float, cache: Dict[str, object]) -> Optional[str]:
    if "loaded" not in cache:
        data, err = load_checks_allowlist(cwd)
        cache["loaded"], cache["data"], cache["err"] = True, data, err
    if cache["err"] is not None:
        return str(cache["err"])
    data = cache["data"]
    assert isinstance(data, dict)
    if name not in data:
        return "check '%s' not found in allowlist" % name
    argv = data[name]
    if not isinstance(argv, list) or not argv or not all(isinstance(a, str) and a != "" for a in argv):
        return "check '%s' allowlist entry must be a non-empty list of non-empty strings" % name
    rc, _, err = run_cmd(argv, cwd, remaining)
    if rc is None:
        return err
    if rc != 0:
        detail = _one_line(err)
        return "exited %d%s" % (rc, " (%s)" % detail if detail else "")
    return None


def read_sidecar_lines(sidecar: str) -> Tuple[Optional[List[str]], Optional[str]]:
    """Read recorded TARGETS: lines from the tamper-evident sidecar."""
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(sidecar, flags)
    except OSError as exc:
        return None, "cannot open recorded targets sidecar (%s)" % exc
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None, "recorded targets sidecar is not a regular file"
        if st.st_uid != os.geteuid():
            return None, "recorded targets sidecar not owned by current user"
        if (st.st_mode & 0o022) != 0:
            return None, "recorded targets sidecar is group/world-writable"
        if st.st_size == 0:
            return None, "recorded targets sidecar is empty (truncated)"
        with os.fdopen(fd, "r", encoding="utf-8", errors="replace") as fh:
            fd = -1
            lines = fh.read().splitlines()
    except OSError as exc:
        return None, "cannot read recorded targets sidecar (%s)" % exc
    finally:
        if fd >= 0:
            with contextlib.suppress(OSError):
                os.close(fd)
    found: List[str] = []
    for line in lines:
        stripped = line.lstrip()
        if not stripped:
            continue
        found.append(stripped.split(":", 1)[1] if stripped.lower().startswith("targets:") else stripped)
    if not found:
        return None, "recorded targets sidecar contains no targets"
    return found, None


def emit_block(failures: List[Tuple[str, str]]) -> int:
    lines = ["You are ending a goal marked DONE, but mechanical DONE target(s) failed:"]
    summary_parts = []
    for tok, reason in failures:
        clean = _one_line(reason)
        lines.append("  - %s: %s" % (tok, clean))
        summary_parts.append("%s (%s)" % (tok, clean))
    lines += ["", "Satisfy every target in TARGETS: before marking DONE, then end the turn again."]
    print(json.dumps({"decision": "block", "reason": "\n".join(lines)}))
    sys.stderr.write("goal-continue: DONE refused; failed TARGETS: %s\n" % "; ".join(summary_parts))
    return 1


def cmd_gate(goal_file: str, cwd: str, sidecar: str = "") -> int:
    try:
        raw_lines = extract_target_lines(goal_file)
    except OSError as exc:
        return emit_block([("TARGETS:", "cannot read goal file (%s)" % exc)])
    sc_lines: List[str] = []
    if sidecar:
        loaded, sc_err = read_sidecar_lines(sidecar)
        if sc_err is not None:
            return emit_block([("TARGETS:", sc_err)])
        sc_lines = loaded or []
    if not raw_lines and not sc_lines:
        return 0
    file_parsed, file_errors = parse_all_targets(raw_lines)
    sc_parsed, sc_errors = parse_all_targets(sc_lines)
    if sc_errors and not raw_lines:
        file_errors.append(("TARGETS:", "recorded TARGETS: line removed from goal file"))
    if file_errors or sc_errors:
        return emit_block(file_errors + sc_errors)
    if not cwd or cwd == "-" or not os.path.isdir(cwd):
        return emit_block([("TARGETS:", "invalid working directory '%s'" % cwd)])
    file_toks = {t[1] for t in file_parsed}
    missing = [t[1] for t in sc_parsed if t[1] not in file_toks]
    merged, seen = [], set()
    for t in sc_parsed + file_parsed:
        if t[1] not in seen:
            seen.add(t[1])
            merged.append(t)
    local_targets = [t for t in merged if t[0] in ("file", "branch", "git")]
    remote_targets = [t for t in merged if t[0] in ("pr", "issue", "check")]
    start = time.monotonic()
    failures: List[Tuple[str, str]] = []
    if missing:
        failures.append(("TARGETS:", "recorded target(s) removed or weakened in goal file: %s" % ", ".join(missing)))
    checks_cache: Dict[str, object] = {}
    for target in local_targets + remote_targets:
        kind, tok = target[0], target[1]
        remaining = TOTAL_TIMEOUT - (time.monotonic() - start)
        if kind == "file":
            err = check_file(target[2], cwd, goal_file)
        elif kind == "branch":
            err = check_branch(target[2], cwd, remaining)
        elif kind == "git":
            err = check_git(target[2], cwd, start)
        elif kind in ("pr", "issue"):
            err = check_gh_state(kind, target[2], target[3], target[4], cwd, remaining)
        elif kind == "check":
            err = check_allowlisted(target[2], cwd, remaining, checks_cache)
        else:
            err = "unsupported target kind"
        if err is not None:
            failures.append((tok, err))
    return emit_block(failures) if failures else 0


def main(argv: List[str]) -> int:
    if len(argv) < 3 or argv[1] != "gate":
        return emit_block([("TARGETS:", "invalid verifier invocation")])
    goal_file, cwd, sidecar, i = argv[2], "-", "", 3
    while i < len(argv):
        if argv[i] == "--cwd" and i + 1 < len(argv):
            cwd, i = argv[i + 1], i + 2
        elif argv[i] == "--sidecar" and i + 1 < len(argv):
            sidecar, i = argv[i + 1], i + 2
        else:
            i += 1
    return cmd_gate(goal_file, cwd, sidecar)


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv))
    except SystemExit:
        raise
    except Exception as exc:
        raise SystemExit(emit_block([("TARGETS:", "internal verifier error: %s: %s" % (type(exc).__name__, exc))]))
