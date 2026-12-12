#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_trust.py - trusted-root, eshu-hq origin, and unmodified base-ref
# integrity checks gating delegation to a repo's scripts/dev/prepush-proof-gate.py.

import ast
import os
import posixpath
import re
import subprocess

REPO_GATE_REL = "scripts/dev/prepush-proof-gate.py"
RE_TRUSTED_ESHU_ORIGIN = re.compile(
    r"^(?:git@github\.com:|(?:https?|ssh|git)://(?:[^/@\s]+@)?github\.com(?::\d+)?/)eshu-hq/[A-Za-z0-9._-]+(?:\.git)?/?$",
    re.IGNORECASE,
)


def _find_git_root(path):
    if not path:
        return ""
    cur = os.path.abspath(path)
    if not os.path.isdir(cur):
        cur = os.path.dirname(cur)
    while cur:
        if os.path.exists(os.path.join(cur, ".git")):
            return os.path.realpath(cur)
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    return ""


def is_root_trusted(repo_dir, trusted_anchor):
    """Match hooks/skill-nudge.sh nudge_root_trusted: canonical root or verified linked worktree."""
    if not repo_dir or not trusted_anchor:
        return False
    trusted_canon = _find_git_root(trusted_anchor)
    if not trusted_canon:
        return False
    canon = os.path.realpath(repo_dir)
    if canon == trusted_canon:
        return True
    dot_git = os.path.join(canon, ".git")
    if not os.path.isfile(dot_git) or os.path.isdir(dot_git):
        return False
    try:
        with open(dot_git, "r", encoding="utf-8", errors="strict") as fh:
            line = fh.readline().rstrip("\r\n")
    except (OSError, UnicodeDecodeError):
        return False
    if not line.startswith("gitdir: "):
        return False
    gd = line[len("gitdir: ") :].strip()
    if not os.path.isabs(gd):
        gd = os.path.join(canon, gd)
    gd_canon = os.path.realpath(gd)
    wt_prefix = os.path.join(trusted_canon, ".git", "worktrees") + os.sep
    if not gd_canon.startswith(wt_prefix) or not os.path.isdir(gd_canon):
        return False
    back_file = os.path.join(gd_canon, "gitdir")
    if not os.path.isfile(back_file):
        return False
    try:
        with open(back_file, "r", encoding="utf-8", errors="strict") as fh:
            back = fh.readline().rstrip("\r\n")
    except (OSError, UnicodeDecodeError):
        return False
    if not back.endswith("/.git") and not back.endswith(os.sep + ".git"):
        return False
    if not os.path.isabs(back):
        back = os.path.join(gd_canon, back)
    back_root = os.path.realpath(back[: -len("/.git")])
    return back_root == canon


def has_trusted_eshu_origin(repo_dir, run_git_fn):
    res = run_git_fn(repo_dir, "config", "--get", "remote.origin.url")
    if res.returncode != 0:
        return False
    return bool(RE_TRUSTED_ESHU_ORIGIN.fullmatch(res.stdout.strip()))


def _git_blob_bytes(repo_dir, spec):
    proc = subprocess.run(
        ["git", "-C", repo_dir, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "cat-file", "blob", spec],
        capture_output=True,
        check=False,
    )
    return proc.stdout if proc.returncode == 0 else None


def _git_is_regular_blob(repo_dir, ref, rel, run_git_fn):
    res = run_git_fn(repo_dir, "ls-tree", ref, "--", rel)
    if res.returncode != 0:
        return False
    lines = [ln for ln in res.stdout.splitlines() if ln.strip()]
    return len(lines) == 1 and lines[0].startswith(("100644 blob ", "100755 blob "))


def _has_symlink_component(root_real, rel):
    cur = root_real
    for part in rel.split("/"):
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            return True
    return False


def _verify_file_unmodified(repo_dir, root_real, base_ref, rel, run_git_fn):
    if _has_symlink_component(root_real, rel):
        return None
    if not _git_is_regular_blob(repo_dir, base_ref, rel, run_git_fn):
        return None
    base_bytes = _git_blob_bytes(repo_dir, f"{base_ref}:{rel}")
    head_bytes = _git_blob_bytes(repo_dir, f"HEAD:{rel}")
    if base_bytes is None or head_bytes != base_bytes:
        return None
    abs_p = os.path.join(root_real, *rel.split("/"))
    if os.path.islink(abs_p) or not os.path.isfile(abs_p):
        return None
    if not os.path.realpath(abs_p).startswith(root_real + os.sep):
        return None
    try:
        with open(abs_p, "rb") as fh:
            disk_bytes = fh.read()
    except OSError:
        return None
    return base_bytes if disk_bytes == base_bytes else None


def _collect_imported_modules(src_bytes):
    try:
        tree = ast.parse(src_bytes)
    except (SyntaxError, ValueError):
        return None
    mods = {"sitecustomize", "usercustomize"}
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                if alias.name:
                    mods.add(alias.name.split(".")[0])
        elif isinstance(node, ast.ImportFrom):
            if node.module:
                parts = node.module.split(".")
                mods.add(parts[0])
                if node.module in ("scripts.lib", "scripts.dev"):
                    for alias in node.names:
                        if alias.name and alias.name != "*":
                            mods.add(alias.name)
                elif node.module.startswith(("scripts.lib.", "scripts.dev.")) and len(parts) >= 3:
                    mods.add(parts[2])
            if node.level > 0:
                for alias in node.names:
                    if alias.name and alias.name != "*":
                        mods.add(alias.name)
    return mods


def _list_tree_paths(repo_dir, ref, prefix, run_git_fn):
    res = run_git_fn(repo_dir, "-c", "core.quotepath=false", "ls-tree", "-r", "--name-only", ref, "--", prefix)
    if res.returncode != 0:
        return set()
    return {ln.strip() for ln in res.stdout.splitlines() if ln.strip()}


def verify_repo_gate_integrity(repo_dir, base_ref, run_git_fn):
    """Verify scripts/dev/prepush-proof-gate.py and its imported helpers are tracked & unmodified vs base_ref."""
    if not repo_dir or not base_ref:
        return False
    root_real = os.path.realpath(repo_dir)
    for drel in ("scripts", "scripts/dev", "scripts/lib"):
        if os.path.islink(os.path.join(root_real, *drel.split("/"))):
            return False

    queue, visited = [REPO_GATE_REL], set()
    for sdir, pfx in (("scripts/dev", "prepush"), ("scripts/lib", "prepush_proof_gate")):
        base_set = {
            p for p in _list_tree_paths(repo_dir, base_ref, sdir, run_git_fn)
            if posixpath.dirname(p) == sdir and posixpath.basename(p).startswith(pfx)
        }
        head_set = {
            p for p in _list_tree_paths(repo_dir, "HEAD", sdir, run_git_fn)
            if posixpath.dirname(p) == sdir and posixpath.basename(p).startswith(pfx)
        }
        if head_set != base_set:
            return False
        sdir_abs = os.path.join(root_real, *sdir.split("/"))
        disk_set = set()
        if os.path.isdir(sdir_abs):
            for entry in os.listdir(sdir_abs):
                if entry.startswith(pfx):
                    full = os.path.join(sdir_abs, entry)
                    if os.path.isdir(full) or os.path.islink(full):
                        return False
                    disk_set.add(f"{sdir}/{entry}")
        if disk_set != base_set:
            return False
        for rel in sorted(base_set):
            if rel.endswith(".py"):
                queue.append(rel)
            elif _verify_file_unmodified(repo_dir, root_real, base_ref, rel, run_git_fn) is None:
                return False

    while queue:
        rel = queue.pop(0)
        if rel in visited:
            continue
        visited.add(rel)
        raw = _verify_file_unmodified(repo_dir, root_real, base_ref, rel, run_git_fn)
        if raw is None:
            return False
        mods = _collect_imported_modules(raw)
        if mods is None:
            return False
        for mod in sorted(mods):
            for sdir in ("scripts/dev", "scripts/lib"):
                cand_py = f"{sdir}/{mod}.py"
                cand_pkg = f"{sdir}/{mod}"
                if _git_is_regular_blob(repo_dir, base_ref, cand_py, run_git_fn):
                    if cand_py not in visited:
                        queue.append(cand_py)
                else:
                    if os.path.lexists(os.path.join(root_real, *cand_py.split("/"))):
                        return False
                    if _list_tree_paths(repo_dir, "HEAD", cand_py, run_git_fn):
                        return False
                base_pkg = _list_tree_paths(repo_dir, base_ref, cand_pkg, run_git_fn)
                if base_pkg:
                    if _list_tree_paths(repo_dir, "HEAD", cand_pkg, run_git_fn) != base_pkg:
                        return False
                    pkg_abs = os.path.join(root_real, *cand_pkg.split("/"))
                    if os.path.islink(pkg_abs) or not os.path.isdir(pkg_abs):
                        return False
                    disk_pkg = set()
                    for dp, dns, fns in os.walk(pkg_abs):
                        if any(os.path.islink(os.path.join(dp, d)) for d in dns):
                            return False
                        for fn in fns:
                            if fn.endswith(".pyc") or os.path.basename(dp) == "__pycache__":
                                continue
                            disk_pkg.add(os.path.relpath(os.path.join(dp, fn), root_real).replace(os.sep, "/"))
                    if disk_pkg != base_pkg:
                        return False
                    for p in sorted(base_pkg):
                        if p.endswith(".py"):
                            queue.append(p)
                        elif _verify_file_unmodified(repo_dir, root_real, base_ref, p, run_git_fn) is None:
                            return False
                else:
                    if os.path.lexists(os.path.join(root_real, *cand_pkg.split("/"))):
                        return False
                    if _list_tree_paths(repo_dir, "HEAD", cand_pkg, run_git_fn):
                        return False
    return True


def can_delegate_repo_gate(repo_dir, base_ref="", trusted_root=None, run_git_fn=None):
    """Return True iff trust, origin, and unmodified base-ref integrity permit running repo gate."""
    if os.environ.get("KIT_GLOBAL_HOOK") or not repo_dir or not base_ref or run_git_fn is None:
        return False
    if not is_root_trusted(repo_dir, trusted_root):
        return False
    if not has_trusted_eshu_origin(repo_dir, run_git_fn):
        return False
    return verify_repo_gate_integrity(repo_dir, base_ref, run_git_fn)
