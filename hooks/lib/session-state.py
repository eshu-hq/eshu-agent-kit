#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Compaction-proof per-session sidecar state, Re-Anchor Card, and Drift Pulse.

All state lives inside the active harness's own state directory (`state_dir`),
never inside a git repository working tree and never hardcoded to `.claude/`.

Subcommands:
  record-skill  <state_dir> <skill> [--step N]
  check-skill   <state_dir> <skill> [--step N] [--ttl-steps K] [--ttl-secs S]
  on-compact    <state_dir> <cwd> <harness> [--mode pre|post] [--checkpoint N]
                [--goal-file PATH] [--legacy-sid12 SID12]
  check-drift   <state_dir> <cwd> <harness> [--step N] [--goal-file PATH]
                [--min-steps 80] [--min-gap-secs 7200]
  build-anchor  <state_dir> <cwd> <harness> [--goal-file PATH] [--reason R]
  outbox-push   <state_dir> <kind> <message>
  outbox-drain  <state_dir>
  pending-note  <state_dir> <cwd> <harness> [--clear]
"""
import glob
import json
import os
import re
import subprocess
import sys
import time

STICKY_SKILLS = frozenset({
    "issue-driver", "eshu-issue-driver", "code-review", "eshu-code-review",
    "session-lifecycle", "eshu-session-lifecycle", "architect",
    "show-me-your-work", "diagnostic-rigor", "eshu-diagnostic-rigor",
})


def _state_path(state_dir):
    return os.path.join(state_dir, "session-state.json")


def _load(state_dir):
    try:
        with open(_state_path(state_dir), encoding="utf-8", errors="replace") as fh:
            d = json.load(fh)
            return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def _save(state_dir, data):
    try:
        os.makedirs(state_dir, exist_ok=True)
        path = _state_path(state_dir)
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, sort_keys=True)
            fh.write("\n")
        os.replace(tmp, path)
        return True
    except OSError:
        return False


def _git_info(cwd):
    if not cwd or not os.path.isdir(cwd):
        return {}
    cmd = ["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", cwd]
    info = {}
    for key, args in (("worktree", ["rev-parse", "--show-toplevel"]), ("branch", ["branch", "--show-current"]), ("head", ["rev-parse", "--short=12", "HEAD"])):
        try:
            r = subprocess.run(cmd + args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2, text=True)
            if r.returncode == 0 and r.stdout.strip():
                info[key] = r.stdout.strip()
        except Exception:
            pass
    return info


def _find_kit_root(cwd):
    cur = os.path.abspath(cwd) if cwd else ""
    while cur and cur != "/":
        if os.path.exists(os.path.join(cur, ".agent-kit-version")):
            return cur
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    return ""


def _resolve_skill_path(cwd, skill_id):
    if not cwd or not skill_id:
        return ""
    root = _find_kit_root(cwd) or cwd
    canon = skill_id[5:] if skill_id.startswith("eshu-") else skill_id
    for cand in (
        os.path.join(root, ".agents", "skills", skill_id, "SKILL.md"),
        os.path.join(root, ".agents", "skills", canon, "SKILL.md"),
        os.path.join(root, "eshu-agent-kit", "skills", "eshu", canon, "SKILL.md"),
        os.path.join(root, "eshu-agent-kit", "skills", "core", canon, "SKILL.md"),
        os.path.join(root, "skills", "eshu", canon, "SKILL.md"),
        os.path.join(root, "skills", "core", canon, "SKILL.md"),
    ):
        if os.path.isfile(cand):
            return cand
    return ""


def _load_derived_constraints(state_dir, cwd):
    """Read active DERIVED: constraints from decisions.tsv (same rules as show-me-your-work)."""
    candidates = [os.path.join(state_dir, "decisions.tsv"), os.path.join(os.path.dirname(state_dir), "decisions.tsv")]
    if cwd and os.path.isdir(cwd):
        candidates.append(os.path.join(cwd, "decisions.tsv"))
    seen, active, order = set(), {}, []
    for path in candidates:
        real = os.path.realpath(path) if os.path.isfile(path) else ""
        if not real or real in seen:
            continue
        seen.add(real)
        try:
            with open(real, encoding="utf-8", errors="replace") as fh:
                for idx, line in enumerate(fh):
                    if idx == 0 and line.startswith("ts\t"):
                        continue
                    cols = line.rstrip("\r\n").split("\t")
                    if len(cols) < 6:
                        continue
                    phase, dec, ev, res = cols[1].strip(), cols[2].strip(), cols[4].strip(), cols[5].strip().lower()
                    if phase != "constraint" or not dec.startswith("DERIVED:"):
                        continue
                    if res == "active":
                        if dec not in active:
                            order.append(dec)
                        active[dec] = ev
                    elif res == "superseded":
                        active.pop(dec, None)
        except OSError:
            continue
    return [(d, active[d]) for d in order if d in active][:8]


def _read_goal_summary(goal_file):
    if not goal_file or not os.path.isfile(goal_file):
        return "", [], []
    try:
        lines = open(goal_file, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return "", [], []
    consents, targets, body = [], [], []
    in_meta, saw_session = True, False
    for line in lines:
        s = line.lstrip()
        low = s.lower()
        if in_meta:
            if low.startswith("done"):
                return "", [], []
            if low.startswith("consent:"):
                val = s.split(":", 1)[1].strip()
                if val:
                    consents.append(val)
                continue
            if low.startswith("targets:"):
                val = s.split(":", 1)[1].strip()
                if val:
                    targets.append(val)
                continue
            if s.startswith("SESSION:") and not saw_session:
                saw_session = True
                continue
            in_meta = False
        body.append(line)
    if not body or body[0].lstrip().lower().startswith("done"):
        return "", [], []
    return " ".join(x.strip() for x in body if x.strip())[:320], consents, targets


def _reload_instruction(harness, cwd, skills):
    if not skills:
        return ""
    if harness == "agy":
        parts = [f"{s} ({p})" if (p := _resolve_skill_path(cwd, s)) else s for s in skills]
        return "Reload via read_file: " + ", ".join(parts)
    if harness == "muse":
        return "Reload via read_skill: " + ", ".join(skills)
    if harness == "claude":
        return "Reload via Skill tool: " + ", ".join(skills)
    return "Reload SKILL.md: " + ", ".join(skills)


def _clear_skill_markers(state_dir, legacy_sid12=""):
    sdir = os.path.join(state_dir, "skills")
    if os.path.isdir(sdir):
        for p in glob.glob(os.path.join(sdir, "*")):
            try:
                os.unlink(p)
            except OSError:
                pass
    if legacy_sid12:
        safe = re.sub(r"[^A-Za-z0-9_-]", "", legacy_sid12)[:12]
        if safe:
            for p in glob.glob(f"/tmp/claude-skill-loaded-{safe}-*"):
                try:
                    os.unlink(p)
                except OSError:
                    pass


def _build_anchor_text(state, state_dir, cwd, harness, goal_file, reason):
    epoch = int(state.get("compaction_epoch") or 0)
    gi = _git_info(cwd)
    goal_txt, consents, targets = _read_goal_summary(goal_file)
    constraints = _load_derived_constraints(state_dir, cwd)
    pre_skills = state.get("pre_compact_skills") or []
    sticky = [s for s in pre_skills if s in STICKY_SKILLS]
    surface = [s for s in pre_skills if s not in STICKY_SKILLS]

    lines = []
    if reason in ("compact", "resume"):
        lines.append(
            f"CONTEXT WAS COMPACTED OR RESUMED (epoch {epoch}). Loaded skill bodies are GONE "
            "even if the summary mentions them; do not trust summarized gate results without citing or re-running."
        )
    elif reason == "drift":
        lines.append("SESSION COMPASS (re-anchoring after long step/time gap or branch move):")
    elif reason == "start":
        if not goal_txt and not constraints:
            return ""
        lines.append("SESSION BOOTSTRAP (resuming existing session state):")
    else:
        lines.append(f"SESSION RE-ANCHOR (epoch {epoch}):")

    if gi:
        parts = [f"{k}={gi[k]}" for k in ("worktree", "branch", "head") if k in gi]
        if parts:
            lines.append("Workspace: " + " ".join(parts))
    if goal_txt:
        lines.append("Active goal: " + goal_txt)
    if consents:
        lines.append("Consent granted: " + ", ".join(consents))
    if targets:
        lines.append("Mechanical targets: " + ", ".join(targets))
    if constraints:
        lines.append("Active DERIVED constraints:")
        for dec, ev in constraints:
            lines.append(f"  - {dec}" + (f" [{ev}]" if ev else ""))
    if reason in ("compact", "resume"):
        ordered = []
        for s in ["session-lifecycle"] + sticky + surface:
            if s not in ordered:
                ordered.append(s)
        lines.append(_reload_instruction(harness, cwd, ordered[:8]))
    if reason in ("compact", "resume", "drift"):
        lines.append(
            "Tool discipline: use rg / rg --files (never grep, find, git stash, or sleep >=60s); "
            "locate unknown paths with rg --files before read_file; re-run make verify (or repo check) after the final edit."
        )
    return "\n".join(lines)


def cmd_record_skill(argv):
    state_dir, skill = argv[0], argv[1]
    step = _opt_int(argv[2:], "--step", None)
    safe = re.sub(r"[^A-Za-z0-9-]", "", skill)[:40]
    if not safe:
        return 0
    sdir = os.path.join(state_dir, "skills")
    try:
        os.makedirs(sdir, exist_ok=True)
        with open(os.path.join(sdir, safe), "w", encoding="utf-8") as fh:
            fh.write(f"{int(time.time())}\n")
    except OSError:
        pass
    st = _load(state_dir)
    skills = st.setdefault("skills", {})
    skills[safe] = {
        "loaded_at": int(time.time()),
        "step": step,
        "epoch": int(st.get("compaction_epoch") or 0),
        "sticky": safe in STICKY_SKILLS,
    }
    _save(state_dir, st)
    return 0


def cmd_check_skill(argv):
    state_dir, skill = argv[0], argv[1]
    step = _opt_int(argv[2:], "--step", None)
    ttl_steps = _opt_int(argv[2:], "--ttl-steps", int(os.environ.get("KIT_SKILL_TTL_STEPS") or 0))
    ttl_secs = _opt_int(argv[2:], "--ttl-secs", int(os.environ.get("KIT_SKILL_TTL_SECS") or 0))
    canon = skill[5:] if skill.startswith("eshu-") else skill
    cands = (skill, canon, "eshu-" + canon)
    sdir = os.path.join(state_dir, "skills")
    matched = [c for c in cands if os.path.isfile(os.path.join(sdir, c))]
    if not matched:
        return 1
    if ttl_steps <= 0 and ttl_secs <= 0:
        return 0
    st = _load(state_dir)
    skills = st.get("skills") or {}
    now = int(time.time())
    for c in matched:
        rec = skills.get(c)
        if not isinstance(rec, dict):
            return 0
        if ttl_secs > 0 and rec.get("loaded_at") and (now - int(rec["loaded_at"])) > ttl_secs:
            continue
        if ttl_steps > 0 and step is not None and rec.get("step") is not None and (step - int(rec["step"])) > ttl_steps:
            continue
        return 0
    return 1


def cmd_on_compact(argv):
    state_dir, cwd, harness = argv[0], argv[1], argv[2]
    mode = _opt_str(argv[3:], "--mode", "post")
    checkpoint = _opt_int(argv[3:], "--checkpoint", None)
    goal_file = _opt_str(argv[3:], "--goal-file", "")
    legacy_sid12 = _opt_str(argv[3:], "--legacy-sid12", "")

    st = _load(state_dir)
    prev_skills = sorted((st.get("skills") or {}).keys())
    if prev_skills:
        st["pre_compact_skills"] = prev_skills
    st["skills"] = {}
    st["compaction_epoch"] = int(st.get("compaction_epoch") or 0) + 1
    if checkpoint is not None:
        st["last_checkpoint_step"] = checkpoint
    st["workspace"] = _git_info(cwd)
    now = int(time.time())
    st["last_compact_ts"] = now
    _clear_skill_markers(state_dir, legacy_sid12)

    if mode == "pre":
        st["compacted_pending"] = True
        _save(state_dir, st)
        return 0

    st["compacted_pending"] = False
    st["last_anchor_ts"] = now
    if checkpoint is not None:
        st["last_anchor_step"] = checkpoint
    _save(state_dir, st)
    if _find_kit_root(cwd):
        sys.stdout.write(_build_anchor_text(st, state_dir, cwd, harness, goal_file, "compact"))
    return 0


def cmd_check_drift(argv):
    state_dir, cwd, harness = argv[0], argv[1], argv[2]
    step = _opt_int(argv[3:], "--step", None)
    goal_file = _opt_str(argv[3:], "--goal-file", "")
    min_steps = _opt_int(argv[3:], "--min-steps", int(os.environ.get("KIT_DRIFT_STEPS") or 80))
    min_gap = _opt_int(argv[3:], "--min-gap-secs", int(os.environ.get("KIT_DRIFT_GAP_SECS") or 7200))

    st = _load(state_dir)
    now = int(time.time())
    gi = _git_info(cwd)

    if st.get("compacted_pending"):
        st["compacted_pending"] = False
        st["last_anchor_ts"] = now
        if step is not None:
            st["last_anchor_step"] = step
        st["workspace"] = gi
        _save(state_dir, st)
        if _find_kit_root(cwd):
            sys.stdout.write(_build_anchor_text(st, state_dir, cwd, harness, goal_file, "compact"))
        return 0

    last_ts = st.get("last_anchor_ts")
    last_step = st.get("last_anchor_step")
    prev_ws = st.get("workspace") or {}
    if last_ts is None:
        st["last_anchor_ts"] = now
        if step is not None:
            st["last_anchor_step"] = step
        st["workspace"] = gi
        _save(state_dir, st)
        return 0

    step_drift = min_steps > 0 and step is not None and last_step is not None and (step - int(last_step)) >= min_steps
    time_drift = min_gap > 0 and (now - int(last_ts)) >= min_gap
    branch_moved = bool(gi.get("branch") and prev_ws.get("branch") and gi["branch"] != prev_ws["branch"])
    if not (step_drift or time_drift or branch_moved):
        return 0

    st["last_anchor_ts"] = now
    if step is not None:
        st["last_anchor_step"] = step
    st["workspace"] = gi
    _save(state_dir, st)
    goal_txt, _, _ = _read_goal_summary(goal_file)
    constraints = _load_derived_constraints(state_dir, cwd)
    if goal_txt or constraints or branch_moved:
        sys.stdout.write(_build_anchor_text(st, state_dir, cwd, harness, goal_file, "drift"))
    return 0


def cmd_build_anchor(argv):
    state_dir, cwd, harness = argv[0], argv[1], argv[2]
    goal_file = _opt_str(argv[3:], "--goal-file", "")
    reason = _opt_str(argv[3:], "--reason", "start")
    st = _load(state_dir)
    if reason == "start":
        st.setdefault("last_anchor_ts", int(time.time()))
        st["workspace"] = _git_info(cwd)
        _save(state_dir, st)
    txt = _build_anchor_text(st, state_dir, cwd, harness, goal_file, reason)
    if txt:
        sys.stdout.write(txt)
    return 0


def cmd_outbox_push(argv):
    state_dir, kind, msg = argv[0], argv[1], argv[2]
    if not msg.strip():
        return 0
    st = _load(state_dir)
    box = st.setdefault("outbox", [])
    if not isinstance(box, list):
        box = []
        st["outbox"] = box
    box.append({"kind": kind, "message": msg.strip()[:3000], "ts": int(time.time())})
    st["outbox"] = box[-10:]
    _save(state_dir, st)
    return 0


def cmd_outbox_drain(argv):
    state_dir = argv[0]
    st = _load(state_dir)
    box = st.get("outbox")
    if not isinstance(box, list) or not box:
        return 0
    msgs = [str(item.get("message") or "").strip() for item in box if isinstance(item, dict) and item.get("message")]
    st["outbox"] = []
    _save(state_dir, st)
    if msgs:
        sys.stdout.write("\n\n".join(msgs))
    return 0


def cmd_pending_note(argv):
    state_dir, cwd, harness = argv[0], argv[1], argv[2]
    clear = "--clear" in argv[3:]
    st = _load(state_dir)
    if not st.get("compacted_pending"):
        return 0
    if clear:
        st["compacted_pending"] = False
        st["last_anchor_ts"] = int(time.time())
        _save(state_dir, st)
    if _find_kit_root(cwd):
        sys.stdout.write(_build_anchor_text(st, state_dir, cwd, harness, "", "compact"))
    return 0


def _opt_str(args, flag, default):
    for i, a in enumerate(args):
        if a == flag and i + 1 < len(args):
            return args[i + 1]
    return default


def _opt_int(args, flag, default):
    v = _opt_str(args, flag, None)
    if v is None:
        return default
    try:
        return int(v)
    except ValueError:
        return default


CMDS = {
    "record-skill": (cmd_record_skill, 2),
    "check-skill": (cmd_check_skill, 2),
    "on-compact": (cmd_on_compact, 3),
    "check-drift": (cmd_check_drift, 3),
    "build-anchor": (cmd_build_anchor, 3),
    "outbox-push": (cmd_outbox_push, 3),
    "outbox-drain": (cmd_outbox_drain, 1),
    "pending-note": (cmd_pending_note, 3),
}


def main(argv):
    if len(argv) < 2 or argv[1] not in CMDS:
        return 0
    fn, min_args = CMDS[argv[1]]
    if len(argv) - 2 < min_args:
        return 0
    try:
        return fn(argv[2:])
    except Exception:
        return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
