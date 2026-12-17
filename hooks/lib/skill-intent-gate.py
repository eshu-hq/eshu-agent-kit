#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Wave 3: command-intent skill gating for Bash / run_command / bash.

Maps high-impact workflow commands (which have no edited file path) to the
mandatory project skills that govern them, so those skills stay lazy (0 tokens
upfront) yet cannot be skipped or forgotten after compaction.

Stdin: Claude-shaped PreToolUse Bash JSON payload.
Stdout:
  Line 1: required skill IDs (space-separated) or empty
  Line 2: short human note explaining why the command is governed
Always exits 0 (fail open on unparseable input or non-matching commands).
"""
import json
import os
import re
import shlex
import sys

# Strip leading env assignments and wrapper prefixes per command segment.
WRAPPERS = frozenset({"env", "sudo", "command", "builtin", "exec", "nohup", "time"})
SEGMENT_SPLIT_RE = re.compile(r"(?:&&|\|\||[;\n|])")


def _strip_comments_and_heredocs(cmd):
    """Drop heredoc bodies and unquoted `#` comments without executing shell."""
    out_lines = []
    heredoc_delim = None
    for line in cmd.splitlines():
        if heredoc_delim is not None:
            if line.strip() == heredoc_delim:
                heredoc_delim = None
            continue
        m = re.search(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", line)
        if m:
            heredoc_delim = m.group(1)
        out_lines.append(line)
    return "\n".join(out_lines)


def _tokenize_segment(seg):
    try:
        toks = shlex.split(seg, comments=True)
    except ValueError:
        toks = seg.split()
    i = 0
    while i < len(toks):
        t = toks[i]
        if "=" in t and not t.startswith("-") and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t):
            i += 1
            continue
        if t in WRAPPERS:
            i += 1
            while i < len(toks) and toks[i].startswith("-"):
                i += 1
            continue
        break
    return toks[i:]


def _has_flag(toks, *flags):
    return any(t in flags for t in toks)


def _match_segment(toks):
    if not toks:
        return [], ""
    head = os.path.basename(toks[0])

    # 1. `gh pr create` -> code-review + executor-preflight
    if head == "gh" and len(toks) >= 3 and toks[1] == "pr" and toks[2] == "create":
        if not _has_flag(toks[3:], "-h", "--help"):
            return (
                ["eshu-code-review", "eshu-executor-preflight"],
                "opening a PR requires pre-push review and executor preflight",
            )

    # 2. `gh api graphql` with resolveReviewThread -> resolve-review-threads
    if head == "gh" and len(toks) >= 3 and toks[1] == "api":
        if not _has_flag(toks[2:], "-h", "--help"):
            joined = " ".join(toks[2:])
            if "resolveReviewThread" in joined:
                return (
                    ["resolve-review-threads"],
                    "resolving PR review threads requires verified-at-HEAD classification",
                )

    # 3. `git tag vX.Y.Z` (creating a release tag, not listing/deleting/verifying) -> release
    if head == "git":
        rest = toks[1:]
        while len(rest) >= 2 and rest[0] in ("-C", "-c", "--git-dir", "--work-tree"):
            rest = rest[2:]
        if rest and rest[0] == "tag":
            targs = rest[1:]
            if not _has_flag(targs, "-l", "--list", "-d", "--delete", "-v", "--verify", "-h", "--help"):
                for a in targs:
                    if not a.startswith("-") and re.match(r"^(?:.*/)?v[0-9]+\.[0-9]+", a):
                        return (
                            ["eshu-release"],
                            "cutting a release tag requires the release verification workflow",
                        )

    return [], ""


def main():
    try:
        d = json.loads(sys.stdin.read())
    except ValueError:
        return 0
    if not isinstance(d, dict):
        return 0
    ti = d.get("tool_input") if isinstance(d.get("tool_input"), dict) else {}
    cmd = ti.get("command")
    if not isinstance(cmd, str) or not cmd.strip():
        return 0

    cleaned = _strip_comments_and_heredocs(cmd)
    # Fast prefilter before lexing: skip commands that mention none of the verbs.
    if not ("gh" in cleaned or "tag" in cleaned):
        return 0

    ids = []
    notes = []
    for seg in SEGMENT_SPLIT_RE.split(cleaned):
        seg = seg.strip()
        if not seg:
            continue
        toks = _tokenize_segment(seg)
        s_ids, s_note = _match_segment(toks)
        for sid in s_ids:
            if sid not in ids:
                ids.append(sid)
        if s_note and s_note not in notes:
            notes.append(s_note)
    if ids:
        sys.stdout.write(" ".join(ids) + "\n" + "; ".join(notes) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
