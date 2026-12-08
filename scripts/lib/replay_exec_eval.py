#!/usr/bin/env python3
"""Hermetic execution-graded eval runner for evals/exec/ fixture cases (#196).

Dispatched by scripts/replay-eval.sh exec. Each case copies its minimal Go
fixture package into an isolated temporary directory, applies one seeded
patch (base = bug present, compliant = fixed, violating = still broken), and
runs the declared deterministic verifier commands (go test, go vet) with a
hermetic Go environment (GOPROXY=off, stdlib-only fixtures, no network).

Usage:
  replay_exec_eval.py exec --case evals/exec/<id> --patch base|compliant|violating [--json-out F]
  replay_exec_eval.py exec --all [--exec-root evals/exec] [--json-out F]
"""
import getopt
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

CASE_SCHEMA_KEYS = ("id", "base", "patches", "verifiers")
PATCH_CHOICES = ("base", "compliant", "violating")
OUTPUT_CAP = 8000


def _fail(msg, hint=None, code=1):
    print("replay-exec-eval: %s" % msg, file=sys.stderr)
    if hint:
        print("FIX: %s" % hint, file=sys.stderr)
    sys.exit(code)


def _load_case(case_dir):
    path = os.path.join(case_dir, "case.json")
    if not os.path.isfile(path):
        _fail("no case.json in %s" % case_dir,
              "pass --case pointing at an evals/exec/<id> directory holding case.json")
    try:
        with open(path, encoding="utf-8") as fh:
            case = json.load(fh)
    except (OSError, ValueError) as exc:
        _fail("cannot parse %s: %s" % (path, exc),
              "validate case.json with python3 -m json.tool")
    for key in CASE_SCHEMA_KEYS:
        if key not in case:
            _fail("case.json in %s misses required key %r" % (case_dir, key),
                  "add the %r key to %s" % (key, path))
    if not isinstance(case["verifiers"], list) or not case["verifiers"]:
        _fail("case %s declares no verifiers" % case.get("id", case_dir),
              "declare at least one verifier {name, run} in case.json")
    if not isinstance(case["patches"], dict):
        _fail("case %s has a non-object patches map" % case.get("id", case_dir),
              "declare patches as {compliant: <file>, violating: <file>} in %s"
              % os.path.join(case_dir, "case.json"))
    for choice in ("compliant", "violating"):
        rel = case["patches"].get(choice)
        if not isinstance(rel, str) or not rel:
            _fail("case %s patches misses %r" % (case.get("id", case_dir), choice),
                  "add a %r patch file path to patches in %s"
                  % (choice, os.path.join(case_dir, "case.json")))
        full = os.path.join(case_dir, rel)
        if not os.path.isfile(full):
            _fail("case %s patches[%r] file missing: %s"
                  % (case.get("id", case_dir), choice, full),
                  "add the %s patch file under %s" % (rel, case_dir))
    for i, verifier in enumerate(case["verifiers"]):
        run = verifier.get("run") if isinstance(verifier, dict) else None
        if (not isinstance(run, list) or not run
                or any(not isinstance(a, str) or not a for a in run)):
            _fail("case %s verifier #%d (%s) misses a non-empty run argv"
                  % (case.get("id", case_dir), i,
                     verifier.get("name", "unnamed")
                     if isinstance(verifier, dict) else "unnamed"),
                  "give verifier #%d a run list like [\"go\", \"test\", \"./...\"] "
                  "in %s" % (i, os.path.join(case_dir, "case.json")))
    if "timeout_s" in case:
        timeout_s = case["timeout_s"]
        if (isinstance(timeout_s, bool) or not isinstance(timeout_s, int)
                or timeout_s <= 0):
            _fail("case %s has invalid timeout_s %r"
                  % (case.get("id", case_dir), timeout_s),
                  "set timeout_s to a positive integer number of seconds in %s"
                  % os.path.join(case_dir, "case.json"))
    return case


def _hermetic_env():
    env = dict(os.environ)
    env["GOPROXY"] = "off"
    env["GOSUMDB"] = "off"
    env["GOTOOLCHAIN"] = "local"
    env["GOFLAGS"] = "-mod=mod"
    # CGO stays at the local default: -race verifiers need the system gcc,
    # which is still hermetic (no network; GOPROXY=off blocks downloads).
    return env


def _run_verifier(name, argv, cwd, timeout_s):
    start = time.time()
    try:
        proc = subprocess.run(
            argv, cwd=cwd, env=_hermetic_env(),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            timeout=timeout_s, text=True)
        out, err, code = proc.stdout, proc.stderr, proc.returncode
    except FileNotFoundError:
        out, err, code = "", "command not found: %s" % argv[0], 127
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err = exc.stderr.decode() if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        err += "\nverifier timed out after %ds" % timeout_s
        code = 124
    return {
        "name": name,
        "ok": code == 0,
        "exit": code,
        "stdout": out[-OUTPUT_CAP:],
        "stdout_truncated": len(out) > OUTPUT_CAP,
        "stderr": err[-OUTPUT_CAP:],
        "stderr_truncated": len(err) > OUTPUT_CAP,
        "duration_s": round(time.time() - start, 3),
    }


def run_case(case_dir, patch_choice):
    case_dir = os.path.abspath(case_dir)
    case = _load_case(case_dir)
    case_id = case["id"]
    work = tempfile.mkdtemp(prefix="exec-eval-%s-" % case_id.replace("/", "-"))
    try:
        base = os.path.join(case_dir, case["base"])
        if not os.path.isdir(base):
            return {"id": case_id, "patch": patch_choice, "pass": False,
                    "error": "base fixture dir missing: %s" % base, "verifiers": []}
        for entry in os.listdir(base):
            src = os.path.join(base, entry)
            dst = os.path.join(work, entry)
            if os.path.isdir(src):
                shutil.copytree(src, dst)
            else:
                shutil.copy2(src, dst)
        if patch_choice != "base":
            if shutil.which("patch") is None:
                _fail("patch binary not found on PATH",
                      "install the patch utility (e.g. sudo apt-get install patch "
                      "or brew install patch) and retry")
            patch_file = os.path.join(case_dir, case["patches"][patch_choice])
            if not os.path.isfile(patch_file):
                return {"id": case_id, "patch": patch_choice, "pass": False,
                        "error": "patch file missing: %s" % patch_file, "verifiers": []}
            proc = subprocess.run(
                ["patch", "-p1", "--forward", "-i", patch_file],
                cwd=work, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if proc.returncode != 0:
                return {"id": case_id, "patch": patch_choice, "pass": False,
                        "error": "patch failed to apply: %s" % proc.stderr.strip(),
                        "verifiers": []}
        timeout_s = case.get("timeout_s", 180)
        runs = []
        for verifier in case["verifiers"]:
            runs.append(_run_verifier(
                verifier.get("name", "unnamed"),
                verifier["run"], work, timeout_s))
        return {"id": case_id, "skill": case.get("skill", ""),
                "patch": patch_choice, "work_isolated": True,
                "pass": all(r["ok"] for r in runs), "verifiers": runs}
    finally:
        shutil.rmtree(work, ignore_errors=True)


def cmd_exec(args):
    try:
        opts, _ = getopt.getopt(args, "", [
            "case=", "patch=", "all", "exec-root=", "json-out=",
        ])
    except getopt.GetoptError as exc:
        _fail(str(exc), "see evals/README.md execution-graded schema for exec flags")
    opt = dict(opts)
    json_out = opt.get("--json-out")

    def emit(doc):
        text = json.dumps(doc, indent=2)
        if json_out:
            with open(json_out, "w", encoding="utf-8") as fh:
                fh.write(text + "\n")
        print(text)
        return 0 if doc.get("pass") else 1

    if "--all" in opt:
        root = opt.get("--exec-root", "evals/exec")
        if not os.path.isdir(root):
            _fail("exec root not found: %s" % root,
                  "pass --exec-root pointing at the evals/exec directory")
        names = sorted(d for d in os.listdir(root)
                       if os.path.isfile(os.path.join(root, d, "case.json")))
        if not names:
            _fail("no cases under %s" % root, "add a case dir holding case.json")
        results = [run_case(os.path.join(root, name), "compliant") for name in names]
        doc = {"pass": all(r["pass"] for r in results),
               "passed": sum(1 for r in results if r["pass"]),
               "failed": sum(1 for r in results if not r["pass"]),
               "cases": results}
        sys.exit(emit(doc))
    if "--case" not in opt:
        _fail("exec needs --case <dir> or --all",
              "run one case with --case evals/exec/<id> --patch compliant")
    patch_choice = opt.get("--patch", "compliant")
    if patch_choice not in PATCH_CHOICES:
        _fail("unknown --patch %r" % patch_choice,
              "choose one of: %s" % ", ".join(PATCH_CHOICES))
    doc = run_case(opt["--case"], patch_choice)
    sys.exit(emit(doc))


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0
    if argv[0] == "exec":
        cmd_exec(argv[1:])
        return 0
    _fail("unknown subcommand: %s" % argv[0], "use: exec")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
