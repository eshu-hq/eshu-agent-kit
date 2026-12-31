#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Parse and execute PreToolUse proof-gate checks for `git push` and `gh pr create|edit`.

Runs in a single Python process to stay well under 1s: parses the shell command
(reusing `gh-issue-parse.py`'s shell tokenizer), checks Eshu-family scope
without executing target-repo code, invokes `proof_gate.evaluate()` in-process
(which delegates by extracting regular non-symlink `scripts/dev/prepush-proof-gate.py`
and `scripts/lib/prepush_proof_gate*.{py,mjs}` blobs from the trusted remote default
branch — `refs/remotes/origin/HEAD` -> `origin/main` or `origin/master`, never
`--base <parent>` and never the working tree — into an isolated temp directory and
running `python3 -I -B`, only when `KIT_GLOBAL_HOOK` is unset/empty, the target
matches the trusted session root or a verified linked worktree of it with a
`github.com/eshu-hq/*` origin, and no `node_modules/` path is tracked in `HEAD` or
the index; otherwise runs built-in checks only), and runs `check-shape.sh --pr --title`
on literal PR titles and bodies (dynamic `--title` values fail open). Exit 0 on allow, 2 on block.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True

ALLOWED_TOOLS = {"", "bash", "run_command", "shell"}
GIT_GLOBAL_VAL_FLAGS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--config-env", "--super-prefix"}
GIT_PUSH_VAL_FLAGS = {"-o", "--push-option", "--repo", "--receive-pack", "--exec"}
GIT_PUSH_SKIP_FLAGS = {"-n", "--dry-run", "-d", "--delete", "-h", "--help", "--version"}
RE_ORIGIN_URL = re.compile(r"^\s*url\s*=\s*(.+?)\s*$")


def _load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _resolve_dir(base_dir, target):
    if not target:
        return base_dir
    if os.path.isabs(target):
        return target
    return os.path.normpath(os.path.join(base_dir, target)) if base_dir else target


def _resolve_kit_root():
    here = os.path.realpath(__file__)
    cand = os.path.dirname(os.path.dirname(os.path.dirname(here)))
    for root in (cand, os.environ.get("CLAUDE_PLUGIN_ROOT", "")):
        if root and os.path.isfile(os.path.join(root, "skills", "eshu", "executor-preflight", "scripts", "proof_gate.py")):
            return root
    return ""


def _read_origin_url_fast(start_dir):
    """Read remote.origin.url from .git/config without spawning git when possible."""
    walk = os.path.realpath(start_dir)
    git_dir = ""
    while walk and walk != os.path.dirname(walk):
        dot_git = os.path.join(walk, ".git")
        if os.path.isdir(dot_git):
            git_dir = dot_git
            break
        if os.path.isfile(dot_git):
            try:
                first = open(dot_git, "r", encoding="utf-8", errors="replace").readline().strip()
                if first.startswith("gitdir:"):
                    gd = first.split(":", 1)[1].strip()
                    gd = gd if os.path.isabs(gd) else os.path.normpath(os.path.join(walk, gd))
                    commondir_f = os.path.join(gd, "commondir")
                    if os.path.isfile(commondir_f):
                        cd = open(commondir_f, "r", encoding="utf-8", errors="replace").readline().strip()
                        git_dir = cd if os.path.isabs(cd) else os.path.normpath(os.path.join(gd, cd))
                    else:
                        git_dir = gd
            except OSError:
                pass
            break
        walk = os.path.dirname(walk)

    if git_dir:
        cfg = os.path.join(git_dir, "config")
        if os.path.isfile(cfg):
            try:
                in_origin = False
                with open(cfg, "r", encoding="utf-8", errors="replace") as fh:
                    for line in fh:
                        s = line.strip()
                        if s.startswith("["):
                            in_origin = s.lower() == '[remote "origin"]'
                            continue
                        if in_origin:
                            m = RE_ORIGIN_URL.match(line)
                            if m:
                                return m.group(1)
            except OSError:
                pass
    return ""


def in_scope(target_dir, repo):
    if repo:
        low = repo.lower()
        return low.startswith("eshu-hq/") or "/eshu-hq/" in low or ":eshu-hq/" in low
    if target_dir and os.path.isdir(target_dir):
        walk = os.path.realpath(target_dir)
        while walk and walk != os.path.dirname(walk):
            if os.path.isfile(os.path.join(walk, ".agent-kit-version")):
                return True
            if os.path.isfile(os.path.join(walk, "VERSION")) and os.path.isdir(os.path.join(walk, "skills", "eshu")):
                return True
            walk = os.path.dirname(walk)
        origin = _read_origin_url_fast(target_dir).lower()
        if "/eshu-hq/" in origin or ":eshu-hq/" in origin:
            return True
    return False


def _parse_git_push(tokens, idx, cur_dir, env_vars):
    git_dir = cur_dir
    while idx < len(tokens):
        _, t, dyn = tokens[idx]
        if t == "-C":
            if idx + 1 < len(tokens) and not tokens[idx + 1][2]:
                git_dir = _resolve_dir(git_dir, tokens[idx + 1][1])
            idx += 2
            continue
        if t.startswith("-C") and len(t) > 2:
            if not dyn:
                git_dir = _resolve_dir(git_dir, t[2:])
            idx += 1
            continue
        if t in GIT_GLOBAL_VAL_FLAGS:
            idx += 2
            continue
        if t.startswith("-"):
            idx += 1
            continue
        break

    if idx >= len(tokens) or tokens[idx][1] != "push":
        return []
    idx += 1

    positionals, after_dd = [], False
    while idx < len(tokens):
        _, t, _ = tokens[idx]
        if not after_dd:
            if t == "--":
                after_dd = True
                idx += 1
                continue
            if t in GIT_PUSH_SKIP_FLAGS:
                return []
            if t in GIT_PUSH_VAL_FLAGS:
                idx += 2
                continue
            if t.startswith("-"):
                idx += 1
                continue
        positionals.append(t)
        idx += 1

    if len(positionals) >= 2 and all(ref.startswith(":") for ref in positionals[1:]):
        return []

    return [{
        "kind": "git-push", "dir": git_dir, "repo": "", "base": "",
        "env": env_vars, "skip_body_shape": False, "body_kind": "none", "body_value": "",
    }]


def _parse_gh_pr(mod, seg, tokens, idx, cur_dir, env_vars):
    repo = ""
    while idx < len(tokens):
        hit, v, _, idx2 = mod.match_opt(tokens, idx, "-R", "--repo")
        if hit:
            repo, idx = v, idx2
        elif tokens[idx][1].startswith("-"):
            idx += 1
        else:
            break

    if idx + 1 >= len(tokens) or tokens[idx][1] != "pr" or tokens[idx + 1][1] not in ("create", "edit"):
        return []
    subcmd = tokens[idx + 1][1]
    idx += 2
    info = {
        "kind": f"gh-pr-{subcmd}", "dir": cur_dir, "repo": repo, "base": "",
        "env": env_vars, "skip_body_shape": False, "body_kind": "none", "body_value": "",
        "title": None, "title_dynamic": False,
    }
    has_body_flag = False
    has_title_flag = False

    while idx < len(tokens):
        _, t, _ = tokens[idx]
        if t in ("-h", "--help"):
            return []
        hit, v, _, idx2 = mod.match_opt(tokens, idx, "-R", "--repo")
        if hit:
            info["repo"], idx = v, idx2
            continue
        hit, v, d, idx2 = mod.match_opt(tokens, idx, "-B", "--base")
        if hit:
            if not d:
                info["base"] = v
            idx = idx2
            continue
        if t in ("-T", "--template", "-w", "--web", "-e", "--editor", "-f", "--fill", "--fill-first", "--fill-verbose") or t.startswith("--template="):
            info["skip_body_shape"] = True
            idx += 2 if (t in ("-T", "--template") and idx + 1 < len(tokens)) else 1
            continue
        hit, v, d, idx2 = mod.match_opt(tokens, idx, "-t", "--title")
        if hit:
            has_title_flag = True
            info["title"], info["title_dynamic"], idx = v, d, idx2
            continue
        hit, v, d, idx2 = mod.match_opt(tokens, idx, "-b", "--body")
        if hit:
            has_body_flag = True
            idx = idx2
            if d:
                unwrapped = mod.unwrap_cat_heredoc(v)
                info["body_kind"] = "text" if unwrapped is not None else "dynamic"
                info["body_value"] = unwrapped or ""
            else:
                info["body_kind"], info["body_value"] = "text", v
            continue
        hit, v, d, idx2 = mod.match_opt(tokens, idx, "-F", "--body-file")
        if hit:
            has_body_flag = True
            idx = idx2
            if d:
                info["body_kind"], info["body_value"] = "dynamic", ""
            elif v == "-":
                if seg["heredocs"]:
                    info["body_kind"], info["body_value"] = "text", seg["heredocs"][0]
                elif seg["herestrings"] and not seg["herestrings"][0][1]:
                    info["body_kind"], info["body_value"] = "text", seg["herestrings"][0][0]
                elif seg.get("stdin_file") and not seg["stdin_file"][1]:
                    info["body_kind"], info["body_value"] = "file", seg["stdin_file"][0]
                else:
                    info["body_kind"], info["body_value"] = "dynamic", ""
            else:
                info["body_kind"], info["body_value"] = "file", v
            continue
        idx += 1

    if subcmd == "edit" and not (has_body_flag or has_title_flag):
        return []
    info["title_only_edit"] = subcmd == "edit" and has_title_flag and not has_body_flag
    return [info]


def collect_matches(mod, cmd, initial_dir="", inherited_env=None, depth=0):
    out, cur_dir = [], initial_dir
    for seg in mod.tokenize_shell(cmd):
        tokens = seg["tokens"]
        if not tokens:
            continue
        env_vars = dict(inherited_env or {})
        idx = 0
        while idx < len(tokens):
            raw, val, _ = tokens[idx]
            m = mod.ENV_ASSIGN_RE.match(val)
            if m and raw[0] not in "'\"":
                env_vars[m.group(1)] = m.group(2)
                idx += 1
                continue
            base = os.path.basename(val)
            if base in mod.WRAPPER_CMDS:
                idx += 1
                vflags = mod.WRAPPER_VAL_FLAGS.get(base, ())
                while idx < len(tokens) and tokens[idx][1].startswith("-"):
                    flag = tokens[idx][1]
                    idx += 1
                    if flag == "--":
                        break
                    if flag in vflags and idx < len(tokens):
                        idx += 1
                continue
            break

        if idx >= len(tokens):
            continue
        cmd_name = os.path.basename(tokens[idx][1])
        if cmd_name == "cd" and idx + 1 < len(tokens):
            arg_idx = idx + 1
            while arg_idx < len(tokens) and tokens[arg_idx][1] in ("-L", "-P", "--"):
                arg_idx += 1
            if arg_idx < len(tokens) and not tokens[arg_idx][2] and tokens[arg_idx][1] != "-":
                cur_dir = _resolve_dir(cur_dir, tokens[arg_idx][1])
            continue
        if cmd_name in mod.SHELL_CMDS and depth < 3:
            script = mod.extract_shell_c_script(tokens, idx + 1)
            if script and (("git" in script and "push" in script) or ("gh" in script and "pr" in script)):
                out.extend(collect_matches(mod, script, cur_dir, env_vars, depth + 1))
            continue
        if cmd_name == "git":
            out.extend(_parse_git_push(tokens, idx + 1, cur_dir, env_vars))
        elif cmd_name == "gh":
            out.extend(_parse_gh_pr(mod, seg, tokens, idx + 1, cur_dir, env_vars))
    return out


def _with_seg_env(seg_env, fn):
    keys = ("ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF", "KIT_PROOF_GATE_SKIP")
    saved = {k: os.environ.get(k) for k in keys}
    try:
        for k in keys:
            if k in seg_env:
                os.environ[k] = seg_env[k]
        return fn()
    finally:
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v


def main():
    try:
        d = json.load(sys.stdin)
    except Exception:
        return 0
    if not isinstance(d, dict):
        return 0

    tool = str(d.get("tool_name") or "").strip().lower()
    if tool not in ALLOWED_TOOLS:
        return 0

    ti = d.get("tool_input")
    if isinstance(ti, str):
        try:
            ti = json.loads(ti)
        except Exception:
            ti = {}
    if not isinstance(ti, dict):
        ti = {}

    cmd = str(ti.get("command") or ti.get("cmd") or ti.get("CommandLine") or "")
    if not cmd or not (("git" in cmd and "push" in cmd) or ("gh" in cmd and "pr" in cmd)):
        return 0

    kit_root = _resolve_kit_root()
    if not kit_root:
        return 0

    here = os.path.dirname(os.path.realpath(__file__))
    issue_mod = _load_module("_gh_issue_parse", os.path.join(here, "gh-issue-parse.py"))
    sid = str(d.get("session_id") or d.get("thread_id") or d.get("conversation_id") or "").strip()
    cwd = str(d.get("cwd") or "").strip()

    matches = collect_matches(issue_mod, cmd, initial_dir=cwd)
    if not matches:
        return 0

    pg_mod = _load_module(
        "_proof_gate",
        os.path.join(kit_root, "skills", "eshu", "executor-preflight", "scripts", "proof_gate.py"),
    )
    checker = os.path.join(kit_root, "skills", "eshu", "publish", "scripts", "check-shape.sh")
    blocks = []

    trusted_root = os.environ.get("CLAUDE_PROJECT_DIR") or cwd
    with tempfile.TemporaryDirectory() as tmp_dir:
        for idx, m in enumerate(matches):
            env = m.get("env") or {}
            if env.get("KIT_PROOF_GATE_OFF") == "1" or env.get("CLAUDE_HOOK_ALLOW") == "1":
                continue
            target_dir = m.get("dir") or cwd or os.getcwd()
            if not in_scope(target_dir, m.get("repo", "")):
                continue

            if m["kind"] == "git-push":
                if os.path.isdir(target_dir):
                    rc, _, err = _with_seg_env(
                        env,
                        lambda: pg_mod.evaluate(target_dir, m.get("base", ""), "push", "", trusted_root=trusted_root),
                    )
                    if rc == 1 and err:
                        blocks.append(err)
                continue

            body_file = ""
            if m["body_kind"] == "text":
                body_file = os.path.join(tmp_dir, f"body_{idx}.md")
                with open(body_file, "w", encoding="utf-8") as fh:
                    fh.write(m.get("body_value", ""))
            elif m["body_kind"] == "file":
                cand = _resolve_dir(target_dir, m.get("body_value", ""))
                if os.path.isfile(cand):
                    body_file = cand

            skip_raw = env.get("KIT_PROOF_GATE_SKIP", os.environ.get("KIT_PROOF_GATE_SKIP", ""))
            skip_shape = pg_mod.gate_parity.is_check_skipped("pr-shape", pg_mod.gate_parity.parse_skip_checks(skip_raw))
            has_literal_title = m.get("title") is not None and not m.get("title_dynamic")
            check_body = bool(body_file) and not m.get("skip_body_shape")
            if (check_body or has_literal_title) and not skip_shape and os.path.isfile(checker):
                cmd_args = ["bash", checker, "--pr"]
                if has_literal_title:
                    cmd_args.extend(["--title", m["title"]])
                if check_body:
                    cmd_args.append(body_file)
                sh = subprocess.run(cmd_args, capture_output=True, text=True, errors="replace", check=False)
                if sh.returncode != 0:
                    combined = (sh.stdout + "\n" + sh.stderr).strip()
                    fail_lines = [ln for ln in combined.splitlines() if ln.startswith("FAIL ")]
                    detail = "\n".join(fail_lines) if fail_lines else combined
                    repo_root = target_dir
                    if os.path.isdir(target_dir):
                        top = pg_mod.run_git(target_dir, "rev-parse", "--show-toplevel")
                        if top.returncode == 0 and top.stdout.strip():
                            repo_root = top.stdout.strip()
                    reread, has_skill = pg_mod.rules.resolve_reread_paths(
                        repo_root, [".agents/skills/publish/references/pr-templates.md"]
                    )
                    shape_cmd = "check-shape.sh --pr --title" if has_literal_title else "check-shape.sh --pr"
                    msg = f"proof-gate (pr-shape): {m['kind']} failed {shape_cmd}:\n{detail}"
                    if not has_skill:
                        msg += (
                            "\nRemediation: Start the PR body with a Refs/Closes line, a bold one-sentence summary, "
                            "an At a glance table, and a ## Proof section."
                        )
                    if reread:
                        msg += "\nRe-read: " + ", ".join(reread)
                    blocks.append(msg)

            if not m.get("title_only_edit") and os.path.isdir(target_dir):
                rc, _, err = _with_seg_env(
                    env,
                    lambda: pg_mod.evaluate(target_dir, m.get("base", ""), "pr", body_file, trusted_root=trusted_root),
                )
                if rc == 1 and err:
                    blocks.append(err)

    if blocks:
        if sid:
            sys.stdout.write(sid + "\n")
        sys.stderr.write("\n".join(blocks) + "\n")
        sys.stderr.write("Override per check with KIT_PROOF_GATE_SKIP=<check> or disable with KIT_PROOF_GATE_OFF=1 / CLAUDE_HOOK_ALLOW=1 only if intentional.\n")
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
