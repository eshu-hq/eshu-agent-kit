# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Shell lexer for bash-write-targets.py.

Splits a Bash command into words, redirect operators, and command separators.
Quotes, backslashes, and $(...)/${...}/backtick spans are folded into words
(a word that carries a shell expansion is flagged dynamic), and heredoc bodies
are cut out of the token stream so code inside a body is never read as shell.
Imported by bash-write-targets.py; not run on its own.
"""

WRITE_OPS = {">", ">>", ">|", "&>", "&>>", ">&"}


def tokenize(text):
    """Return the tokens of `text`; a token is (kind, text, dynamic).

    kind is "w" (word), "op" (a redirect or heredoc operator), "sep" (a command
    separator), or "hd" (a heredoc body, placed just before the newline that
    ended the line that opened it).
    """
    toks = []
    pending = []
    state = {"cur": [], "has": False, "dyn": False, "delim": None}
    i, n = 0, len(text)

    def flush():
        if not state["has"]:
            return
        word = "".join(state["cur"])
        if state["delim"] is not None:
            pending.append((word, state["delim"]))
            state["delim"] = None
        toks.append(("w", word, state["dyn"]))
        state["cur"], state["has"], state["dyn"] = [], False, False

    def skip_balanced(pos, open_c, close_c):
        depth = 0
        while pos < n:
            if text[pos] == open_c:
                depth += 1
            elif text[pos] == close_c:
                depth -= 1
                if depth == 0:
                    return pos + 1
            pos += 1
        return n

    while i < n:
        c = text[i]
        if c == "\\":
            if i + 1 < n and text[i + 1] == "\n":
                i += 2
                continue
            if i + 1 < n:
                state["cur"].append(text[i + 1])
                state["has"] = True
            i += 2
            continue
        if c == "'":
            j = text.find("'", i + 1)
            j = n if j < 0 else j
            state["cur"].append(text[i + 1:j])
            state["has"] = True
            i = j + 1
            continue
        if c == '"':
            i += 1
            state["has"] = True
            while i < n and text[i] != '"':
                if text[i] == "\\" and i + 1 < n:
                    if text[i + 1] in '$`"\\':
                        state["cur"].append(text[i + 1])
                    elif text[i + 1] == "\n":
                        pass
                    else:
                        state["cur"].append(text[i:i + 2])
                    i += 2
                    continue
                if text[i] == "$" and i + 1 < n and text[i + 1] == "(":
                    end = skip_balanced(i + 1, "(", ")")
                    state["cur"].append(text[i:end])
                    state["dyn"] = True
                    i = end
                    continue
                if text[i] in "$`":
                    state["dyn"] = True
                state["cur"].append(text[i])
                i += 1
            i += 1
            continue
        if c == "$":
            state["dyn"] = True
            state["has"] = True
            if i + 1 < n and text[i + 1] == "(":
                end = skip_balanced(i + 1, "(", ")")
                state["cur"].append(text[i:end])
                i = end
                continue
            if i + 1 < n and text[i + 1] == "{":
                end = skip_balanced(i + 1, "{", "}")
                state["cur"].append(text[i:end])
                i = end
                continue
            state["cur"].append(c)
            i += 1
            continue
        if c == "`":
            j = text.find("`", i + 1)
            j = n - 1 if j < 0 else j
            state["cur"].append(text[i:j + 1])
            state["dyn"] = True
            state["has"] = True
            i = j + 1
            continue
        if c in " \t":
            flush()
            i += 1
            continue
        if c == "\n":
            flush()
            i += 1
            for delim, strip in pending:
                body = []
                while i < n:
                    j = text.find("\n", i)
                    line = text[i:] if j < 0 else text[i:j]
                    i = n if j < 0 else j + 1
                    check = line.lstrip("\t") if strip else line
                    if check == delim:
                        break
                    body.append(line)
                toks.append(("hd", "\n".join(body), False))
            pending = []
            toks.append(("sep", "\n", False))
            continue
        if c == "#" and not state["has"]:
            j = text.find("\n", i)
            i = n if j < 0 else j  # a comment runs to the end of the line
            continue
        if c in "<>" and i + 1 < n and text[i + 1] == "(":
            end = skip_balanced(i + 1, "(", ")")
            state["cur"].append(text[i:end])
            state["dyn"] = True
            state["has"] = True
            i = end
            continue
        if c in "<>&|;()":
            nxt = text[i + 1] if i + 1 < n else ""
            nxt2 = text[i + 2] if i + 2 < n else ""
            fd = ""
            if c in "<>" and state["has"] and "".join(state["cur"]).isdigit() and not state["dyn"]:
                fd = "".join(state["cur"])
                state["cur"], state["has"] = [], False  # fd prefix such as 2>
            else:
                flush()
            if c == "<":
                if nxt == "<" and nxt2 == "<":
                    op, step = "<<<", 3
                elif nxt == "<" and nxt2 == "-":
                    op, step = "<<-", 3
                elif nxt == "<":
                    op, step = "<<", 2
                elif nxt == ">":
                    op, step = "<>", 2
                elif nxt == "&":
                    op, step = "<&", 2
                else:
                    op = "<" if fd in ("", "0") else fd + "<"
                    step = 1
                toks.append(("op", op, False))
                if op in ("<<", "<<-"):
                    state["delim"] = op == "<<-"
                i += step
            elif c == ">":
                if nxt == ">":
                    op, step = ">>", 2
                elif nxt == "&":
                    op, step = ">&", 2
                elif nxt == "|":
                    op, step = ">|", 2
                else:
                    op, step = ">", 1
                toks.append(("op", op, False))
                i += step
            elif c == "&" and nxt == ">":
                if nxt2 == ">":
                    toks.append(("op", "&>>", False))
                    i += 3
                else:
                    toks.append(("op", "&>", False))
                    i += 2
            else:
                two = c + nxt
                if two in ("&&", "||", "|&", ";;", ";&"):
                    toks.append(("sep", two, False))
                    i += 2
                else:
                    toks.append(("sep", c, False))
                    i += 1
            continue
        state["cur"].append(c)
        state["has"] = True
        i += 1
    flush()
    return toks


def split_commands(toks):
    """Split tokens into (argv, redirect_targets, heredoc_bodies, upstream, in_redirs).

    A heredoc body belongs to every command on the line that opened it, since
    `cat <<EOF | python3 -` feeds the body to a later command in the pipeline.
    `upstream` is the argv of the command piped into this one (`a | b`), else
    None. A here-string (`<<< word`) is that command's own stdin, so its word
    joins the bodies of the command it belongs to. `in_redirs` holds `(word,
    dynamic)` pairs from stdin `<` / `0<` redirects on the command.
    """
    cmds = []
    cur_up = None
    argv, redirs, in_redirs = [], [], []
    here = []
    line_start = 0
    bodies = []
    k = 0
    while k <= len(toks):
        tok = toks[k] if k < len(toks) else ("sep", "\n", False)
        kind, text, dyn = tok
        if kind == "hd":
            bodies.append(text)
            k += 1
            continue
        if kind == "sep":
            if argv or redirs:
                cmds.append((argv, redirs, here, cur_up, in_redirs))
            if argv and text in ("|", "|&"):
                cur_up = argv
            elif not (text == "\n" and not argv and not redirs):
                cur_up = None  # a newline right after a pipe keeps its upstream
            argv, redirs, in_redirs, here = [], [], [], []
            if text == "\n":
                for idx in range(line_start, len(cmds)):
                    cmds[idx] = (
                        cmds[idx][0],
                        cmds[idx][1],
                        cmds[idx][2] + bodies,
                        cmds[idx][3],
                        cmds[idx][4],
                    )
                bodies = []
                line_start = len(cmds)
            k += 1
            continue
        if kind == "op":
            nxt = toks[k + 1] if k + 1 < len(toks) else None
            if nxt is not None and nxt[0] == "w":
                if text == "<<<":
                    here.append(nxt[1])
                elif text == "<":
                    in_redirs.append((nxt[1], nxt[2]))
                elif text in WRITE_OPS:
                    redirs.append((text, nxt[1], nxt[2]))
                k += 2
                continue
            k += 1
            continue
        argv.append((text, dyn))
        k += 1
    return cmds
