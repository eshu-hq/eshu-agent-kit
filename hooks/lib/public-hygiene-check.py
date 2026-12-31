#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Fast static public-hygiene guard for commits, pushes, PreToolUse, and files.

Blocks internal sprint codes, raw tracker leaks in public docs/dashboards/
workflows, and AI-session jargon on added lines (or full files in --mode files).
Pure stdlib Python 3; fail-open outside eshu-hq/* repos in --mode hook unless
KIT_PUBLIC_HYGIENE_FORCE=1.
"""
import argparse, importlib.util, json, os, re, subprocess, sys
from types import SimpleNamespace

sys.dont_write_bytecode = True

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
ALLOWED_TOOLS = {"", "bash", "run_command", "shell"}
GIT_GLOBAL_VAL = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--config-env", "--super-prefix"}
GIT_PUSH_VAL = {"-o", "--push-option", "--repo", "--receive-pack", "--exec"}
GIT_PUSH_SKIP = {"-n", "--dry-run", "-d", "--delete", "-h", "--help", "--version"}
GIT_COMMIT_SKIP = {"--dry-run", "-h", "--help", "--version"}
GIT_COMMIT_VAL = {
    "-m", "--message", "-F", "--file", "-c", "--reedit-message", "-C", "--reuse-message",
    "-t", "--template", "-u", "--untracked-files", "--author", "--date", "--fixup",
    "--squash", "--pathspec-from-file", "--cleanup", "--trailer",
}
GIT_COMMIT_SHORT_VAL = frozenset({"m", "F", "c", "C", "t", "u"})
EXEMPT_DIRS = {"releases", "adrs", "decisions", "testdata", "evals"}
PUBLIC_ROOT_FILES = {"README.md", "CONTRIBUTING.md", "SECURITY.md", "SUPPORT.md"}
PUBLIC_PREFIXES = ("docs/public/", "dashboards/", "observability/", ".github/workflows/")
PUBLIC_EXTS = {".md", ".mdx", ".json", ".yml", ".yaml"}
RE_HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@")
RE_COLOR_CTX = re.compile(
    r"(?:color|fill|stroke|background|bg|border|outline|tint|hex|accent|palette|theme|style)\s*['\"]?\s*[:=][^;\n]*$",
    re.IGNORECASE,
)
SPRINT_RE = re.compile(r"\b(?:B-\d+|C-\d+|PR-[A-Z]\d+|R-\d+|[Ii]f[a\u00e1]\s*[Pp]\d+|[Oo]d[u\u00f9]|(?<!-)rc-\d+)\b")
AI_SENS_RE = re.compile(r"\b(?:Lane-[0-9]+[a-z]?|T0\s+census)\b")
AI_INSENS_RE = re.compile(
    r"\barbiter\s+(?:delta|accept|ruling|verdict)\b|\bruling\s+a\d+\b|\bcodex\s+review\b|"
    r"\bno-(?:regression|observability)\s+evidence:|\bsession\s+handoff\b|"
    r"co-authored-by:\s*(?:claude|anthropic|openai|codex|copilot|gemini|cursor|aider)\b",
    re.IGNORECASE,
)
TRACKER_EXPLICIT_RE = re.compile(
    r"\beshu-hq/[A-Za-z0-9_.-]+#\d+\b|github\.com/eshu-hq/[A-Za-z0-9_.-]+/(?:issues|pull)/\d+\b|\b(?:issue|pr|epic)\s+#\d+\b",
    re.IGNORECASE,
)
RE_RAW_TRACKER = re.compile(r"(?<![A-Za-z0-9_&#/])#(\d{3,5})(?![0-9A-Fa-f])")

def _norm_rel(path):
    p = path.strip()
    if len(p) >= 2 and p[0] == '"' and p[-1] == '"':
        p = p[1:-1]
    return re.sub(r"^(?:\./)+", "", p.replace("\\", "/")).lstrip("/")

def is_exempt(path):
    rel = _norm_rel(path)
    parts = rel.split("/") if rel else []
    base = parts[-1] if parts else ""
    return (not rel or (base.startswith("CHANGELOG") and base.endswith(".md")) or base.endswith("_test.go")
            or any(p in EXEMPT_DIRS for p in parts[:-1])
            or rel.startswith(("hooks/tests/", "scripts/tests/")) or "/hooks/tests/" in rel or "/scripts/tests/" in rel)

def is_public_tracker_path(path):
    rel = _norm_rel(path)
    base = rel.rsplit("/", 1)[-1]
    return rel in PUBLIC_ROOT_FILES or (os.path.splitext(base)[1].lower() in PUBLIC_EXTS and any(rel.startswith(p) or ("/" + p) in rel for p in PUBLIC_PREFIXES))

def scan_line(rel_path, lineno, line, check_tracker):
    out = [(rel_path, lineno, "sprint-code", m.group(0)) for m in SPRINT_RE.finditer(line)]
    for rx in (AI_SENS_RE, AI_INSENS_RE):
        out.extend((rel_path, lineno, "ai-jargon", m.group(0)) for m in rx.finditer(line))
    if check_tracker:
        spans = []
        for m in TRACKER_EXPLICIT_RE.finditer(line):
            spans.append((m.start(), m.end()))
            out.append((rel_path, lineno, "tracker-leak", m.group(0)))
        for m in RE_RAW_TRACKER.finditer(line):
            if any(s <= m.start() and m.end() <= e for s, e in spans):
                continue
            d = m.group(1)
            if len(d) == 3 and (len(set(d)) == 1 or RE_COLOR_CTX.search(line[max(0, m.start() - 64):m.start()])):
                continue
            out.append((rel_path, lineno, "tracker-leak", m.group(0)))
    return out

def scan_diff_text(diff_text):
    out, cur_file, cur_exempt, cur_public, cur_line, in_header = [], "", True, False, 0, True
    for raw in diff_text.split("\n"):
        if raw.endswith("\r"):
            raw = raw[:-1]
        if raw.startswith("diff --git "):
            in_header = True
            cur_file, cur_exempt, cur_public = "", True, False
        elif in_header and raw.startswith("+++ "):
            t = raw[4:].strip()
            if len(t) >= 2 and t[0] == '"' and t[-1] == '"':
                t = t[1:-1]
            cur_file = "" if t == "/dev/null" else _norm_rel(t[2:] if t.startswith("b/") else t)
            cur_exempt = not cur_file or is_exempt(cur_file)
            cur_public = (not cur_exempt) and is_public_tracker_path(cur_file)
        elif raw.startswith("@@ "):
            in_header = False
            m = RE_HUNK.match(raw)
            cur_line = int(m.group(1)) if m else cur_line
        elif not in_header and raw.startswith("+"):
            if not cur_exempt:
                out.extend(scan_line(cur_file, cur_line, raw[1:], cur_public))
            cur_line += 1
    return out

def scan_files(paths, base_dir=""):
    out = []
    abs_base = os.path.abspath(base_dir) if base_dir else ""
    for raw_path in paths:
        full = os.path.abspath(raw_path if os.path.isabs(raw_path) or not abs_base else os.path.join(abs_base, raw_path))
        if not os.path.isfile(full):
            continue
        outside_base = False
        if abs_base:
            rel_raw = os.path.relpath(full, abs_base).replace("\\", "/")
            outside_base = rel_raw == ".." or rel_raw.startswith("../")
            rel = _norm_rel(raw_path if outside_base else rel_raw)
        else:
            rel = _norm_rel(raw_path)
            outside_base = os.path.isabs(raw_path)
        if is_exempt(rel):
            continue
        try:
            chunk = open(full, "rb").read()
        except OSError:
            continue
        if b"\x00" not in chunk[:8192]:
            base = os.path.basename(full)
            pub = is_public_tracker_path(rel) or (outside_base and base in PUBLIC_ROOT_FILES and "/internal/" not in full.replace("\\", "/"))
            text = chunk.decode("utf-8", errors="replace")
            for idx, line in enumerate(text.split("\n"), 1):
                if line.endswith("\r"):
                    line = line[:-1]
                out.extend(scan_line(rel, idx, line, pub))
    return out

def run_git(repo_dir, *args):
    res = subprocess.run(
        ["git", "-c", "core.fsmonitor=false", "-c", "core.quotepath=false", "-c", "diff.mnemonicPrefix=false", "-C", repo_dir, *args],
        capture_output=True, text=False, check=False,
    )
    return SimpleNamespace(
        returncode=res.returncode,
        stdout=res.stdout.decode("utf-8", errors="replace"),
        stderr=res.stderr.decode("utf-8", errors="replace"),
    )

def resolve_push_base(repo_dir, base_override=""):
    refs = [base_override] if base_override else ["@{upstream}", "refs/remotes/origin/HEAD", "origin/main", "origin/master"]
    for ref in refs:
        mb = run_git(repo_dir, "merge-base", ref, "HEAD") if ref else None
        if mb and mb.returncode == 0 and mb.stdout.strip():
            return mb.stdout.strip()
        if base_override:
            rev = run_git(repo_dir, "rev-parse", "--verify", ref)
            if rev.returncode == 0 and rev.stdout.strip():
                return rev.stdout.strip()
            raise ValueError(f"invalid --base ref '{base_override}'")
    prev = run_git(repo_dir, "rev-parse", "--verify", "HEAD~1")
    if prev.returncode == 0 and prev.stdout.strip():
        sys.stderr.write("WARN public-hygiene: no upstream/origin base ref found; scanning HEAD~1..HEAD only (pass --base <ref> for full branch scan).\n")
        return prev.stdout.strip()
    return EMPTY_TREE

def _diff_flags():
    return ("--unified=0", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/")

def check_pre_commit(repo_dir, files=None, include_all=False):
    if files:
        return scan_files(files, repo_dir)
    tgt = "HEAD" if include_all and run_git(repo_dir, "rev-parse", "--verify", "HEAD").returncode == 0 else "--cached"
    res = run_git(repo_dir, "diff", tgt, *_diff_flags())
    return scan_diff_text(res.stdout) if res.returncode == 0 else []

def check_pre_push(repo_dir, base_override=""):
    if run_git(repo_dir, "rev-parse", "--verify", "HEAD").returncode != 0:
        return []
    res = run_git(repo_dir, "diff", f"{resolve_push_base(repo_dir, base_override)}..HEAD", *_diff_flags())
    return scan_diff_text(res.stdout) if res.returncode == 0 else []

def _resolve_dir(base_dir, target):
    return base_dir if not target else (target if os.path.isabs(target) else (os.path.normpath(os.path.join(base_dir, target)) if base_dir else target))

def in_eshu_scope(target_dir):
    if not target_dir or not os.path.isdir(target_dir):
        return False
    res = run_git(target_dir, "config", "--get", "remote.origin.url")
    low = res.stdout.strip().lower() if res.returncode == 0 else ""
    return "/eshu-hq/" in low or ":eshu-hq/" in low

def _load_shell_mod():
    spec = importlib.util.spec_from_file_location("_gh_issue_parse", os.path.join(os.path.dirname(os.path.realpath(__file__)), "gh-issue-parse.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

def _parse_commit_flags(tokens, idx):
    include_all = False
    while idx < len(tokens) and tokens[idx][1] != "--":
        t = tokens[idx][1]
        if t in GIT_COMMIT_SKIP:
            return None
        if t == "--all":
            include_all = True
            idx += 1
            continue
        if t in GIT_COMMIT_VAL:
            idx += 2
            continue
        if t.startswith("--"):
            idx += 1
            continue
        if t.startswith("-") and len(t) > 1:
            chars = t[1:]
            for pos, ch in enumerate(chars):
                if ch == "h":
                    return None
                if ch == "a":
                    include_all = True
                if ch == "S":
                    break
                if ch in GIT_COMMIT_SHORT_VAL:
                    if pos == len(chars) - 1:
                        idx += 1
                    break
            idx += 1
            continue
        idx += 1
    return include_all

def _parse_git_segment(tokens, idx, cur_dir, env_vars):
    git_dir = cur_dir
    while idx < len(tokens):
        _, t, dyn = tokens[idx]
        if t == "-C" and idx + 1 < len(tokens):
            git_dir = _resolve_dir(git_dir, tokens[idx + 1][1]) if not tokens[idx + 1][2] else git_dir
            idx += 2
        elif t.startswith("-C") and len(t) > 2:
            git_dir, idx = (_resolve_dir(git_dir, t[2:]) if not dyn else git_dir), idx + 1
        elif t in GIT_GLOBAL_VAL:
            idx += 2
        elif t.startswith("-"):
            idx += 1
        else:
            break
    if idx >= len(tokens):
        return []
    sub, idx = tokens[idx][1], idx + 1
    if sub == "push":
        pos, after_dd = [], False
        while idx < len(tokens):
            t = tokens[idx][1]
            if not after_dd and t == "--":
                after_dd, idx = True, idx + 1
            elif not after_dd and t in GIT_PUSH_SKIP:
                return []
            elif not after_dd and t in GIT_PUSH_VAL:
                idx += 2
            elif not after_dd and t.startswith("-"):
                idx += 1
            else:
                pos.append(t)
                idx += 1
        return [] if (len(pos) >= 2 and all(r.startswith(":") for r in pos[1:])) else [{"kind": "pre-push", "dir": git_dir, "env": env_vars, "include_all": False}]
    if sub == "commit":
        include_all = _parse_commit_flags(tokens, idx)
        return [] if include_all is None else [{"kind": "pre-commit", "dir": git_dir, "env": env_vars, "include_all": include_all}]
    return []

def _collect_git_actions(mod, cmd, initial_dir="", inherited_env=None, depth=0):
    out, cur_dir = [], initial_dir
    for seg in mod.tokenize_shell(cmd):
        tokens, env_vars, idx = seg["tokens"], dict(inherited_env or {}), 0
        while idx < len(tokens):
            raw, val, _ = tokens[idx]
            m = mod.ENV_ASSIGN_RE.match(val)
            if m and raw[0] not in "'\"":
                env_vars[m.group(1)], idx = m.group(2), idx + 1
            elif os.path.basename(val) in mod.WRAPPER_CMDS:
                vflags = mod.WRAPPER_VAL_FLAGS.get(os.path.basename(val), ())
                idx += 1
                while idx < len(tokens) and tokens[idx][1].startswith("-"):
                    flag = tokens[idx][1]
                    idx += 1 + (1 if flag in vflags and idx + 1 < len(tokens) else 0)
                    if flag == "--":
                        break
            else:
                break
        if idx >= len(tokens):
            continue
        cmd_name = os.path.basename(tokens[idx][1])
        if cmd_name == "cd":
            ai = idx + 1
            while ai < len(tokens) and tokens[ai][1] in ("-L", "-P", "--"):
                ai += 1
            if ai < len(tokens) and not tokens[ai][2] and tokens[ai][1] != "-":
                cur_dir = _resolve_dir(cur_dir, tokens[ai][1])
        elif cmd_name in mod.SHELL_CMDS and depth < 3:
            script = mod.extract_shell_c_script(tokens, idx + 1)
            if script and "git" in script and ("push" in script or "commit" in script):
                out.extend(_collect_git_actions(mod, script, cur_dir, env_vars, depth + 1))
        elif cmd_name == "git":
            out.extend(_parse_git_segment(tokens, idx + 1, cur_dir, env_vars))
    return out

def report_findings(findings, exit_code):
    if not findings:
        return 0
    for rel, lineno, rule, token in findings:
        sys.stderr.write(f"FAIL public-hygiene: {rel}:{lineno} [{rule}] matched '{token}'\n")
    sys.stderr.write("Remediation: replace internal sprint codes, raw tracker IDs, and AI-session jargon with plain-English product terms (override with KIT_PUBLIC_HYGIENE_OFF=1 or CLAUDE_HOOK_ALLOW=1 only if intentional).\n")
    return exit_code

def _load_json_dict(val):
    if isinstance(val, str):
        try:
            val = json.loads(val)
        except Exception:
            return {}
    return val if isinstance(val, dict) else {}

def run_hook_mode():
    try:
        d = json.load(sys.stdin)
    except Exception:
        return 0
    if not isinstance(d, dict) or str(d.get("tool_name") or "").strip().lower() not in ALLOWED_TOOLS:
        return 0
    ti = _load_json_dict(d.get("tool_input"))
    cmd = str(ti.get("command") or ti.get("cmd") or ti.get("CommandLine") or "")
    if not cmd or "git" not in cmd or ("push" not in cmd and "commit" not in cmd):
        return 0
    sid = str(d.get("session_id") or d.get("thread_id") or d.get("conversation_id") or "").strip()
    cwd, findings = str(d.get("cwd") or "").strip(), []
    for act in _collect_git_actions(_load_shell_mod(), cmd, initial_dir=cwd):
        env = act["env"]
        if env.get("KIT_PUBLIC_HYGIENE_OFF") == "1" or env.get("CLAUDE_HOOK_ALLOW") == "1":
            continue
        tdir = act["dir"] or cwd or os.getcwd()
        forced = env.get("KIT_PUBLIC_HYGIENE_FORCE") == "1" or os.environ.get("KIT_PUBLIC_HYGIENE_FORCE") == "1"
        if (not forced and not in_eshu_scope(tdir)) or not os.path.isdir(tdir):
            continue
        findings.extend(check_pre_commit(tdir, include_all=act["include_all"]) if act["kind"] == "pre-commit" else check_pre_push(tdir))
    if findings and sid:
        sys.stdout.write(sid + "\n")
    return report_findings(findings, 2)

def main(argv=None):
    if os.environ.get("KIT_PUBLIC_HYGIENE_OFF") == "1" or os.environ.get("CLAUDE_HOOK_ALLOW") == "1":
        return 0
    ap = argparse.ArgumentParser(description="Static public-hygiene guard for eshu-hq repositories.")
    ap.add_argument("--mode", choices=("pre-commit", "pre-push", "hook", "files"), default="pre-commit")
    ap.add_argument("--base", default="", help="Base ref override for --mode pre-push.")
    ap.add_argument("--repo-root", default=".", help="Repository root for git diff modes.")
    ap.add_argument("files", nargs="*", help="Files to scan in --mode files or --mode pre-commit.")
    ns = ap.parse_args(argv)
    if ns.mode == "hook":
        return run_hook_mode()
    if ns.mode == "files":
        return report_findings(scan_files(ns.files, ns.repo_root), 1)
    try:
        findings = check_pre_commit(ns.repo_root, ns.files) if ns.mode == "pre-commit" else check_pre_push(ns.repo_root, ns.base)
    except ValueError as exc:
        sys.stderr.write(f"ERROR public-hygiene: {exc}\n")
        return 2
    return report_findings(findings, 1)

if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
