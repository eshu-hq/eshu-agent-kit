#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Patch-file and diff-header target extraction for bash-write-targets.py.

Resolves target paths written by `git apply` and `patch` when a literal patch
file is given (by operand, `-i`/`--input`, or `<` stdin redirection), honoring
`-p`/`--strip`, `-d`/`--directory`, `-R`/`--reverse`, `-o`/`--output`, and
read-only check flags (`--check`/`--stat`/`--numstat`/`--summary`/`--cached`/
`--dry-run`/`-C`). Fails open on missing, unreadable, dynamic, or oversized
patch files and on piped stdin with no literal patch file.

Imported by bash_write_extra.py; not run on its own.
"""
import os
import re

MAX_PATCH_BYTES = 1024 * 1024  # 1 MiB cap so huge diffs never stall a hook

GIT_APPLY_READONLY = frozenset(("--check", "--stat", "--numstat", "--summary", "--cached"))
GIT_APPLY_LONG_VAL = frozenset(("--whitespace", "--include", "--exclude", "--build-fake-ancestor"))
PATCH_LONG_VAL = frozenset((
    "--prefix", "--basename-prefix", "--suffix", "--version-control",
    "--fuzz", "--ifdef", "--get", "--reject-file", "--quoting-style",
    "--reject-format", "--read-only",
))

HUNK_RE = re.compile(r"^@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@")
TRAIL_TS_RE = re.compile(r"\s+(?:\d{4}-\d{2}-\d{2}\b.*|\((?:working tree|revision \d+)\))$")


def parse_nonneg_int(word, dyn):
    if dyn or not word or not word.isdigit():
        return None
    return int(word)


def unquote_c_path(text):
    """Unquote a git C-quoted path like `"a/foo \\"bar\\".go"`."""
    out = []
    i, n = 1, len(text)
    while i < n:
        ch = text[i]
        if ch == '"':
            return "".join(out), i + 1
        if ch == "\\" and i + 1 < n:
            nxt = text[i + 1]
            out.append("\t" if nxt == "t" else ("\n" if nxt == "n" else nxt))
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out), n


def extract_header_path(rest):
    rest = rest.rstrip("\r\n")
    if rest.startswith('"'):
        val, _ = unquote_c_path(rest)
        return val
    if "\t" in rest:
        return rest.split("\t", 1)[0]
    return TRAIL_TS_RE.sub("", rest).strip()


def parse_diff_git_pair(rest):
    rest = rest.rstrip("\r\n").strip()
    if not rest:
        return None, None
    if rest.startswith('"'):
        old, pos = unquote_c_path(rest)
        tail = rest[pos:].lstrip(" ")
        new = unquote_c_path(tail)[0] if tail.startswith('"') else tail
        return old, new
    parts = rest.split(" ")
    if len(parts) == 2:
        return parts[0], parts[1]
    if len(parts) > 2:
        mid = (len(rest) - 1) // 2
        if rest[mid] == " ":
            left, right = rest[:mid], rest[mid + 1:]
            if "/" in left and "/" in right and left.split("/", 1)[1] == right.split("/", 1)[1]:
                return left, right
        idx = rest.find(" b/")
        if idx > 0:
            return rest[:idx], rest[idx + 1:]
        return parts[0], parts[-1]
    return None, None


def strip_components(path, strip):
    if not path or path == "/dev/null":
        return None
    if strip <= 0:
        return path
    cur = path
    for _ in range(strip):
        m = re.search(r"/+", cur)
        if not m:
            return None
        cur = cur[m.end():]
    return cur or None


def pick_pair_target(old_p, new_p, reverse):
    primary = old_p if reverse else new_p
    secondary = new_p if reverse else old_p
    if primary and primary != "/dev/null":
        return primary
    if secondary and secondary != "/dev/null":
        return secondary
    return None


def parse_patch_targets(patch_path, strip, reverse=False):
    """Extract target file paths from a literal unified/git/context patch."""
    try:
        if not patch_path or not os.path.isfile(patch_path):
            return []
        if os.path.getsize(patch_path) > MAX_PATCH_BYTES:
            return []
        with open(patch_path, "rb") as fh:
            lines = fh.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []
    found = []

    def record(raw, nstrip):
        rel = strip_components(raw, nstrip)
        if rel and rel not in found:
            found.append(rel)

    old_rem = 0
    new_rem = 0
    i, n = 0, len(lines)
    while i < n:
        line = lines[i]
        if old_rem > 0 or new_rem > 0:
            if line == "" or line.startswith(" "):
                old_rem = max(0, old_rem - 1)
                new_rem = max(0, new_rem - 1)
                i += 1
                continue
            if line.startswith("-"):
                old_rem = max(0, old_rem - 1)
                i += 1
                continue
            if line.startswith("+"):
                new_rem = max(0, new_rem - 1)
                i += 1
                continue
            if line.startswith("\\"):
                i += 1
                continue
            old_rem = 0
            new_rem = 0
        m = HUNK_RE.match(line)
        if m:
            old_rem = int(m.group(1)) if m.group(1) is not None else 1
            new_rem = int(m.group(2)) if m.group(2) is not None else 1
            i += 1
            continue
        if line.startswith("diff --git "):
            old_p, new_p = parse_diff_git_pair(line[11:])
            chosen = pick_pair_target(old_p, new_p, reverse)
            if chosen:
                record(chosen, strip)
            i += 1
            continue
        if (not reverse and line.startswith(("rename to ", "copy to "))) or (
            reverse and line.startswith("rename from ")
        ):
            plen = 12 if line.startswith("rename from ") else (10 if line.startswith("rename to ") else 8)
            record(extract_header_path(line[plen:]), max(0, strip - 1))
            i += 1
            continue
        if line.startswith("--- ") and i + 1 < n and lines[i + 1].startswith("+++ "):
            chosen = pick_pair_target(
                extract_header_path(line[4:]), extract_header_path(lines[i + 1][4:]), reverse
            )
            if chosen:
                record(chosen, strip)
            i += 2
            continue
        if (
            line.startswith("*** ")
            and not line.endswith(" ****")
            and i + 1 < n
            and lines[i + 1].startswith("--- ")
            and not lines[i + 1].endswith(" ----")
        ):
            chosen = pick_pair_target(
                extract_header_path(line[4:]), extract_header_path(lines[i + 1][4:]), reverse
            )
            if chosen:
                record(chosen, strip)
            i += 2
            continue
        i += 1
    return found


def add_patch_targets(col, patch_path, strip, reverse, target_cwd):
    for rel in parse_patch_targets(patch_path, strip, reverse):
        col.add(rel, False, target_cwd)


def analyze_git_apply(col, args, cwd, shell_cwd, in_redirs):
    strip = 1
    reverse = False
    directory = None
    positionals = []
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--":
            positionals.extend(args[k:])
            break
        if word in GIT_APPLY_READONLY:
            return
        if word in ("-R", "--reverse"):
            reverse = True
            continue
        if word == "--directory":
            if k >= len(args):
                return
            directory = args[k]
            k += 1
            continue
        if word.startswith("--directory="):
            directory = (word.split("=", 1)[1], dyn)
            continue
        if word in GIT_APPLY_LONG_VAL:
            k += 1
            continue
        if word.startswith("--"):
            continue
        if word.startswith("-") and len(word) > 1:
            body = word[1:]
            for idx, ch in enumerate(body):
                if ch == "R":
                    reverse = True
                elif ch == "p":
                    if idx < len(body) - 1:
                        val, vdyn = body[idx + 1:], dyn
                    elif k < len(args):
                        val, vdyn = args[k]
                        k += 1
                    else:
                        return
                    parsed = parse_nonneg_int(val, vdyn)
                    if parsed is None:
                        return
                    strip = parsed
                    break
                elif ch == "C":
                    if idx == len(body) - 1:
                        k += 1
                    break
            continue
        positionals.append((word, dyn))
    target_cwd = cwd
    if directory is not None:
        target_cwd = col.resolve(directory[0], directory[1], cwd)
        if target_cwd is None:
            return
    if positionals:
        for word, dyn in positionals:
            if word == "-" and not dyn:
                if in_redirs:
                    pfile = col.resolve(in_redirs[-1][0], in_redirs[-1][1], shell_cwd)
                    add_patch_targets(col, pfile, strip, reverse, target_cwd)
            else:
                pfile = col.resolve(word, dyn, cwd)
                add_patch_targets(col, pfile, strip, reverse, target_cwd)
    elif in_redirs:
        pfile = col.resolve(in_redirs[-1][0], in_redirs[-1][1], shell_cwd)
        add_patch_targets(col, pfile, strip, reverse, target_cwd)


def analyze_patch(col, args, cwd, in_redirs):
    strip = 0
    reverse = False
    directory = None
    input_file = None
    output_file = None
    positionals = []
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--":
            positionals.extend(args[k:])
            break
        if word in ("--dry-run", "--check"):
            return
        if word == "--reverse":
            reverse = True
            continue
        if word == "--strip":
            if k >= len(args):
                return
            parsed = parse_nonneg_int(args[k][0], args[k][1])
            if parsed is None:
                return
            strip = parsed
            k += 1
            continue
        if word.startswith("--strip="):
            parsed = parse_nonneg_int(word.split("=", 1)[1], dyn)
            if parsed is None:
                return
            strip = parsed
            continue
        if word in ("--directory", "--input", "--output"):
            if k >= len(args):
                return
            if word == "--directory":
                directory = args[k]
            elif word == "--input":
                input_file = args[k]
            else:
                output_file = args[k]
            k += 1
            continue
        if word.startswith(("--directory=", "--input=", "--output=")):
            key, val = word.split("=", 1)
            if key == "--directory":
                directory = (val, dyn)
            elif key == "--input":
                input_file = (val, dyn)
            else:
                output_file = (val, dyn)
            continue
        if word in PATCH_LONG_VAL:
            k += 1
            continue
        if word.startswith("--"):
            continue
        if word.startswith("-") and len(word) > 1:
            body = word[1:]
            for idx, ch in enumerate(body):
                if ch == "C":
                    return
                if ch == "R":
                    reverse = True
                elif ch in "pdio":
                    if idx < len(body) - 1:
                        val, vdyn = body[idx + 1:], dyn
                    elif k < len(args):
                        val, vdyn = args[k]
                        k += 1
                    else:
                        return
                    if ch == "p":
                        parsed = parse_nonneg_int(val, vdyn)
                        if parsed is None:
                            return
                        strip = parsed
                    elif ch == "d":
                        directory = (val, vdyn)
                    elif ch == "i":
                        input_file = (val, vdyn)
                    else:
                        output_file = (val, vdyn)
                    break
                elif ch in "BYzVFDgr":
                    if idx == len(body) - 1:
                        k += 1
                    break
            continue
        positionals.append((word, dyn))
    target_cwd = cwd
    if directory is not None:
        target_cwd = col.resolve(directory[0], directory[1], cwd)
        if target_cwd is None:
            return
    if output_file is not None:
        col.add(output_file[0], output_file[1], target_cwd)
        return
    if positionals:
        col.add(positionals[0][0], positionals[0][1], target_cwd)
        return
    if input_file is not None and not (input_file[0] == "-" and not input_file[1]):
        pfile = col.resolve(input_file[0], input_file[1], target_cwd)
        if (not pfile or not os.path.isfile(pfile)) and target_cwd != cwd:
            pfile = col.resolve(input_file[0], input_file[1], cwd)
        add_patch_targets(col, pfile, strip, reverse, target_cwd)
    elif in_redirs:
        pfile = col.resolve(in_redirs[-1][0], in_redirs[-1][1], cwd)
        add_patch_targets(col, pfile, strip, reverse, target_cwd)
