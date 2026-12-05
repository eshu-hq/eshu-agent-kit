#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""List the file paths a Bash PreToolUse payload would write.

Reads one PreToolUse payload on stdin. When it is a Bash call whose
`tool_input.command` is a string, prints the 12-character session id, the
working directory it resolved paths against, and then one absolute, normalized
path per line for every file the command writes, so skill-nudge.sh can run the
same governed-path check it runs for an Edit.

Recognized writes:
  * `>`, `>>`, `>|`, `&>`, `&>>` and `N>` redirects (never `>&2`, `2>&1`, or a
    target under /dev/);
  * `tee [-a] FILE...`;
  * `sed -i` (GNU `-i`, `-i.bak`, `--in-place`, and BSD `-i ''`/`-i .bak`) and
    `perl -i`/`-pi`;
  * `cp`/`mv` destinations, including `-t DIR` and an existing directory;
  * (only in a python/perl `-c`/`-e` argument, or in a heredoc body or literal
    `echo`/`printf` pipe when stdin is the program) a literal path
    in Python `open(p, 'w'|'a'|'x'|'r+'...)`,
    `Path(p).write_text(`/`write_bytes(`/`.open('w')` (also through a simple
    `name = 'lit'` or `name = Path('lit')` binding), and Perl `open(FH, '>',
    'p')` or `open(FH, '>p')`.

Heredoc bodies are skipped for the shell scan (a Go `if a > b` is not a
redirect) but still scanned for the Python and Perl writes. A bare name is
resolved against the payload `cwd`, tracking `cd DIR` within the command.

Anything dynamic ($VAR, $(...), globs, `cd "$X"`) is unresolvable and skipped:
the caller fails open when no path is printed. An internal error exits 3 with a
one-line reason on stderr; the caller still fails open, and records the error.
"""
import json
import os
import re
import sys

sys.dont_write_bytecode = True  # never drop __pycache__ into a consumer repo
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bash_shell_lex import split_commands, tokenize  # noqa: E402

MAX_DEPTH = 3
SHELLS = {"sh", "bash", "dash", "zsh", "ksh"}
WRAPPERS = {"sudo", "env", "time", "nohup", "command", "exec", "builtin", "nice"}
WRAPPER_VAL_FLAGS = {
    "sudo": {"-u", "-g", "-C", "-h", "-p", "-r", "-t"},
    "env": {"-u", "-C"},
    "nice": {"-n"},
}
# Runners whose `run` subcommand launches the program that follows it, and the
# options of each that take a separate value operand.
RUN_VAL_FLAGS = {
    "uv": {"--with", "--with-editable", "--with-requirements", "--python", "-p", "--project",
           "--directory", "--extra", "--group", "--env-file", "--package"},
    "poetry": {"-C", "--directory", "--project"},
    "pipx": {"--spec", "--python", "--pip-args", "--index-url"},
}
# `uvx PROG` is `uv tool run PROG`: no `run` word follows, the program does.
RUN_VAL_FLAGS["uvx"] = RUN_VAL_FLAGS["uv"] | {"--from"}
ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


class Collector(object):
    def __init__(self, cwd):
        self.cwd = cwd
        self.found = []

    def resolve(self, word, dyn, cwd):
        if dyn or not word or "\n" in word or "\x00" in word:
            return None
        if word.startswith("/dev/") or word == "-":
            return None
        if any(ch in word for ch in "*?["):
            return None
        word = os.path.expanduser(word)
        if not os.path.isabs(word):
            if not cwd:
                return None
            word = os.path.join(cwd, word)
        return os.path.normpath(word)

    def add(self, word, dyn, cwd):
        path = self.resolve(word, dyn, cwd)
        if path and path not in self.found:
            self.found.append(path)

    def add_into(self, dst, srcs, cwd, force_dir=False):
        """cp/mv: `dst` is a file, or a directory that receives each src."""
        path = self.resolve(dst[0], dst[1], cwd)
        if path is None:
            return
        if force_dir or dst[0].endswith("/") or os.path.isdir(path):
            for word, dyn in srcs:
                if not dyn and word:
                    self.add(os.path.join(path, os.path.basename(word.rstrip("/"))), False, cwd)
        else:
            self.add(path, False, cwd)


INTERPRETER_RE = re.compile(r"^(python[0-9.]*(@.*)?|perl)$")


def find_interpreter(words):
    """Return `words` from the first python/perl word on, or None.

    `uvx` and `uv tool run` take many options (`-w X`, `--index URL`,
    `--constraints F`, `--from pkg`), so listing the value-taking ones is a
    losing race. Looking for the interpreter by name needs no such table. A
    `python@3.12` version request is read as `python`.
    """
    for k, (word, dyn) in enumerate(words):
        if INTERPRETER_RE.match(os.path.basename(word)):
            return [(word.split("@", 1)[0], dyn)] + list(words[k + 1:])
    return None


def strip_run_wrapper(argv):
    """Return argv after `uv run [opts]` (also `uv tool run`, `uvx`, poetry and
    pipx), or None when it is not that form (`uv pip install ...`)."""
    runner = os.path.basename(argv[0][0])
    values = RUN_VAL_FLAGS[runner]
    rest = argv[1:]
    seen_run = runner == "uvx"
    if seen_run:
        found = find_interpreter(rest)
        if found is not None:
            return found
    k = 0
    while k < len(rest):
        word = rest[k][0]
        if word == "--":
            return rest[k + 1:] if seen_run else None
        if word.startswith("-") and len(word) > 1:
            k += 2 if word in values else 1
        elif seen_run:
            break
        elif word == "run":
            seen_run = True
            k += 1
        elif word == "tool" and runner == "uv" and k + 1 < len(rest) and rest[k + 1][0] == "run":
            k += 2
            seen_run = True
            found = find_interpreter(rest[k:])
            if found is not None:
                return found
        else:
            return None
    return rest[k:] if seen_run else None


def strip_wrappers(argv):
    argv = list(argv)
    while argv and ASSIGN_RE.match(argv[0][0]):
        argv.pop(0)
    while argv:
        name = os.path.basename(argv[0][0])
        if name in RUN_VAL_FLAGS:
            rest = strip_run_wrapper(argv)
            if rest is None:
                break
            argv = rest
        elif name in WRAPPERS:
            argv.pop(0)
            while argv and (argv[0][0].startswith("-") or ASSIGN_RE.match(argv[0][0])):
                flag = argv.pop(0)[0]
                if flag in WRAPPER_VAL_FLAGS.get(name, ()) and argv:
                    argv.pop(0)
        else:
            break
    return argv


def analyze_sed(col, args, cwd):
    inplace = False
    have_script_opt = False
    positionals = []
    k = 0
    while k < len(args):
        word, _ = args[k]
        k += 1
        if word == "--":
            positionals.extend(args[k:])
            break
        if word.startswith("--"):
            if word == "--in-place" or word.startswith("--in-place="):
                inplace = True
            elif word in ("--expression", "--file") or word.startswith(("--expression=", "--file=")):
                have_script_opt = True
                if "=" not in word:
                    k += 1
            continue
        if word.startswith("-") and len(word) > 1:
            body = word[1:]
            for idx, ch in enumerate(body):
                if ch == "i":
                    inplace = True
                    if idx == len(body) - 1 and k < len(args):
                        nxt = args[k][0]
                        later = len(args) - k - 1
                        if nxt == "" or (
                            not have_script_opt and later >= 2 and re.match(r"^\.[A-Za-z0-9_~]+$", nxt)
                        ):
                            k += 1  # BSD suffix operand: sed -i '' / sed -i .bak
                    break
                if ch in "ef":
                    have_script_opt = True
                    if idx == len(body) - 1:
                        k += 1
                    break
                if ch in "lsuz":
                    continue
            continue
        positionals.append(args[k - 1])
    if not inplace:
        return
    files = positionals if have_script_opt else positionals[1:]
    for word, dyn in files:
        col.add(word, dyn, cwd)


def analyze_perl(col, args, cwd):
    inplace = False
    positionals = []
    have_script = False
    k = 0
    while k < len(args):
        word, _ = args[k]
        k += 1
        if word == "--":
            positionals.extend(args[k:])
            break
        if word.startswith("-") and len(word) > 1 and not word.startswith("--"):
            body = word[1:]
            for idx, ch in enumerate(body):
                if ch == "i":
                    inplace = True
                    break
                if ch in "eE":
                    have_script = True
                    if idx == len(body) - 1:
                        k += 1
                    break
            continue
        positionals.append(args[k - 1])
    if inplace:
        for word, dyn in positionals if have_script else positionals[1:]:
            col.add(word, dyn, cwd)


def analyze_cp_mv(col, args, cwd):
    operands = []
    target_dir = None
    k = 0
    while k < len(args):
        word, dyn = args[k]
        k += 1
        if word == "--":
            operands.extend(args[k:])
            break
        if word in ("-t", "--target-directory") and k < len(args):
            target_dir = args[k]
            k += 1
        elif word.startswith("--target-directory="):
            target_dir = (word.split("=", 1)[1], dyn)
        elif word.startswith("-") and len(word) > 1:
            continue
        else:
            operands.append((word, dyn))
    if target_dir is not None:
        col.add_into(target_dir, operands, cwd, True)
    elif len(operands) >= 2:
        col.add_into(operands[-1], operands[:-1], cwd)


PYTHON_RE = re.compile(r"^python[0-9.]*$")


def script_arg(args, letters):
    """Return the inline-code argument of `python -c` / `perl -e`, or None."""
    for k, (word, _) in enumerate(args):
        if word.startswith("-") and not word.startswith("--") and len(word) > 1:
            if word[-1] in letters and k + 1 < len(args):
                return args[k + 1][0]
        if word == "--":
            break
    return None


STDIN_OPERANDS = frozenset(("-", "/dev/stdin", "/dev/fd/0", "/proc/self/fd/0"))
# Short switches that take no value, and that consume the rest of their cluster
# as a value, per interpreter. A letter in neither set is unknown: fail closed.
PY_PLAIN = frozenset("bBdEhiIOPqsSuvVxR")
PY_VALUE = frozenset("WX")  # rest of the cluster, or the next word when none
PERL_PLAIN = frozenset("acfnpsStTuUwWX")
PERL_REST = frozenset("mMxlC0dDFiV")  # the rest of the cluster is the value
PY_LONG_VALUE = frozenset(("--check-hash-based-pycs",))  # takes the next word


def stdin_is_code(name, args):
    """True unless a left-to-right parse proves stdin is only data.

    Fails closed: stdin is scanned unless the parse positively finds inline
    code (`-c`, `-e`/`-E`), a module (`-m`) or a script operand that does not
    name stdin. Each short-option cluster is read one letter at a time, so an
    option value such as `-MFile::Temp`, `-Wonce` or `-Ilib/Perl` is never read
    as another switch. An operand of `-`, `/dev/stdin`, `/dev/fd/0` or
    `/proc/self/fd/0` (also after `--`) is the program on stdin. An unknown
    short or long option is not understood well enough to rule stdin out.
    """
    perl = name == "perl"
    k = 0
    while k < len(args):
        word = args[k][0]
        k += 1
        if word == "--":
            return k >= len(args) or args[k][0] in STDIN_OPERANDS
        if word in STDIN_OPERANDS or not word.startswith("-"):
            return word in STDIN_OPERANDS
        if word.startswith("--"):
            if not perl and word in PY_LONG_VALUE:
                k += 1
                continue
            return True
        for idx, ch in enumerate(word[1:], 1):
            if perl:
                if ch in "eE":
                    return False
                if ch == "I":  # perl accepts `-Idir` and `-I dir`
                    k += 1 if idx == len(word) - 1 else 0
                    break
                if ch in PERL_REST:
                    break
                if ch not in PERL_PLAIN:
                    return True
            else:
                if ch in "cm":
                    return False
                if ch in PY_VALUE:
                    k += 1 if idx == len(word) - 1 else 0
                    break
                if ch not in PY_PLAIN:
                    return True
    return True


def analyze(col, text, cwd, depth):
    for argv, redirs, bodies, upstream in split_commands(tokenize(text)):
        for op, word, dyn in redirs:
            if op == ">&" and (word.isdigit() or word == "-"):
                continue
            col.add(word, dyn, cwd)
        argv = strip_wrappers(argv)
        if not argv:
            continue
        name = os.path.basename(argv[0][0])
        args = argv[1:]
        if name in ("cd", "pushd"):
            operand = [a for a in args if not a[0].startswith("-")]
            if not operand:
                cwd = os.path.expanduser("~")
            elif operand[0][1] or operand[0][0] == "-":
                cwd = None
            else:
                cwd = col.resolve(operand[0][0], False, cwd)
        elif name in SHELLS and depth < MAX_DEPTH:
            for k, (word, _) in enumerate(args):
                if re.match(r"^-[A-Za-z]*c[A-Za-z]*$", word) and k + 1 < len(args):
                    analyze(col, args[k + 1][0], cwd, depth + 1)
                    break
        elif name == "tee":
            for word, dyn in args:
                if not word.startswith("-") or word == "-":
                    col.add(word, dyn, cwd)
        elif name == "sed":
            analyze_sed(col, args, cwd)
        elif name == "perl":
            analyze_perl(col, args, cwd)
        elif name in ("cp", "mv"):
            analyze_cp_mv(col, args, cwd)
        if PYTHON_RE.match(name) or name == "perl":
            # Literal writes count only where code actually runs: the -c/-e
            # argument and heredoc bodies, never an rg pattern or a gh comment
            # that merely quotes `open('x.go', 'w')`.
            code = [script_arg(args, "c" if name != "perl" else "eE")]
            if stdin_is_code(name, args):
                # `echo '<code>' | python3` runs the echoed text; only a literal
                # echo/printf upstream is read, never an arbitrary producer.
                code += bodies
                up = strip_wrappers(upstream) if upstream else []
                if up and os.path.basename(up[0][0]) in ("echo", "printf"):
                    code += [w for w, _ in up[1:]]
            for snippet in code:
                for lit in literal_writes(snippet or ""):
                    col.add(lit, False, cwd)
    return cwd


STR_BIND_RE = re.compile(r"""\b(\w+)\s*=\s*(?:(?:pathlib\.)?Path\(\s*)?(['"])([^'"\n]+)\2""")
PY_OPEN_RE = re.compile(r"""\bopen\s*\(\s*(?:(['"])([^'"\n]+)\1|(\w+))\s*,\s*(?:mode\s*=\s*)?(['"])([^'"\n]*)\4""")
PY_PATH_WRITE_RE = re.compile(
    r"""(?:(?:pathlib\.)?Path\(\s*(['"])([^'"\n]+)\1\s*\)|\b(\w+))\s*\.\s*write_(?:text|bytes)\s*\("""
)
PY_PATH_OPEN_RE = re.compile(
    r"""(?:(?:pathlib\.)?Path\(\s*(['"])([^'"\n]+)\1\s*\)|\b(\w+))\s*\.\s*open\s*\(\s*(?:mode\s*=\s*)?(['"])([^'"\n]*)\4"""
)
PERL3_RE = re.compile(
    r"""\bopen\s*\(?\s*(?:my\s+)?[$\w]+\s*,\s*(['"])\s*(\+?>>?|\+<)[^'"\n]*\1\s*,\s*(['"])([^'"\n]+)\3"""
)
# Linear on purpose: the old lazy `\s*(...+?)\s*\1` form backtracked cubically on
# `open(f, '>` followed by a long run of spaces. The caller strips the path.
PERL2_RE = re.compile(r"""\bopen\s*\(?\s*(?:my\s+)?[$\w]+\s*,\s*(['"])[ \t]*\+?>>?([^'"\n]+)\1""")


def literal_writes(text):
    """Return literal paths written by Python/Perl snippets inside `text`."""
    text = text.replace('\\"', '"').replace("\\'", "'")
    binds = {}
    for m in STR_BIND_RE.finditer(text):
        binds[m.group(1)] = m.group(3)
    out = []

    def writes(mode):
        return any(ch in mode for ch in "wax+")

    for m in PY_OPEN_RE.finditer(text):
        path = m.group(2) or binds.get(m.group(3) or "")
        if path and writes(m.group(5)):
            out.append(path)
    for m in PY_PATH_WRITE_RE.finditer(text):
        path = m.group(2) or binds.get(m.group(3) or "")
        if path:
            out.append(path)
    for m in PY_PATH_OPEN_RE.finditer(text):
        path = m.group(2) or binds.get(m.group(3) or "")
        if path and writes(m.group(5)):
            out.append(path)
    for m in PERL3_RE.finditer(text):
        out.append(m.group(4))
    for m in PERL2_RE.finditer(text):
        out.append(m.group(2).strip())
    return out


def targets(payload):
    """Return (session_id12, cwd, paths) for a Bash payload, else None."""
    if not isinstance(payload, dict) or payload.get("tool_name") != "Bash":
        return None
    tool_input = payload.get("tool_input")
    command = tool_input.get("command") if isinstance(tool_input, dict) else None
    if not isinstance(command, str) or not command.strip():
        return None
    cwd = payload.get("cwd")
    if not isinstance(cwd, str) or not os.path.isabs(cwd):
        cwd = os.getcwd()
    col = Collector(cwd)
    analyze(col, command, cwd, 0)
    sid = str(payload.get("session_id", "na"))[:12]
    return sid, cwd, col.found


def main():
    """Print the session id, the cwd, then one written path per line.

    Exit 0 with no output when the payload is not a Bash command. Exit 3 with a
    one-line stderr reason on an internal error, so skill-nudge.sh can fail open
    and still leave a telemetry event instead of silently disabling the gate.
    """
    try:
        found = targets(json.load(sys.stdin))
        if found is not None:
            sys.stdout.write(found[0] + "\n" + found[1] + "\n")
            for path in found[2]:
                sys.stdout.write(path + "\n")
    except Exception as exc:
        sys.stderr.write("bash-write-targets: %s\n" % type(exc).__name__)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
