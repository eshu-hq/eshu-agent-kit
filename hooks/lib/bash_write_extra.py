#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Additional Bash write-target analyzers for bash-write-targets.py.

Handles non-redirect file-writing commands:
  * `gofmt -w` / `goimports -w` (expanding directory operands to `.go` files
    within a strict visit cap);
  * `git checkout -- PATH...` and `git restore` (excluding `--staged`-only;
    existing directory operands expand to regular files within a strict visit
    cap; `git checkout <path>` without `--` is ambiguous with branch names and
    stays out of reach);
  * `git apply` and `patch` (via `bash_patch_parse.py`);
  * `install` (excluding `-d`/`--directory`), `dd of=PATH`, and `truncate`.

Imported by bash-write-targets.py; not run on its own.
"""
import os

from bash_patch_parse import analyze_git_apply, analyze_patch

EXTRA_COMMANDS = frozenset((
    "gofmt", "goimports", "git", "patch", "gpatch",
    "install", "ginstall", "dd", "gdd", "truncate", "gtruncate",
))

MAX_WALK_ENTRIES = 2000
MAX_WALK_FILES = 256
SKIP_WALK_DIRS = frozenset((".git", "vendor", "node_modules", ".venv", "__pycache__"))

GO_VAL_FLAGS = {
    "gofmt": frozenset(("r", "cpuprofile")),
    "goimports": frozenset(("local", "srcdir", "cpuprofile")),
}
GO_BOOL_LONG = frozenset(("all", "format-only"))
GO_BOOL_SHORT = frozenset("delswv")
GO_FALSE_VALS = frozenset(("0", "f", "F", "false", "FALSE", "False"))

GIT_GLOBAL_VAL = frozenset((
    "--git-dir", "--work-tree", "--namespace",
    "--super-prefix", "--config-env", "--attr-source",
))
GIT_CHECKOUT_VAL = frozenset(("-b", "-B", "--orphan", "--conflict", "--pathspec-from-file", "-U", "--unified"))
GIT_RESTORE_LONG_VAL = frozenset(("--source", "--conflict", "--pathspec-from-file"))
INSTALL_LONG_VAL = frozenset(("--mode", "--owner", "--group", "--suffix", "--strip-program", "--flags"))


def walk_go_dir(col, root_dir, cwd):
    """Add `.go` files under an existing directory, with a strict visit cap."""
    entries = 0
    added = 0
    for cur, dirs, files in os.walk(root_dir, followlinks=False):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_WALK_DIRS and not d.startswith("."))
        for fname in sorted(files):
            entries += 1
            if entries > MAX_WALK_ENTRIES or added >= MAX_WALK_FILES:
                return
            if fname.endswith(".go") and not fname.startswith("."):
                col.add(os.path.join(cur, fname), False, cwd)
                added += 1


def walk_dir_files(col, root_dir, cwd):
    """Add regular files under an existing directory, with a strict visit cap."""
    entries = 0
    added = 0
    for cur, dirs, files in os.walk(root_dir, followlinks=False):
        dirs[:] = sorted(
            d for d in dirs
            if d not in SKIP_WALK_DIRS and not os.path.islink(os.path.join(cur, d))
        )
        for fname in sorted(files):
            entries += 1
            if entries > MAX_WALK_ENTRIES or added >= MAX_WALK_FILES:
                return
            full = os.path.join(cur, fname)
            if not os.path.islink(full) and os.path.isfile(full):
                col.add(full, False, cwd)
                added += 1
        entries += len(dirs)
        if entries > MAX_WALK_ENTRIES:
            return


def add_git_pathspec(col, word, dyn, cwd):
    path = col.resolve(word, dyn, cwd)
    if path is None:
        return
    if os.path.isdir(path):
        walk_dir_files(col, path, cwd)
    else:
        col.add(word, dyn, cwd)


def analyze_gofmt(col, name, args, cwd):
    val_flags = GO_VAL_FLAGS[name]
    write = False
    positionals = []
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--":
            positionals.extend(args[k:])
            break
        if not word.startswith("-") or word == "-":
            positionals.append((word, dyn))
            continue
        is_double = word.startswith("--")
        body = word[2:] if is_double else word[1:]
        if "=" in body:
            flag, val = body.split("=", 1)
            if flag == "w":
                write = val not in GO_FALSE_VALS
            continue
        if body in val_flags:
            k += 1
            continue
        if body == "w":
            write = True
        elif body in GO_BOOL_LONG:
            continue
        elif not is_double and body and set(body) <= GO_BOOL_SHORT:
            if "w" in body:
                write = True
    if not write:
        return
    for word, dyn in positionals:
        path = col.resolve(word, dyn, cwd)
        if path is None:
            continue
        if os.path.isdir(path):
            walk_go_dir(col, path, cwd)
        else:
            col.add(word, dyn, cwd)


def analyze_git_checkout(col, args, cwd):
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--" and not dyn:
            for target, tdyn in args[k:]:
                add_git_pathspec(col, target, tdyn, cwd)
            return
        if word in GIT_CHECKOUT_VAL:
            k += 1


def analyze_git_restore(col, args, cwd):
    staged = False
    worktree = False
    positionals = []
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--" and not dyn:
            positionals.extend(args[k:])
            break
        if word.startswith("--"):
            if word == "--staged":
                staged = True
            elif word == "--worktree":
                worktree = True
            elif word in GIT_RESTORE_LONG_VAL:
                k += 1
            continue
        if word.startswith("-") and len(word) > 1:
            body = word[1:]
            for idx, ch in enumerate(body):
                if ch == "S":
                    staged = True
                elif ch == "W":
                    worktree = True
                elif ch == "s":
                    if idx == len(body) - 1:
                        k += 1
                    break
            continue
        positionals.append((word, dyn))
    if staged and not worktree:
        return
    for word, dyn in positionals:
        add_git_pathspec(col, word, dyn, cwd)


def analyze_git(col, args, cwd, in_redirs):
    eff_cwd = cwd
    k = 0
    while k < len(args):
        word, dyn = args[k]
        if word == "-C":
            if k + 1 >= len(args):
                return
            d_word, d_dyn = args[k + 1]
            eff_cwd = None if d_dyn else col.resolve(d_word, False, eff_cwd)
            k += 2
            continue
        if word.startswith("-C") and len(word) > 2:
            eff_cwd = None if dyn else col.resolve(word[2:], False, eff_cwd)
            k += 1
            continue
        if word == "-c":
            k += 2
            continue
        if word.startswith("-c") and len(word) > 2:
            k += 1
            continue
        if word in GIT_GLOBAL_VAL:
            k += 2
            continue
        if word.startswith("-"):
            k += 1
            continue
        if dyn:
            return
        subcmd = word
        sub_args = args[k + 1:]
        if subcmd == "checkout":
            analyze_git_checkout(col, sub_args, eff_cwd)
        elif subcmd == "restore":
            analyze_git_restore(col, sub_args, eff_cwd)
        elif subcmd == "apply":
            analyze_git_apply(col, sub_args, eff_cwd, cwd, in_redirs)
        return


def analyze_install(col, args, cwd):
    target_dir = None
    no_target_dir = False
    operands = []
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--":
            operands.extend(args[k:])
            break
        if word == "--directory":
            return
        if word == "--no-target-directory":
            no_target_dir = True
            continue
        if word == "--target-directory":
            if k < len(args):
                target_dir = args[k]
                k += 1
            continue
        if word.startswith("--target-directory="):
            target_dir = (word.split("=", 1)[1], dyn)
            continue
        if word in INSTALL_LONG_VAL:
            k += 1
            continue
        if word.startswith("--"):
            continue
        if word.startswith("-") and len(word) > 1:
            body = word[1:]
            for idx, ch in enumerate(body):
                if ch == "d":
                    return
                if ch == "T":
                    no_target_dir = True
                elif ch == "t":
                    if idx < len(body) - 1:
                        target_dir = (body[idx + 1:], dyn)
                    elif k < len(args):
                        target_dir = args[k]
                        k += 1
                    break
                elif ch in "mogSBf":
                    if idx == len(body) - 1:
                        k += 1
                    break
            continue
        operands.append((word, dyn))
    if target_dir is not None:
        col.add_into(target_dir, operands, cwd, force_dir=True)
    elif len(operands) >= 2:
        if no_target_dir:
            col.add(operands[-1][0], operands[-1][1], cwd)
        else:
            col.add_into(operands[-1], operands[:-1], cwd)


def analyze_dd(col, args, cwd):
    for word, dyn in args:
        if word.startswith("of="):
            col.add(word[3:], dyn, cwd)


def analyze_truncate(col, args, cwd):
    operands = []
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--":
            operands.extend(args[k:])
            break
        if word in ("--size", "--reference"):
            k += 1
            continue
        if word.startswith("--"):
            continue
        if word.startswith("-") and len(word) > 1:
            body = word[1:]
            for idx, ch in enumerate(body):
                if ch in "sr":
                    if idx == len(body) - 1:
                        k += 1
                    break
            continue
        operands.append((word, dyn))
    for word, dyn in operands:
        col.add(word, dyn, cwd)


def analyze_extra(col, name, args, cwd, in_redirs):
    if name in ("gofmt", "goimports"):
        analyze_gofmt(col, name, args, cwd)
    elif name == "git":
        analyze_git(col, args, cwd, in_redirs)
    elif name in ("patch", "gpatch"):
        analyze_patch(col, args, cwd, in_redirs)
    elif name in ("install", "ginstall"):
        analyze_install(col, args, cwd)
    elif name in ("dd", "gdd"):
        analyze_dd(col, args, cwd)
    elif name in ("truncate", "gtruncate"):
        analyze_truncate(col, args, cwd)
