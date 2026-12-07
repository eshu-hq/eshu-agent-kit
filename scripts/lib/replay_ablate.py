#!/usr/bin/env python3
"""N-condition orphan-commit ablation with cross-family blinded judging (#186).

Executor runs a prune/task prompt under each doc condition (A full / B
domain-only / C minimal root over AGENTS.md, docs/, rules/, skills/) in an
isolated worktree plus fresh harness homes, then shuffled blinded diffs go to
a separate model family for scoring and a median-delta threshold decides the
prune verdict.

Subcommands (routed by scripts/replay-eval.sh ablate ...):
  materialize  Overlay each condition spec onto HEAD as an orphan commit and
               assert only .md files differ across conditions.
  run          Run an executor per condition per replicate in a ref-scrubbed
               clone with fresh homes, real harness config files (Claude
               settings.json with empty hooks, Codex config.toml with
               approval_policy=on-request), an allowlisted env, and an audit
               of files read vs written for leaks outside the clone and
               replicate homes.
  strip        Emit SHA-stripped -U0 diffs with registry/index redaction as a
               shuffled blinded package plus a seal mapping blind ids back.
  decide       Refuse same-family judging, score blinded diffs via --judge-cmd
               over --judge-repeats, and report median deltas against the
               pre-registered --threshold with a prune-safe recommendation.

Refresh path: re-run materialize after doc edits; specs stay in evals/.
Nothing in this harness runs in CI by design.
"""
import json
import os
import re
import shutil
import subprocess
import sys

FAMILIES = ("muse", "claude", "agy", "codex", "opencode")
# Full-length SHAs are identifying anywhere; abbreviated SHAs only where git
# prints them as identifiers (index/commit lines) so hex-looking prose
# ("defaced") is never touched.
FULL_SHA_RE = re.compile(r"\b[0-9a-f]{40,64}\b")
SHA_RE = FULL_SHA_RE
INDEX_SHA_RE = re.compile(r"(?m)^index [0-9a-f]{7,64}\.\.[0-9a-f]{7,64}( \d+)?$")
COMMIT_SHA_RE = re.compile(r"(?m)^commit [0-9a-f]{7,64}$")
# Env vars the executor inherits; everything else (tokens, GIT_*, parent
# TMPDIR/HOME) stays outside the replicate. Per-replicate HOME/CODEX_HOME/
# CLAUDE_CONFIG_DIR/TMPDIR are set explicitly per run.
PASSTHROUGH_ENV = ("PATH", "LANG", "LC_ALL", "LC_CTYPE", "LANGUAGE", "TZ",
                   "TERM")
NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")
DEFAULT_REDACT = ("skills/registry.md",)


def fail(msg, code=1):
    print("replay-ablate: %s" % msg, file=sys.stderr)
    sys.exit(code)


def _git(repo, *args):
    proc = subprocess.run(
        ["git", "-C", repo] + list(args), capture_output=True, text=True)
    if proc.returncode != 0:
        fail("git %s failed: %s" % (
            " ".join(args), (proc.stderr or proc.stdout).strip()[-300:]))
    return proc.stdout


def _load_json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError) as exc:
        fail("cannot load JSON %s: %s" % (path, exc))


def _write_json(path, obj):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(obj, fh, indent=1)
        fh.write("\n")


def _resolve_cmd(label, cmd):
    if "/" in cmd:
        if os.path.isfile(cmd) and os.access(cmd, os.X_OK):
            return cmd
    elif shutil.which(cmd):
        return cmd
    fail("%s not found or not executable: %s" % (label, cmd), 2)


def _inside(root, path):
    try:
        return os.path.commonpath([root, path]) == root
    except ValueError:
        return False


def _valid_spec(spec):
    if not isinstance(spec, dict) or not isinstance(spec.get("conditions"), list):
        fail("spec needs a top-level conditions list", 2)
    conds = spec["conditions"]
    if len(conds) < 2:
        fail("spec needs at least 2 conditions (got %d)" % len(conds), 2)
    seen = set()
    for idx, cond in enumerate(conds):
        if not isinstance(cond, dict):
            fail("condition %d is not an object" % idx, 2)
        name = cond.get("name")
        if not isinstance(name, str) or not NAME_RE.match(name):
            fail("condition %d needs a name matching [A-Za-z0-9._-]+" % idx, 2)
        if name in seen:
            fail("duplicate condition name %r" % name, 2)
        seen.add(name)
        files = cond.get("files")
        if not isinstance(files, dict) or not files:
            fail("condition %r needs a non-empty files map" % name, 2)
        for rel, content in files.items():
            parts = rel.split("/") if isinstance(rel, str) else []
            if not isinstance(content, str) or not parts or os.path.isabs(rel) \
                    or any(p in ("", ".", "..") for p in parts):
                fail("condition %r has bad file entry %r" % (name, rel), 2)
    return conds


def main(argv):
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    if len(argv) < 2:
        print("Usage: replay_ablate.py <materialize|run|strip|decide> [options]",
              file=sys.stderr)
        sys.exit(2)
    cmd, rest = argv[1], argv[2:]
    if cmd == "materialize":
        from replay_ablate_conditions import cmd_materialize  # noqa: E402
        cmd_materialize(rest)
    elif cmd == "run":
        from replay_ablate_conditions import cmd_run  # noqa: E402
        cmd_run(rest)
    elif cmd == "strip":
        from replay_ablate_verdict import cmd_strip  # noqa: E402
        cmd_strip(rest)
    elif cmd == "decide":
        from replay_ablate_verdict import cmd_decide  # noqa: E402
        cmd_decide(rest)
    elif cmd in ("-h", "--help", "help"):
        print("Usage: replay_ablate.py <materialize|run|strip|decide> [options]",
              file=sys.stderr)
    else:
        fail("unknown subcommand %r" % cmd, 2)


if __name__ == "__main__":
    main(sys.argv)
