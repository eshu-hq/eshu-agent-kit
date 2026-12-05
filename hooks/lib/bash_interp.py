#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Interpreter, wrapper and stdin-as-code parsing for bash-write-targets.py.

Decides two things about one simple command:
  * which program it really runs once `sudo`, `env`, `time`, `uv run`, `uvx`,
    `poetry run`, `pipx run` and the like are stripped (`strip_wrappers`);
  * whether piped or heredoc text on stdin is the program a python/perl runs
    (`stdin_is_code`), so a literal write inside it is read as a write.

Imported by bash-write-targets.py; not run on its own.
"""
import os
import re

WRAPPERS = {"sudo", "env", "time", "nohup", "command", "exec", "builtin", "nice", "timeout", "gtimeout"}
WRAPPER_VAL_FLAGS = {
    "sudo": {"-u", "-g", "-C", "-h", "-p", "-r", "-t"},
    "env": {"-u", "-C"},
    "nice": {"-n"},
    "timeout": {"-s", "-k", "--signal", "--kill-after"},
    "gtimeout": {"-s", "-k", "--signal", "--kill-after"},
}
# Wrappers whose first operand after the options is not the program: `timeout
# 5 python3` runs python3 after the duration.
WRAPPER_OPERANDS = {"timeout": 1, "gtimeout": 1}
# Runners whose `run` subcommand launches the program that follows it, and the
# options of each that take a separate value operand.
RUN_VAL_FLAGS = {
    "uv": {"--with", "-w", "--with-editable", "--with-requirements", "--python", "-p", "--project",
           "--directory", "--extra", "--group", "--env-file", "--package"},
    "poetry": {"-C", "--directory", "--project"},
    "pipx": {"--spec", "--python", "--pip-args", "--index-url"},
}
# `uvx PROG` is `uv tool run PROG`: no `run` word follows, the program does.
RUN_VAL_FLAGS["uvx"] = RUN_VAL_FLAGS["uv"] | {"--from"}
ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


# `python3.13t` is the free-threaded build, hence the optional trailing `t`.
PYTHON_RE = re.compile(r"^(python|pypy)[0-9.]*t?$")
PERL_RE = re.compile(r"^perl[0-9.]*$")
INTERPRETER_RE = re.compile(r"^((python|pypy)[0-9.]*t?(@.*)?|perl[0-9.]*)$")


def is_perl(name):
    """True for `perl` and a versioned `perl5.34`."""
    return PERL_RE.match(name) is not None


def find_interpreter(words, values):
    """Return `words` from the first python/perl word on, or None.

    `uvx` and `uv tool run` take many options (`-w X`, `--index URL`,
    `--constraints F`, `--from pkg`), so listing every value-taking one is a
    losing race. The interpreter is found by name instead, with two guards: a
    word starting with `-` is an option (so `--python=/usr/bin/python3` is never
    the program), and the value of a known value flag (`--python python3.12`,
    `-p python3.12`) is skipped, because it names the interpreter to install,
    not the program to run. A word with a `/` counts only when it is an absolute
    path (`/usr/bin/python3`), so a tool argument such as `src/python` is not an
    interpreter. A `python@3.12` version request is read as `python`.
    """
    skip = False
    for k, (word, dyn) in enumerate(words):
        if skip:
            skip = False
        elif word.startswith("-"):
            skip = word in values
        elif ("/" not in word or word.startswith("/")) and INTERPRETER_RE.match(os.path.basename(word)):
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
        found = find_interpreter(rest, values)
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
            values = RUN_VAL_FLAGS["uvx"]  # `uv tool run` is uvx: --from takes a value
            found = find_interpreter(rest[k:], values)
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
            del argv[:WRAPPER_OPERANDS.get(name, 0)]
        else:
            break
    return argv


STDIN_OPERANDS = frozenset(("-", "/dev/stdin", "/dev/fd/0", "/proc/self/fd/0"))
# Short switches that take no value, and that consume the rest of their cluster
# as a value, per interpreter. A letter in neither set is unknown: fail closed.
PY_PLAIN = frozenset("bBdEhIOPqsSuvVxR")  # not `i`: it reads stdin after -c/-m/a script
PY_VALUE = frozenset("WX")  # rest of the cluster, or the next word when none
PERL_PLAIN = frozenset("acfnpsStTuUwWX")
PERL_REST = frozenset("mMxlC0dDFiV")  # the rest of the cluster is the value
PY_LONG_VALUE = frozenset(("--check-hash-based-pycs",))  # takes the next word


def canonical_operand(word):
    """Collapse repeated slashes and `.`/`..` in an absolute path operand, so
    `//dev/stdin` and `/dev/./stdin` compare equal to `/dev/stdin`. A relative
    word (`./-` is a file named `-`, not stdin) is returned unchanged."""
    if word.startswith("/"):
        return os.path.normpath(re.sub(r"/{2,}", "/", word))
    return word


def stdin_is_code(name, args):
    """True unless a left-to-right parse proves stdin is only data.

    Fails closed: stdin is scanned unless the parse positively finds inline
    code (`-c`, `-e`/`-E`), a module (`-m`) or a script operand that does not
    name stdin. Each short-option cluster is read one letter at a time, so an
    option value such as `-MFile::Temp`, `-Wonce` or `-Ilib/Perl` is never read
    as another switch. An operand of `-`, `/dev/stdin`, `/dev/fd/0` or
    `/proc/self/fd/0` (also after `--`, and under any slash or dot spelling) is
    the program on stdin. `python -i` keeps reading stdin after its own program,
    so it is always scanned. An unknown short or long option is not understood
    well enough to rule stdin out.
    """
    perl = is_perl(name)
    k = 0
    while k < len(args):
        word = args[k][0]
        k += 1
        if word == "--":
            return k >= len(args) or canonical_operand(args[k][0]) in STDIN_OPERANDS
        if not word.startswith("-") or word == "-":
            return canonical_operand(word) in STDIN_OPERANDS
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
                if ch == "i":
                    return True
                if ch in "cm":
                    return False
                if ch in PY_VALUE:
                    k += 1 if idx == len(word) - 1 else 0
                    break
                if ch not in PY_PLAIN:
                    return True
    return True
