#!/usr/bin/env python3
"""Parse PreToolUse shell payloads for `gh issue create` and `gh issue edit`.

Preserves newlines and extracts inline `--body`/`-b`, `--body-file`/`-F`
(including heredocs and here-strings on `-`), `--title`/`-t`, `--repo`/`-R`,
form/editor skip flags (`--template`/`-T`, `--web`/`-w`, `--editor`/`-e`,
`--recover`), and leading command-segment env assignments (`CLAUDE_HOOK_ALLOW`,
`KIT_ISSUE_SHAPE_GUARD_OFF`, `KIT_ISSUE_SHAPE_MODE`).

Never raises: prints JSON on stdout when one or more `gh issue create|edit`
segments exist, else prints nothing.
"""
import json
import os
import re
import sys

ALLOWED_TOOLS = {"", "bash", "run_command", "shell"}
ENV_ASSIGN_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=(.*)$", re.DOTALL)
WRAPPER_CMDS = {"env", "command", "nohup", "exec"}
GH_GLOBAL_VALUE_FLAGS = {"-R", "--repo"}


def tokenize_shell(cmd):
    """Split shell text into segments of (tokens, heredocs, here_strings).

    Respects single quotes, double quotes, backslashes, $(...) subshells,
    heredocs (<<TAG / <<'TAG' / <<"TAG" / <<-TAG), here-strings (<<<), and
    command separators (;, &&, ||, |, &, unquoted newline).
    """
    segments = []
    cur_tokens = []
    cur_heredocs = []  # list of (delimiter, strip_tabs, content_or_None)
    cur_herestrings = []
    pending_heredocs = []  # [(seg_idx, hd_idx, delimiter, strip_tabs)]

    i = 0
    n = len(cmd)

    def flush_seg():
        nonlocal cur_tokens, cur_heredocs, cur_herestrings
        if cur_tokens or cur_heredocs or cur_herestrings:
            segments.append({
                "tokens": cur_tokens,
                "heredocs": cur_heredocs,
                "herestrings": cur_herestrings,
            })
            cur_tokens = []
            cur_heredocs = []
            cur_herestrings = []

    def read_word(pos):
        """Read one shell word starting at pos; returns (raw, value, dynamic, new_pos)."""
        raw_parts = []
        val_parts = []
        dynamic = False
        while pos < n:
            ch = cmd[pos]
            if ch in " \t\r\n;|&<>":
                break
            if ch == "'":
                end = cmd.find("'", pos + 1)
                if end == -1:
                    raw_parts.append(cmd[pos:])
                    val_parts.append(cmd[pos + 1:])
                    pos = n
                else:
                    raw_parts.append(cmd[pos:end + 1])
                    val_parts.append(cmd[pos + 1:end])
                    pos = end + 1
            elif ch == '"':
                raw_parts.append(ch)
                pos += 1
                while pos < n and cmd[pos] != '"':
                    c = cmd[pos]
                    if c == "\\" and pos + 1 < n:
                        nxt = cmd[pos + 1]
                        raw_parts.append(cmd[pos:pos + 2])
                        val_parts.append(nxt if nxt in '"\\$`\n' else "\\" + nxt)
                        pos += 2
                    elif c == "$" and pos + 1 < n and cmd[pos + 1] == "(":
                        sub, pos2 = read_cmdsub(pos)
                        raw_parts.append(sub)
                        val_parts.append(sub)
                        dynamic = True
                        pos = pos2
                    else:
                        if c == "$" and pos + 1 < n and (cmd[pos + 1].isalpha() or cmd[pos + 1] in "_{"):
                            dynamic = True
                        elif c == "`":
                            dynamic = True
                        raw_parts.append(c)
                        val_parts.append(c)
                        pos += 1
                if pos < n and cmd[pos] == '"':
                    raw_parts.append('"')
                    pos += 1
            elif ch == "\\" and pos + 1 < n:
                raw_parts.append(cmd[pos:pos + 2])
                if cmd[pos + 1] != "\n":
                    val_parts.append(cmd[pos + 1])
                pos += 2
            elif ch == "$" and pos + 1 < n and cmd[pos + 1] == "(":
                sub, pos2 = read_cmdsub(pos)
                raw_parts.append(sub)
                val_parts.append(sub)
                dynamic = True
                pos = pos2
            else:
                if ch == "$" and pos + 1 < n and (cmd[pos + 1].isalpha() or cmd[pos + 1] in "_{'"):
                    if cmd[pos + 1] == "'":
                        # ANSI-C $'...' quoting
                        end = pos + 2
                        buf = []
                        while end < n and cmd[end] != "'":
                            if cmd[end] == "\\" and end + 1 < n:
                                esc = cmd[end + 1]
                                m = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", "'": "'"}
                                buf.append(m.get(esc, "\\" + esc))
                                end += 2
                            else:
                                buf.append(cmd[end])
                                end += 1
                        raw_parts.append(cmd[pos:end + 1])
                        val_parts.append("".join(buf))
                        pos = min(end + 1, n)
                        continue
                    dynamic = True
                elif ch == "`":
                    dynamic = True
                raw_parts.append(ch)
                val_parts.append(ch)
                pos += 1
        return "".join(raw_parts), "".join(val_parts), dynamic, pos

    def read_cmdsub(pos):
        """Read $( ... ) starting at pos, balancing parens and skipping quotes/heredocs."""
        start = pos
        pos += 2
        depth = 1
        pending = []
        while pos < n and depth > 0:
            c = cmd[pos]
            if c == "\n":
                pos += 1
                if pending:
                    for delim, strip_tabs in pending:
                        while pos < n:
                            nl = cmd.find("\n", pos)
                            line = cmd[pos:] if nl == -1 else cmd[pos:nl]
                            pos = n if nl == -1 else nl + 1
                            chk = line.lstrip("\t") if strip_tabs else line
                            if chk == delim:
                                break
                    pending = []
            elif c == "<" and cmd[pos:pos + 2] == "<<" and cmd[pos:pos + 3] != "<<<":
                pos += 2
                strip_tabs = pos < n and cmd[pos] == "-"
                if strip_tabs:
                    pos += 1
                while pos < n and cmd[pos] in " \t":
                    pos += 1
                _, delim, _, pos = read_word(pos)
                if delim:
                    pending.append((delim, strip_tabs))
            elif c == "'":
                end = cmd.find("'", pos + 1)
                pos = n if end == -1 else end + 1
            elif c == '"':
                pos += 1
                while pos < n and cmd[pos] != '"':
                    pos += 2 if (cmd[pos] == "\\" and pos + 1 < n) else 1
                pos = min(pos + 1, n)
            elif c == "\\" and pos + 1 < n:
                pos += 2
            elif c == "(":
                depth += 1
                pos += 1
            elif c == ")":
                depth -= 1
                pos += 1
            else:
                pos += 1
        return cmd[start:pos], pos

    def consume_heredocs(pos):
        nonlocal pending_heredocs
        if not pending_heredocs:
            return pos
        for seg_idx, hd_idx, delim, strip_tabs in pending_heredocs:
            lines = []
            while pos < n:
                nl = cmd.find("\n", pos)
                if nl == -1:
                    line = cmd[pos:]
                    pos = n
                else:
                    line = cmd[pos:nl]
                    pos = nl + 1
                check = line.lstrip("\t") if strip_tabs else line
                if check == delim:
                    break
                lines.append(check if strip_tabs else line)
            content = "\n".join(lines) + ("\n" if lines else "")
            if seg_idx < len(segments):
                segments[seg_idx]["heredocs"][hd_idx] = content
            else:
                cur_heredocs[hd_idx] = content
        pending_heredocs = []
        return pos

    while i < n:
        ch = cmd[i]
        if ch in " \t\r":
            i += 1
            continue
        if ch == "\n":
            flush_seg()
            i += 1
            i = consume_heredocs(i)
            continue
        if ch == "#":
            nl = cmd.find("\n", i)
            i = n if nl == -1 else nl
            continue
        if ch == ";":
            flush_seg()
            i += 1
            continue
        if ch in "|&":
            flush_seg()
            if i + 1 < n and cmd[i + 1] == ch:
                i += 2
            else:
                i += 1
            continue
        if ch == "<":
            if cmd[i:i + 3] == "<<<":
                i += 3
                while i < n and cmd[i] in " \t":
                    i += 1
                _, val, dyn, i = read_word(i)
                cur_herestrings.append((val, dyn))
                continue
            if cmd[i:i + 2] == "<<":
                i += 2
                strip_tabs = False
                if i < n and cmd[i] == "-":
                    strip_tabs = True
                    i += 1
                while i < n and cmd[i] in " \t":
                    i += 1
                _, delim, _, i = read_word(i)
                hd_idx = len(cur_heredocs)
                cur_heredocs.append("")
                pending_heredocs.append((len(segments), hd_idx, delim, strip_tabs))
                continue
            # Regular input redirect
            i += 1
            while i < n and cmd[i] in " \t":
                i += 1
            _, _, _, i = read_word(i)
            continue
        if ch == ">":
            i += 2 if cmd[i:i + 2] in (">>", ">&") else 1
            while i < n and cmd[i] in " \t":
                i += 1
            _, _, _, i = read_word(i)
            continue

        raw, val, dyn, i = read_word(i)
        if raw:
            cur_tokens.append((raw, val, dyn))

    flush_seg()
    return segments


def unwrap_cat_heredoc(val):
    """Unwrap $(cat <<'EOF'\n...\nEOF) or $(cat <<EOF\n...\nEOF) inside --body."""
    m = re.match(
        r"^\$\(\s*cat\s+<<(-?)\s*(['\"]?)([A-Za-z0-9_.-]+)\2[^\n]*\n(.*)\)\s*$",
        val,
        re.DOTALL,
    )
    if not m:
        return None
    strip_tabs, _, delim, rest = m.group(1) == "-", m.group(2), m.group(3), m.group(4)
    out = []
    for line in rest.splitlines():
        chk = line.lstrip("\t") if strip_tabs else line
        if chk == delim:
            return "\n".join(out) + ("\n" if out else "")
        out.append(chk if strip_tabs else line)
    return None


def parse_gh_issue_segment(seg):
    tokens = seg["tokens"]
    if not tokens:
        return None

    env_vars = {}
    idx = 0
    while idx < len(tokens):
        raw, val, _ = tokens[idx]
        m = ENV_ASSIGN_RE.match(val)
        if m and raw[0] not in "'\"":
            env_vars[m.group(1)] = m.group(2)
            idx += 1
            continue
        if val in WRAPPER_CMDS:
            wrapper = val
            idx += 1
            while idx < len(tokens) and tokens[idx][1].startswith("-"):
                flag = tokens[idx][1]
                idx += 1
                if wrapper == "env" and flag in ("-u", "--unset", "-C", "--chdir") and idx < len(tokens):
                    idx += 1
            continue
        break

    if idx >= len(tokens):
        return None
    cmd_name = os.path.basename(tokens[idx][1])
    if cmd_name != "gh":
        return None
    idx += 1

    # Walk past optional global gh flags before `issue`
    repo = ""
    while idx < len(tokens):
        t = tokens[idx][1]
        if t in GH_GLOBAL_VALUE_FLAGS and idx + 1 < len(tokens):
            repo = tokens[idx + 1][1]
            idx += 2
        elif t.startswith("--repo="):
            repo = t.split("=", 1)[1]
            idx += 1
        elif t.startswith("-R") and len(t) > 2:
            repo = t[2:]
            idx += 1
        elif t.startswith("-"):
            idx += 1
        else:
            break

    if idx + 1 >= len(tokens):
        return None
    if tokens[idx][1] != "issue" or tokens[idx + 1][1] not in ("create", "edit"):
        return None
    subcmd = tokens[idx + 1][1]
    idx += 2

    info = {
        "subcmd": subcmd,
        "repo": repo,
        "env": env_vars,
        "skip_structure": False,
        "has_help": False,
        "title": None,
        "title_dynamic": False,
        "body_kind": "none",  # none | text | file | dynamic
        "body_value": "",
    }

    def take_val(cur_i, opt_val=None, opt_dyn=False):
        if opt_val is not None:
            return opt_val, opt_dyn, cur_i + 1
        if cur_i + 1 < len(tokens):
            return tokens[cur_i + 1][1], tokens[cur_i + 1][2], cur_i + 2
        return "", False, cur_i + 1

    while idx < len(tokens):
        _, t, dyn = tokens[idx]
        if t in ("-h", "--help"):
            info["has_help"] = True
            idx += 1
        elif t in ("-R", "--repo"):
            v, _, idx = take_val(idx)
            info["repo"] = v
        elif t.startswith("--repo="):
            info["repo"] = t.split("=", 1)[1]
            idx += 1
        elif t.startswith("-R") and len(t) > 2:
            info["repo"] = t[2:]
            idx += 1
        elif t in ("-T", "--template", "-w", "--web", "-e", "--editor", "--recover") or t.startswith("--template="):
            info["skip_structure"] = True
            if t in ("-T", "--template") and idx + 1 < len(tokens):
                idx += 2
            else:
                idx += 1
        elif t in ("-t", "--title") or t.startswith("--title=") or (t.startswith("-t") and len(t) > 2 and not t.startswith("--")):
            if t.startswith("--title="):
                v, d, idx = take_val(idx, t.split("=", 1)[1], dyn)
            elif t.startswith("-t") and len(t) > 2:
                v, d, idx = take_val(idx, t[2:], dyn)
            else:
                v, d, idx = take_val(idx)
            info["title"] = v
            info["title_dynamic"] = d
        elif t in ("-b", "--body") or t.startswith("--body=") or (t.startswith("-b") and len(t) > 2 and not t.startswith("--")):
            if t.startswith("--body="):
                v, d, idx = take_val(idx, t.split("=", 1)[1], dyn)
            elif t.startswith("-b") and len(t) > 2:
                v, d, idx = take_val(idx, t[2:], dyn)
            else:
                v, d, idx = take_val(idx)
            if d:
                unwrapped = unwrap_cat_heredoc(v)
                if unwrapped is not None:
                    info["body_kind"] = "text"
                    info["body_value"] = unwrapped
                else:
                    info["body_kind"] = "dynamic"
                    info["body_value"] = ""
            else:
                info["body_kind"] = "text"
                info["body_value"] = v
        elif t in ("-F", "--body-file") or t.startswith("--body-file=") or (t.startswith("-F") and len(t) > 2 and not t.startswith("--")):
            if t.startswith("--body-file="):
                v, d, idx = take_val(idx, t.split("=", 1)[1], dyn)
            elif t.startswith("-F") and len(t) > 2:
                v, d, idx = take_val(idx, t[2:], dyn)
            else:
                v, d, idx = take_val(idx)
            if d:
                info["body_kind"] = "dynamic"
                info["body_value"] = ""
            elif v == "-":
                if seg["heredocs"]:
                    info["body_kind"] = "text"
                    info["body_value"] = seg["heredocs"][0]
                elif seg["herestrings"] and not seg["herestrings"][0][1]:
                    info["body_kind"] = "text"
                    info["body_value"] = seg["herestrings"][0][0]
                else:
                    info["body_kind"] = "dynamic"
                    info["body_value"] = ""
            else:
                info["body_kind"] = "file"
                info["body_value"] = v
        else:
            idx += 1

    if info["has_help"]:
        return None
    return info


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
    if not cmd or "gh" not in cmd or "issue" not in cmd:
        return 0

    sid = str(d.get("session_id") or d.get("thread_id") or d.get("conversation_id") or "").strip()
    cwd = str(d.get("cwd") or "").strip()

    matches = []
    for seg in tokenize_shell(cmd):
        parsed = parse_gh_issue_segment(seg)
        if parsed is not None:
            matches.append(parsed)

    if not matches:
        return 0

    sys.stdout.write(json.dumps({"session_id": sid, "cwd": cwd, "matches": matches}))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
