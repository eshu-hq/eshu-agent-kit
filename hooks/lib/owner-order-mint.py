#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Mint an owner push-order token from a UserPromptSubmit payload.

Called by hooks/owner-order-mint.sh as `python3 -I`. Reads one payload
({session_id, cwd, prompt, ...}) on stdin. When a line of the OWNER's typed
prompt begins with `push it` (see the grammar below), writes one token file
under `<git-common-dir>/eshu-review/owner-orders/` and prints the
UserPromptSubmit `additionalContext` JSON that tells the agent a one-push order
exists. eshu's `ci-gates review-attest pre-push` consumes the token; the format
is contract v1 in docs/eshu/owner-order-tokens.md.

Why a hook mints it: the hook runs outside the agent's tool calls, on a prompt
only the owner types. An agent cannot assert an order, it can only be handed one.

Grammar (contract v1). The whole prompt is rejected when it holds a harness
wrapper (`<teammate-message`, `<cross-session-message`, `<task-notification`,
`<system-reminder`, any case). Otherwise a line matches when, after leading
blanks (exactly space, tab, VT, FF), it begins with `push it` (ASCII case folding,
then a character outside A-Za-z0-9_ or the end of the line) and holds none of:
don't, dont, do not, not yet, wait, `?`. Everything else is ASCII-only, so NBSP,
U+3000 and the like are not blanks and U+017F is not `s`; the veto scans fold ASCII
letters plus U+0130, U+017F and U+212A, so `WAİT` still vetoes. The table in
hooks/tests/testdata/owner-order-grammar.tsv pins every case, and Eshu's Go parser
runs the same rows. The first matching line is the order; one token per prompt.

Binding: the token records the pid and normalized start time of the nearest
harness ancestor of this process (claude, codex, muse, opencode, gemini, agy,
cursor-agent). The consumer accepts it only from a push whose own ancestry holds
that same process, so one session's order cannot be spent by another. When a
second harness sits higher in the chain, an agent launched this one (`claude -p`,
`codex exec`): nothing is minted.

`python3 -I owner-order-mint.py --scheduled-guard` is the PreToolUse side
(hooks/scheduled-prompt-guard.sh): it reads a tool call, exits 2 when any string
in tool_input holds a line this grammar would accept, because a scheduled or
started-session prompt is text the agent wrote itself, not the owner's.

Always exits 0 and never blocks a prompt. Any failure (no git repo, not an Eshu
family repo, no harness ancestor, `ps` failing) mints nothing.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import time

sys.dont_write_bytecode = True

SCHEMA = "eshu.owner-order.v1"
TTL_SECONDS = 3600
HARNESS = ("claude", "codex", "muse", "opencode", "gemini", "agy", "cursor-agent")
WRAPPERS = ("<teammate-message", "<cross-session-message", "<task-notification", "<system-reminder")
NEGATIONS = ("don't", "don’t", "dont", "do not", "not yet", "?")
WAIT_RE = re.compile(r"(?<![A-Za-z0-9_])wait(?![A-Za-z0-9_])", re.ASCII)
MAX_DEPTH = 64
PS_TIMEOUT = 5
# ASCII only, on purpose: the Go parser on the Eshu side must agree line for line.
# re.ASCII keeps IGNORECASE from folding U+017F or U+0131 into `s` and `i`; str.lstrip()
# with no argument would also strip NBSP, U+3000, U+2003, U+001C and U+0085.
LINE_RE = re.compile(r"^push it(?![A-Za-z0-9_])", re.IGNORECASE | re.ASCII)
BLANKS = " \t\v\f"
# Case folding for the vetoes (negations, wrapper tags). ASCII letters fold; so do the
# three characters whose Unicode lower case is an ASCII letter (U+0130, U+017F, U+212A),
# because a veto that folds too much only refuses more. The line start never folds them.
_FOLD = {i: i + 32 for i in range(ord("A"), ord("Z") + 1)}
_FOLD.update({0x130: "i", 0x17F: "s", 0x212A: "k"})

CONTEXT = (
    "An owner push order token was minted from the owner's `push it` line. It covers "
    "exactly one git push from this session, for 60 minutes, and the pre-push hook "
    "spends it. Push once with the hook enabled and never with --no-verify. Do not "
    "create, copy, edit, or mint tokens yourself; that is forgery and the guards refuse "
    "it. Post the PR comment the code-review skill requires for an owner push order."
)


class PsError(Exception):
    """`ps` failed or printed something unreadable."""


def veto_lower(text):
    """Lower-case for the veto scans: ASCII letters, plus U+0130, U+017F and U+212A."""
    return text.translate(_FOLD)


def find_order_line(prompt, check_wrappers=True):
    """Return the first order line of an owner prompt, or None."""
    low = veto_lower(prompt)
    if check_wrappers and any(w in low for w in WRAPPERS):
        return None
    for line in prompt.split("\n"):
        line = line.rstrip("\r")
        if not LINE_RE.match(line.lstrip(BLANKS)):
            continue
        ll = veto_lower(line)
        if any(n in ll for n in NEGATIONS) or WAIT_RE.search(ll):
            continue
        return line
    return None


def run_ps(args):
    env = dict(os.environ)
    env["LC_ALL"] = "C"
    env["TZ"] = "UTC"  # lstart is local time; pin it so a token binds to one reading
    try:
        r = subprocess.run(["ps"] + args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           env=env, timeout=PS_TIMEOUT)
    except (OSError, subprocess.SubprocessError) as exc:
        raise PsError(type(exc).__name__)
    if r.returncode != 0:
        raise PsError("ps exited %d" % r.returncode)
    return r.stdout.decode("utf-8", "replace")


def proc_info(pid):
    """Return (ppid, comm) for pid. comm may hold spaces (macOS prints the full path)."""
    m = re.match(r"\s*(\d+)\s+(.*\S)\s*$", run_ps(["-o", "ppid=,comm=", "-p", str(pid)]), re.S)
    if not m:
        raise PsError("unreadable ps line for pid %d" % pid)
    return int(m.group(1)), m.group(2)


def proc_start(pid):
    start = " ".join(run_ps(["-o", "lstart=", "-p", str(pid)]).split())
    if not start:
        raise PsError("empty start time for pid %d" % pid)
    return start


class NestedHarness(Exception):
    """A harness sits above the nearest harness: the agent launched this one itself."""


def is_harness(comm, parent_comm=""):
    """True when comm (with optional parent comm) is a supported agent harness.

    Matches exact harness basenames, Muse's versioned launcher binary
    (`muse-bin-<version>`, truncated to `muse-bin-...` on Linux), and
    Antigravity Desktop's `language_server` under Antigravity.app (or with an
    `Antigravity` parent process). Desktop shell wrappers like `Claude` or
    `Antigravity` themselves do not match so they never trigger NestedHarness.
    """
    base = comm.rsplit("/", 1)[-1]
    if base in HARNESS or base.startswith("muse-bin"):
        return True
    if base == "language_server":
        if "antigravity" in comm.lower():
            return True
        if parent_comm.rsplit("/", 1)[-1].lower() == "antigravity":
            return True
    return False


def nearest_harness():
    """Walk from this process's parent to pid 1; return (pid, start, basename) or None.

    The nearest harness ancestor is the session the owner typed into. A second harness
    higher in the chain means an agent started this one (`claude -p`, `codex exec`), so
    its prompts are not the owner's: raise NestedHarness instead of binding to it.
    """
    pid = os.getppid()
    seen = set()
    chain = []
    for _ in range(MAX_DEPTH):
        if pid <= 1 or pid in seen:
            break
        seen.add(pid)
        ppid, comm = proc_info(pid)
        chain.append((pid, comm))
        pid = ppid
    found = None
    for idx, (cpid, comm) in enumerate(chain):
        parent_comm = chain[idx + 1][1] if idx + 1 < len(chain) else ""
        if is_harness(comm, parent_comm):
            base = comm.rsplit("/", 1)[-1]
            if found is not None:
                raise NestedHarness(base)
            found = (cpid, proc_start(cpid), base)
    return found


def git(cwd, *args):
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")}
    r = subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", cwd] + list(args),
                       stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, timeout=PS_TIMEOUT)
    return r.stdout.decode("utf-8", "replace").rstrip("\n") if r.returncode == 0 else None


def in_eshu_family(cwd):
    """Same scope rule as command-deny: a kit pin, the kit checkout, or an eshu-hq origin."""
    walk = os.path.realpath(cwd)
    while walk and walk != "/":
        if os.path.isfile(os.path.join(walk, ".agent-kit-version")):
            return True
        if os.path.isfile(os.path.join(walk, "VERSION")) and os.path.isdir(os.path.join(walk, "skills", "eshu")):
            return True
        walk = os.path.dirname(walk)
    remote = (git(cwd, "config", "--get", "remote.origin.url") or "").lower()
    return "/eshu-hq/" in remote or ":eshu-hq/" in remote


def common_dir(cwd):
    out = git(cwd, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if out is None:
        return None
    return out if os.path.isabs(out) else os.path.join(cwd, out)


def ts(epoch):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(epoch))


def write_token(common, token):
    """Write <id>.json atomically (tmp + link, never overwriting); return the id or None."""
    base = os.path.join(common, "eshu-review")
    orders = os.path.join(base, "owner-orders")
    os.makedirs(base, mode=0o700, exist_ok=True)
    os.makedirs(orders, mode=0o700, exist_ok=True)
    os.chmod(orders, 0o700)
    for _ in range(8):
        tid = os.urandom(16).hex()
        token["id"] = tid
        data = (json.dumps(token, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
        tmp = os.path.join(orders, ".%s.json.tmp" % tid)
        final = os.path.join(orders, "%s.json" % tid)
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            os.fchmod(fd, 0o600)
            view = memoryview(data)
            while view:
                view = view[os.write(fd, view):]
            os.fsync(fd)
        finally:
            os.close(fd)
        try:
            os.link(tmp, final)
            return tid
        except FileExistsError:
            continue
        finally:
            os.unlink(tmp)
    return None


def mint(payload):
    prompt = payload.get("prompt")
    cwd = payload.get("cwd")
    if not isinstance(prompt, str) or not isinstance(cwd, str) or not os.path.isdir(cwd):
        return None
    line = find_order_line(prompt)
    if line is None:
        return None
    common = common_dir(cwd)
    if common is None or not in_eshu_family(cwd):
        return None
    try:
        found = nearest_harness()
    except PsError as exc:
        sys.stderr.write("owner-order-mint: no token minted, %s\n" % exc)
        return None
    except NestedHarness as exc:
        sys.stderr.write("owner-order-mint: no token minted, nested harness (another harness, %s, sits above the session harness)\n" % exc)
        return None
    if found is None:
        sys.stderr.write("owner-order-mint: no token minted, no harness process in the ancestry\n")
        return None
    pid, start, comm = found
    now = int(time.time())
    sid = payload.get("session_id")
    token = {
        "schema": SCHEMA,
        "id": "",
        "kind": "prompt",
        "order_line": line,
        "minted_at": ts(now),
        "expires_at": ts(now + TTL_SECONDS),
        "session_id": sid if isinstance(sid, str) else "",
        "prompt_sha256": hashlib.sha256(prompt.encode("utf-8", "surrogatepass")).hexdigest(),
        "harness_pid": pid,
        "harness_start": start,
        "harness_comm": comm,
        "branch": "",
        "worktree_sha256": "",
        "note": "",
    }
    return token if write_token(common, token) else None


SCHEDULED_REFUSAL = (
    "scheduled-prompt-guard: this prompt holds a `push it` line. An agent may not write its own "
    "push order: the owner types it in the session, or pushes from their own terminal."
)


def strings(node, depth=0):
    """Yield every string value inside a decoded JSON value."""
    if depth > 32:
        return
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for v in node.values():
            yield from strings(v, depth + 1)
    elif isinstance(node, list):
        for v in node:
            yield from strings(v, depth + 1)


def scheduled_guard():
    """PreToolUse: exit 2 when a scheduled or started-session prompt holds an order line."""
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if not isinstance(payload, dict) or not isinstance(payload.get("tool_input"), (dict, list)):
        return 0
    cwd = payload.get("cwd")
    if not isinstance(cwd, str) or not os.path.isdir(cwd) or not in_eshu_family(cwd):
        return 0
    for text in strings(payload["tool_input"]):
        # A wrapper tag does not excuse the line: the agent chose the whole string.
        if find_order_line(text, check_wrappers=False) is not None:
            sys.stderr.write(SCHEDULED_REFUSAL + "\n")
            return 2
    return 0


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--scheduled-guard":
        try:
            return scheduled_guard()
        except Exception as exc:  # fail open
            sys.stderr.write("scheduled-prompt-guard: %s\n" % type(exc).__name__)
            return 0
    try:
        try:
            payload = json.load(sys.stdin)
        except ValueError:
            return 0  # unparseable input is not ours to judge
        if isinstance(payload, dict) and mint(payload) is not None:
            sys.stdout.write(json.dumps({"hookSpecificOutput": {
                "hookEventName": "UserPromptSubmit", "additionalContext": CONTEXT}}) + "\n")
    except Exception as exc:  # never block a prompt
        sys.stderr.write("owner-order-mint: %s\n" % type(exc).__name__)
    return 0


if __name__ == "__main__":
    sys.exit(main())
