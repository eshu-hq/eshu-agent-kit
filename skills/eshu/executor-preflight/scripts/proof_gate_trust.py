#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_trust.py - trusted-root, eshu-hq origin, node_modules guard, and
# isolated default-branch blob extraction gating delegation to a repo's
# scripts/dev/prepush-proof-gate.py.

import os
import posixpath
import re
import subprocess

REPO_GATE_REL = "scripts/dev/prepush-proof-gate.py"
TRUSTED_DEFAULT_REFS = (
    "refs/remotes/origin/main",
    "refs/remotes/origin/master",
)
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


def has_tracked_node_modules(repo_dir, run_git_fn):
    """Return True if any node_modules path is tracked in index or HEAD (fail-closed on git error)."""
    if not repo_dir or run_git_fn is None:
        return True
    for args in (
        ("ls-files", "-z"),
        ("ls-tree", "-r", "-z", "--name-only", "HEAD"),
    ):
        res = run_git_fn(repo_dir, *args)
        if res.returncode != 0:
            return True
        for rel in res.stdout.split("\x00"):
            if rel and any(part.casefold() == "node_modules" for part in rel.split("/")):
                return True
    return False


def resolve_trusted_default_ref(repo_dir, run_git_fn):
    """Resolve trusted remote default branch ref (origin/HEAD -> origin/main|origin/master); never --base or local main."""
    if not repo_dir or run_git_fn is None:
        return ""
    sym = run_git_fn(repo_dir, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD")
    if sym.returncode == 0:
        target = sym.stdout.strip()
        if target not in TRUSTED_DEFAULT_REFS:
            return ""
        if (
            run_git_fn(repo_dir, "show-ref", "--verify", "--quiet", target).returncode == 0
            and run_git_fn(repo_dir, "rev-parse", "--verify", "--quiet", f"{target}^{{commit}}").returncode == 0
        ):
            return target
        return ""
    for cand in TRUSTED_DEFAULT_REFS:
        if (
            run_git_fn(repo_dir, "show-ref", "--verify", "--quiet", cand).returncode == 0
            and run_git_fn(repo_dir, "rev-parse", "--verify", "--quiet", f"{cand}^{{commit}}").returncode == 0
        ):
            return cand
    return ""


def _git_blob_bytes(repo_dir, spec):
    proc = subprocess.run(
        ["git", "-C", repo_dir, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "cat-file", "blob", spec],
        capture_output=True,
        check=False,
    )
    return proc.stdout if proc.returncode == 0 else None


def _git_is_regular_blob(repo_dir, ref, rel, run_git_fn):
    res = run_git_fn(repo_dir, "ls-tree", "-z", ref, "--", rel)
    if res.returncode != 0:
        return False
    entries = [e for e in res.stdout.split("\x00") if e]
    if len(entries) != 1 or "\t" not in entries[0]:
        return False
    meta, path = entries[0].split("\t", 1)
    return path == rel and meta.startswith(("100644 blob ", "100755 blob "))


def list_trusted_gate_blobs(repo_dir, default_ref, run_git_fn):
    """Return regular-blob paths to extract from default_ref, or [] if invalid/absent."""
    if not repo_dir or not default_ref or run_git_fn is None:
        return []
    if not _git_is_regular_blob(repo_dir, default_ref, REPO_GATE_REL, run_git_fn):
        return []

    lib_node = run_git_fn(repo_dir, "ls-tree", "-z", default_ref, "--", "scripts/lib")
    if lib_node.returncode != 0:
        return []
    lib_entries = [e for e in lib_node.stdout.split("\x00") if e]
    helpers = []
    if lib_entries:
        if len(lib_entries) != 1 or not lib_entries[0].startswith("040000 tree "):
            return []
        res = run_git_fn(repo_dir, "ls-tree", "-z", default_ref, "--", "scripts/lib/")
        if res.returncode != 0:
            return []
        for entry in res.stdout.split("\x00"):
            if not entry or "\t" not in entry:
                continue
            meta, rel = entry.split("\t", 1)
            if posixpath.dirname(rel) != "scripts/lib" or ".." in rel.split("/"):
                continue
            base = posixpath.basename(rel)
            if not base.startswith("prepush_proof_gate"):
                continue
            if base.endswith((".py", ".mjs")):
                if not meta.startswith(("100644 blob ", "100755 blob ")):
                    return []
                helpers.append(rel)
    return [REPO_GATE_REL, *sorted(helpers)]


def extract_trusted_repo_gate(repo_dir, default_ref, dest_dir, run_git_fn):
    """Extract only regular non-symlink gate blobs from default_ref into isolated dest_dir."""
    blobs = list_trusted_gate_blobs(repo_dir, default_ref, run_git_fn)
    if not blobs:
        return ""
    dest_real = os.path.realpath(dest_dir)
    for rel in blobs:
        raw = _git_blob_bytes(repo_dir, f"{default_ref}:{rel}")
        if raw is None:
            return ""
        out_path = os.path.join(dest_real, *rel.split("/"))
        parent = os.path.dirname(out_path)
        os.makedirs(parent, exist_ok=True)
        if not (os.path.realpath(parent) == dest_real or os.path.realpath(parent).startswith(dest_real + os.sep)):
            return ""
        with open(out_path, "wb") as fh:
            fh.write(raw)
    return os.path.join(dest_real, *REPO_GATE_REL.split("/"))


def resolve_delegation_ref(repo_dir, trusted_root=None, run_git_fn=None):
    """Return trusted default ref iff delegation is permitted; else empty string."""
    if os.environ.get("KIT_GLOBAL_HOOK") or not repo_dir or run_git_fn is None:
        return ""
    if not is_root_trusted(repo_dir, trusted_root):
        return ""
    if not has_trusted_eshu_origin(repo_dir, run_git_fn):
        return ""
    if has_tracked_node_modules(repo_dir, run_git_fn):
        return ""
    default_ref = resolve_trusted_default_ref(repo_dir, run_git_fn)
    if not default_ref:
        return ""
    if not list_trusted_gate_blobs(repo_dir, default_ref, run_git_fn):
        return ""
    return default_ref


def can_delegate_repo_gate(repo_dir, base_ref="", trusted_root=None, run_git_fn=None):
    """Return True iff trust, origin, node_modules, and default-branch blobs permit delegation."""
    del base_ref  # Trust is anchored strictly to the remote default branch, never --base.
    return bool(resolve_delegation_ref(repo_dir, trusted_root=trusted_root, run_git_fn=run_git_fn))
