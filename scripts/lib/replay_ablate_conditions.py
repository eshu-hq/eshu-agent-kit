#!/usr/bin/env python3
"""Orphan-commit materialization and isolated executor runs for ablate (#186).

materialize overlays each condition spec onto HEAD as a root (orphan) commit
and asserts pairwise that only .md files differ. run executes one prompt per
condition per replicate in a ref-scrubbed clone carrying only that
condition's commit (no other refs, remotes, or reflog reachability to
siblings or base history) with fresh harness homes and audits files read vs
written for leaks outside them, plus a post-executor scan that fails
replicates leaving files the transcript never reported. Residual: the
SOURCE repo still holds all
condition branches by design; each clone fetches exactly one commit, so
objects unreachable from any ref are never copied and sibling commits are
not enumerable from inside the clone.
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
    FAMILIES, PASSTHROUGH_ENV, _git, _inside, _load_json, _resolve_cmd,
    _valid_spec, _write_json, fail,
)


def _isolated_clone(src, sha, dest):
    """Fetch exactly one commit into a fresh repo: no refs, no remotes."""
    os.makedirs(dest, exist_ok=True)
    _git(dest, "init", "-q")
    _git(dest, "fetch", "-q", os.path.abspath(src), sha)
    _git(dest, "checkout", "-q", "--detach", "FETCH_HEAD")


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


def _unreported_files(repdir, wt, harness_paths, files_written, exempt_dirs,
                      cond_sha=""):
    """Files the executor left under repdir that it never reported.

    Falsifiable freshness tripwire: after the executor exits, every file
    under repdir outside the harness-provided home dirs (HOME,
    CODEX_HOME, CLAUDE_CONFIG_DIR, TMPDIR, XDG_* — benign session/cache
    state lands there; the scan exempts these dirs, so an unreported
    home write is not detected) must be harness-known (the prompt copy,
    the transcript itself) or
    listed in files_written. The worktree is compared via config-proof
    `git -c status.showUntrackedFiles=all status --porcelain -uall`
    (immune to the operator's status config) plus a HEAD-vs-condition-sha
    comparison that catches committed edits; git-ignored droppings never
    surface via status and clone metadata is never listed, so executor
    edits there count too. Returns repdir-relative paths, sorted.
    Executors must report everything they write under repdir outside the
    harness homes; anything else fails the replicate and is recorded in
    the audit as unreported. Homes are fresh per-replicate sandboxes
    discarded after the run; only reported paths are leak-audited. A
    nonzero git query raises _RepError instead of silently skipping the
    check.
    """
    reported = set()
    for raw in files_written:
        norm = os.path.abspath(str(raw))
        if _inside(repdir, norm):
            reported.add(norm)
    expected = set(harness_paths) | reported
    exempt = {os.path.abspath(str(d)) for d in exempt_dirs}
    found = []
    for root, dirs, files in os.walk(repdir):
        if root == wt or root.startswith(wt + os.sep):
            dirs[:] = []
            continue
        if root == repdir and "wt" in dirs:
            dirs.remove("wt")
        for leaf in files:
            full = os.path.join(root, leaf)
            if any(_inside(e, full) for e in exempt):
                continue
            if full not in expected:
                found.append(os.path.relpath(full, repdir))
    status = subprocess.run(
        ["git", "-C", wt, "-c", "status.showUntrackedFiles=all",
         "status", "--porcelain", "-uall"],
        capture_output=True, text=True)
    if status.returncode != 0:
        raise _RepError("git status failed in worktree: %s" % (
            (status.stderr or status.stdout).strip()[-300:]))
    for line in status.stdout.splitlines():
        entry = line[3:]
        if " -> " in entry:
            entry = entry.rsplit(" -> ", 1)[1]
        entry = entry.strip().strip('"')
        if entry:
            full = os.path.normpath(os.path.join(wt, entry))
            if full not in reported:
                found.append(os.path.relpath(full, repdir))
    if cond_sha:
        head = subprocess.run(["git", "-C", wt, "rev-parse", "HEAD"],
                              capture_output=True, text=True)
        if head.returncode != 0:
            raise _RepError("git rev-parse HEAD failed in worktree: %s" % (
                (head.stderr or head.stdout).strip()[-300:]))
        if head.stdout.strip() != cond_sha:
            diff = subprocess.run(
                ["git", "-C", wt, "diff", "--name-only", cond_sha, "HEAD"],
                capture_output=True, text=True)
            if diff.returncode != 0:
                raise _RepError("git diff %s..HEAD failed: %s" % (
                    cond_sha[:8],
                    (diff.stderr or diff.stdout).strip()[-300:]))
            names = [n.strip() for n in diff.stdout.splitlines() if n.strip()]
            if not names:
                names = ["HEAD moved from %s (empty commit?)" % cond_sha[:8]]
            for name in names:
                if name.startswith("HEAD moved"):
                    found.append(name)
                else:
                    found.append(os.path.relpath(
                        os.path.normpath(os.path.join(wt, name)), repdir))
    return sorted(found)


class _RepError(Exception):
    """Per-replicate executor failure, raised so cmd_run can audit first."""

    def __init__(self, msg, code=1):
        super().__init__(msg)
        self.msg = msg
        self.code = code


def _write_run_artifacts(out, audit_path, runs, reps, exec_family):
    """Persist runs/audit JSON; shared by the success and failure paths."""
    leaked_total = sum(1 for r in reps if r.get("leaked"))
    _write_json(out, runs)
    _write_json(audit_path, {"version": 1, "exec_family": exec_family,
                             "replicates": reps,
                             "leaked_total": leaked_total})
    return leaked_total


def _run_replicate(repo, cond, rep, executor, prompt_file, exec_family,
                    timeout, keep_tmp, runs, reps):
    """Run one replicate and append its runs/reps records.

    Executor errors raise _RepError after the failed replicate is
    recorded; the repdir is removed unless keep_tmp is set. After the
    executor exits, files it left under repdir outside the harness homes
    but never reported in files_written — loose, staged, or committed
    (HEAD-vs-condition-sha) — also raise _RepError, naming them.
    """
    repdir = tempfile.mkdtemp(prefix="replay-ablate-")
    unreported = []
    try:
        home = os.path.join(repdir, "home")
        codex_home = os.path.join(repdir, "codex-home")
        claude_dir = os.path.join(repdir, "claude-home")
        tmpdir = os.path.join(repdir, "tmp")
        xdg_data = os.path.join(repdir, "xdg-data")
        xdg_config = os.path.join(repdir, "xdg-config")
        xdg_cache = os.path.join(repdir, "xdg-cache")
        for path in (home, codex_home, claude_dir, tmpdir):
            os.makedirs(path, exist_ok=True)
        # Homes the harness points the executor at: benign session/cache
        # writes land here, so the unreported-file scan exempts them.
        # Unreported home writes are not detected (accepted: fresh
        # per-replicate sandboxes discarded after the run); only
        # reported paths are leak-audited.
        exempt_dirs = {home, codex_home, claude_dir, tmpdir,
                       xdg_data, xdg_config, xdg_cache}
        # Real harness config files (not self-attested markers). Claude:
        # settings.json "hooks" map is the format install-hooks merges
        # into (see install-hooks-global-claude.sh); empty disables
        # user-level hooks for this home. Codex: only repo-evidenced
        # keys (see docs/eshu/agent-orchestration.md) — approval_policy
        # "on-request" keeps approval prompting on; a fresh home carries
        # no trust_level entries so project-layer .codex/ stays untrusted.
        # No repo-documented key disables Codex memories, so none is
        # claimed here; Muse/Agy have no repo-documented config-file
        # format (the runner passes CLI flags), so no file is written.
        settings_path = os.path.join(claude_dir, "settings.json")
        with open(settings_path, "w", encoding="utf-8") as fh:
            json.dump({"hooks": {}}, fh, indent=1)
        codex_config_path = os.path.join(codex_home, "config.toml")
        with open(codex_config_path, "w", encoding="utf-8") as fh:
            fh.write("# replay-ablate per-replicate Codex home (#186).\n"
                     "# Fresh home: no trust_level entries, so project-layer\n"
                     "# .codex/ is untrusted by default; no repo-documented\n"
                     "# key disables memories (not claimed).\n"
                     'approval_policy = "on-request"\n')
        wt = os.path.join(repdir, "wt")
        _isolated_clone(repo, cond["sha"], wt)
        prompt_copy = os.path.join(repdir, "prompt.txt")
        shutil.copyfile(prompt_file, prompt_copy)
        traj_path = os.path.join(repdir, "traj.json")
        harness = {"repdir": repdir, "worktree": wt, "home": home,
                   "codex_home": codex_home, "claude_dir": claude_dir,
                   "tmpdir": tmpdir, "claude_settings": settings_path,
                   "codex_config": codex_config_path}
        env = {k: v for k, v in os.environ.items()
               if k in PASSTHROUGH_ENV}
        env.update({
            "HOME": home,
            "XDG_DATA_HOME": xdg_data,
            "XDG_CONFIG_HOME": xdg_config,
            "XDG_CACHE_HOME": xdg_cache,
            "TMPDIR": tmpdir,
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
        except subprocess.TimeoutExpired as exc:
            raise _RepError("executor timed out for %s rep %d after %ds" % (
                cond["name"], rep, timeout)) from exc
        except OSError as exc:
            raise _RepError("executor could not execute: %s" % exc) from exc
        if proc.returncode != 0:
            raise _RepError("executor failed for %s rep %d: %s" % (
                cond["name"], rep,
                (proc.stderr or proc.stdout).strip()[-300:]))
        try:
            with open(traj_path, encoding="utf-8") as traj_fh:
                traj = json.load(traj_fh)
        except (OSError, ValueError) as exc:
            raise _RepError("executor transcript %s unreadable: %s" % (
                traj_path, exc)) from exc
        if (not isinstance(traj, dict)
                or not isinstance(traj.get("transcript"), str)):
            raise _RepError("executor wrote no transcript for %s rep %d" % (
                cond["name"], rep))
        for field in ("files_read", "files_written"):
            vals = traj.get(field, [])
            if (not isinstance(vals, list)
                    or not all(isinstance(v, str) for v in vals)):
                raise _RepError(
                    "executor %s must be a string list for %s rep %d" % (
                        field, cond["name"], rep))
        reads_in, reads_out = _audit_paths(
            wt, repdir, traj.get("files_read", []))
        writes_in, writes_out = _audit_paths(
            wt, repdir, traj.get("files_written", []))
        leaked = bool(reads_out or writes_out)
        harness_paths = {settings_path, codex_config_path,
                         prompt_copy, traj_path}
        unreported = _unreported_files(repdir, wt, harness_paths,
                                       traj.get("files_written", []),
                                       exempt_dirs, cond["sha"])
        if unreported:
            raise _RepError(
                "executor left unreported files for %s rep %d: %s" % (
                    cond["name"], rep, ", ".join(unreported)))
        reps.append({
            "condition": cond["name"], "replicate": rep,
            "reads": {"inside": reads_in, "outside": reads_out},
            "writes": {"inside": writes_in, "outside": writes_out},
            "leaked": leaked, "unreported": unreported,
            "harness_config": harness,
        })
        runs.append({"condition": cond["name"], "replicate": rep,
                     "sha": cond["sha"], "exec_family": exec_family,
                     "traj": traj})
    except _RepError as exc:
        reps.append({
            "condition": cond["name"], "replicate": rep,
            "reads": {"inside": [], "outside": []},
            "writes": {"inside": [], "outside": []},
            "leaked": False, "unreported": sorted(unreported),
            "harness_config": harness,
            "error": exc.msg,
        })
        runs.append({
            "condition": cond["name"], "replicate": rep,
            "sha": cond["sha"], "exec_family": exec_family,
            "error": exc.msg,
        })
        raise
    finally:
        if not keep_tmp:
            shutil.rmtree(repdir, ignore_errors=True)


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
            try:
                _run_replicate(repo, cond, rep, executor, prompt_file,
                               exec_family, timeout, keep_tmp, runs, reps)
            except _RepError as exc:
                _write_run_artifacts(out, audit_path, runs, reps, exec_family)
                fail(exc.msg, exc.code)
    leaked_total = _write_run_artifacts(out, audit_path, runs, reps,
                                        exec_family)
    print("run: %d runs (%d conditions x %d replicates), leaks=%d" % (
        len(runs), len(conds), replicates, leaked_total))
    if leaked_total:
        bad = ["%s/rep%d" % (r["condition"], r["replicate"])
               for r in reps if r["leaked"]]
        fail("harness-state leak outside worktree in: %s (see %s)" % (
            ", ".join(bad[:10]), audit_path))
