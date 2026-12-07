#!/usr/bin/env python3
"""Orphan-commit materialization and isolated executor runs for ablate (#186).

materialize overlays each condition spec onto HEAD as a root (orphan) commit
so `git log` inside a condition worktree can never show parent titles, and
asserts pairwise that only .md files differ. run executes one prompt per
condition per replicate in a detached worktree with fresh project-only
harness homes and audits files read vs written for leaks outside them.
"""
import getopt
import json
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from replay_ablate import (  # noqa: E402
    FAMILIES, _git, _inside, _load_json, _resolve_cmd, _valid_spec,
    _write_json, fail,
)


def cmd_materialize(args):
    try:
        opts, _ = getopt.getopt(args, "", ["repo=", "spec=", "out=", "help"])
    except getopt.GetoptError as exc:
        fail(str(exc), 2)
    repo = spec_path = out = ""
    for key, val in opts:
        if key == "--repo":
            repo = val
        elif key == "--spec":
            spec_path = val
        elif key == "--out":
            out = val
        elif key == "--help":
            print("materialize: overlay spec conditions as orphan commits.\n"
                  "Options: --repo PATH --spec FILE --out MANIFEST")
            return
    if not repo or not spec_path or not out:
        fail("materialize needs --repo, --spec, and --out", 2)
    conds = _valid_spec(_load_json(spec_path))
    _git(repo, "rev-parse", "--is-inside-work-tree")
    base = _git(repo, "rev-parse", "HEAD").strip()
    manifest_conds = []
    for idx, cond in enumerate(conds):
        name, branch = cond["name"], "ablate/%s" % cond["name"]
        exists = subprocess.run(
            ["git", "-C", repo, "show-ref", "--verify", "--quiet",
             "refs/heads/" + branch]).returncode == 0
        if exists:
            _git(repo, "branch", "-D", branch)
        wt = tempfile.mkdtemp(prefix="ablate-mat-")
        try:
            _git(repo, "worktree", "add", "--detach", wt, base)
            for rel, content in cond["files"].items():
                full = os.path.join(wt, rel)
                os.makedirs(os.path.dirname(full), exist_ok=True)
                with open(full, "w", encoding="utf-8") as fh:
                    fh.write(content)
            _git(wt, "add", "-A")
            _git(wt, "checkout", "--orphan", branch)
            _git(wt, "commit", "-q", "-m", "ablate: condition %s" % name)
            sha = _git(wt, "rev-parse", "HEAD").strip()
        finally:
            _git(repo, "worktree", "remove", "--force", wt)
        parents = _git(repo, "rev-list", "--parents", "-n", "1", sha).split()
        if parents != [sha]:
            fail("condition %r commit %s has parents (not orphan)" % (name, sha[:8]))
        rank = cond.get("rank", idx)
        if not isinstance(rank, int):
            fail("condition %r rank must be an integer" % name, 2)
        manifest_conds.append(
            {"name": name, "rank": rank, "sha": sha, "branch": branch})
    shas = [c["sha"] for c in manifest_conds]
    for i in range(len(shas)):
        for j in range(i + 1, len(shas)):
            names = _git(repo, "diff", "--name-only", shas[i], shas[j], "--").split()
            offenders = [n for n in names if not n.lower().endswith(".md")]
            if offenders:
                fail("conditions %s/%s differ in non-.md files: %s" % (
                    manifest_conds[i]["name"], manifest_conds[j]["name"],
                    ", ".join(offenders[:10])))
    manifest = {"version": 1, "repo": os.path.abspath(repo), "base": base,
                "ref": manifest_conds[0]["name"], "conditions": manifest_conds}
    _write_json(out, manifest)
    print("materialize: %d orphan conditions (base %s) -> %s" % (
        len(manifest_conds), base[:8], out))


def _audit_paths(wt, repdir, paths):
    inside, outside = [], []
    for raw in paths:
        norm = os.path.abspath(str(raw))
        (inside if _inside(wt, norm) or _inside(repdir, norm)
         else outside).append(norm)
    return sorted(inside), sorted(outside)


def cmd_run(args):
    try:
        opts, _ = getopt.getopt(args, "", [
            "repo=", "manifest=", "executor=", "prompt-file=", "exec-family=",
            "replicates=", "timeout=", "out=", "audit=", "keep-tmp", "help",
        ])
    except getopt.GetoptError as exc:
        fail(str(exc), 2)
    repo = manifest_path = executor = prompt_file = exec_family = ""
    out = audit_path = ""
    replicates, timeout, keep_tmp = 1, 300, False
    for key, val in opts:
        if key == "--repo":
            repo = val
        elif key == "--manifest":
            manifest_path = val
        elif key == "--executor":
            executor = val
        elif key == "--prompt-file":
            prompt_file = val
        elif key == "--exec-family":
            exec_family = val.strip().lower()
        elif key == "--replicates":
            try:
                replicates = int(val)
            except ValueError:
                fail("--replicates must be an integer", 2)
        elif key == "--timeout":
            try:
                timeout = int(val)
            except ValueError:
                fail("--timeout must be an integer", 2)
        elif key == "--out":
            out = val
        elif key == "--audit":
            audit_path = val
        elif key == "--keep-tmp":
            keep_tmp = True
        elif key == "--help":
            print("run: isolated per-replicate executor runs with leak audit.\n"
                  "Options: --repo PATH --manifest FILE --executor CMD\n"
                  "         --prompt-file FILE --exec-family FAMILY --replicates N\n"
                  "         --timeout SEC --out RUNS --audit AUDIT [--keep-tmp]")
            return
    if not repo or not manifest_path or not executor or not prompt_file \
            or not out or not audit_path:
        fail("run needs --repo, --manifest, --executor, --prompt-file, --out, --audit", 2)
    if exec_family not in FAMILIES:
        fail("unsupported --exec-family %r (expected %s)" % (exec_family, "|".join(FAMILIES)), 2)
    if replicates < 1:
        fail("--replicates must be >= 1", 2)
    if timeout < 1:
        fail("--timeout must be >= 1", 2)
    if not os.path.isfile(prompt_file):
        fail("prompt file not found: %s" % prompt_file)
    executor = _resolve_cmd("executor", executor)
    manifest = _load_json(manifest_path)
    conds = manifest.get("conditions") or []
    if len(conds) < 2:
        fail("manifest needs at least 2 conditions")
    runs, reps = [], []
    for cond in conds:
        for rep in range(replicates):
            repdir = tempfile.mkdtemp(prefix="replay-ablate-")
            home = os.path.join(repdir, "home")
            codex_home = os.path.join(repdir, "codex-home")
            claude_dir = os.path.join(repdir, "claude-home")
            for path in (home, codex_home, claude_dir):
                os.makedirs(path, exist_ok=True)
            marker = {"memories": False, "hooks": False,
                      "setting_sources": "project", "strict_mcp": True}
            with open(os.path.join(codex_home, "isolation.json"), "w",
                      encoding="utf-8") as fh:
                json.dump(marker, fh, indent=1)
            known = {os.path.join(codex_home, "isolation.json")}
            preexisting = []
            for root, _, files in os.walk(repdir):
                for leaf in files:
                    full = os.path.join(root, leaf)
                    if full not in known:
                        preexisting.append(os.path.relpath(full, repdir))
            wt = os.path.join(repdir, "wt")
            _git(repo, "worktree", "add", "--detach", wt, cond["sha"])
            prompt_copy = os.path.join(repdir, "prompt.txt")
            shutil.copyfile(prompt_file, prompt_copy)
            traj_path = os.path.join(repdir, "traj.json")
            env = dict(os.environ)
            env.update({
                "HOME": home,
                "XDG_DATA_HOME": os.path.join(repdir, "xdg-data"),
                "XDG_CONFIG_HOME": os.path.join(repdir, "xdg-config"),
                "XDG_CACHE_HOME": os.path.join(repdir, "xdg-cache"),
                "CODEX_HOME": codex_home,
                "CLAUDE_CONFIG_DIR": claude_dir,
                "REPLAY_ABLATE_CONDITION": cond["name"],
                "REPLAY_ABLATE_COMMIT": cond["sha"],
                "REPLAY_ABLATE_REPLICATE": str(rep),
                "REPLAY_ABLATE_HOMEDIR": home,
            })
            cmd = [executor, "--condition", cond["name"], "--commit", cond["sha"],
                   "--worktree", wt, "--prompt-file", prompt_copy,
                   "--out", traj_path, "--replicate", str(rep)]
            try:
                proc = subprocess.run(cmd, env=env, capture_output=True,
                                      text=True, timeout=timeout)
            except subprocess.TimeoutExpired:
                fail("executor timed out for %s rep %d after %ds" % (
                    cond["name"], rep, timeout))
            except OSError as exc:
                fail("executor could not execute: %s" % exc)
            if proc.returncode != 0:
                fail("executor failed for %s rep %d: %s" % (
                    cond["name"], rep, (proc.stderr or proc.stdout).strip()[-300:]))
            traj = _load_json(traj_path)
            if not isinstance(traj, dict) or not isinstance(traj.get("transcript"), str):
                fail("executor wrote no transcript for %s rep %d" % (cond["name"], rep))
            for field in ("files_read", "files_written"):
                vals = traj.get(field, [])
                if not isinstance(vals, list) or not all(isinstance(v, str) for v in vals):
                    fail("executor %s must be a string list for %s rep %d" % (
                        field, cond["name"], rep))
            reads_in, reads_out = _audit_paths(wt, repdir, traj.get("files_read", []))
            writes_in, writes_out = _audit_paths(wt, repdir, traj.get("files_written", []))
            leaked = bool(reads_out or writes_out)
            harness = dict(marker, codex_home=codex_home, home=home)
            reps.append({
                "condition": cond["name"], "replicate": rep,
                "reads": {"inside": reads_in, "outside": reads_out},
                "writes": {"inside": writes_in, "outside": writes_out},
                "leaked": leaked, "preexisting": sorted(preexisting),
                "harness_config": harness,
            })
            runs.append({"condition": cond["name"], "replicate": rep,
                         "sha": cond["sha"], "exec_family": exec_family, "traj": traj})
            if not keep_tmp:
                _git(repo, "worktree", "remove", "--force", wt)
                shutil.rmtree(repdir, ignore_errors=True)
    leaked_total = sum(1 for r in reps if r["leaked"])
    _write_json(out, runs)
    _write_json(audit_path, {"version": 1, "exec_family": exec_family,
                             "replicates": reps, "leaked_total": leaked_total})
    print("run: %d runs (%d conditions x %d replicates), leaks=%d" % (
        len(runs), len(conds), replicates, leaked_total))
    if leaked_total:
        bad = ["%s/rep%d" % (r["condition"], r["replicate"])
               for r in reps if r["leaked"]]
        fail("harness-state leak outside worktree in: %s (see %s)" % (
            ", ".join(bad[:10]), audit_path))
