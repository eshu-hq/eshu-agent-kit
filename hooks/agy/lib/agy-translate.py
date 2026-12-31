#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Translate between Antigravity (agy) hook envelopes and the kit core hooks.

  agy-translate.py in  <kind>   agy payload on stdin -> core payload on stdout
  agy-translate.py out <kind> <rc> <stdout-file> <stderr-file>
                                core result -> agy verdict JSON on stdout

Never raises: failure prints nothing (in) or `{}` (out; agy_run turns that into
empty output). "allow" is never emitted (agy treats it as auto-approval).
"""
import importlib.util
import json
import os
import re
import sys

sys.dont_write_bytecode = True

_HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("agy_state", os.path.join(_HERE, "agy-state.py"))
_state = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_state)

SKILL_RE = re.compile(r"/skills/(?:(?:core|eshu)/)?([^/]+)/SKILL\.md$")
MISSING_SKILLS_RE = re.compile(
    r"That surface is governed by project skill\(s\) not loaded in this context:\s*(.+)"
)
NUDGE_GUIDE = (
    "agy: load each skill named above by calling read_file on its SKILL.md "
    "(.../skills/<id>/SKILL.md); agy has no Skill tool. Then retry."
)


def _find_repo_root(start_path):
    if not start_path:
        return ""
    cur = os.path.abspath(start_path)
    if os.path.isfile(cur):
        cur = os.path.dirname(cur)
    for _ in range(16):
        if os.path.exists(os.path.join(cur, ".git")) or os.path.isdir(
            os.path.join(cur, "eshu-agent-kit", "skills")
        ):
            return cur
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    return ""


def _resolve_in_repo_skill(repo_root, skill_id):
    if not repo_root or not skill_id:
        return ""
    root_real = os.path.realpath(repo_root)
    canon = skill_id[len("eshu-") :] if skill_id.startswith("eshu-") else skill_id
    candidates = [
        os.path.join(repo_root, "eshu-agent-kit", "skills", "eshu", canon, "SKILL.md"),
        os.path.join(repo_root, "eshu-agent-kit", "skills", "core", canon, "SKILL.md"),
        os.path.join(repo_root, "skills", "eshu", canon, "SKILL.md"),
        os.path.join(repo_root, "skills", "core", canon, "SKILL.md"),
        os.path.join(repo_root, ".agents", "skills", skill_id, "SKILL.md"),
        os.path.join(repo_root, ".agents", "skills", canon, "SKILL.md"),
    ]
    for cand in candidates:
        if not os.path.isfile(cand):
            continue
        real = os.path.realpath(cand)
        if real == root_real or real.startswith(root_real + os.sep):
            return cand
    return ""


def _nudge_guide_for(reason):
    in_path = os.environ.get("KIT_AGY_IN") or ""
    if not in_path:
        return NUDGE_GUIDE
    try:
        payload = json.loads(_state.read_text(in_path))
    except ValueError:
        return NUDGE_GUIDE
    if not isinstance(payload, dict):
        return NUDGE_GUIDE
    m = MISSING_SKILLS_RE.search(reason)
    if not m:
        return NUDGE_GUIDE
    skill_ids = [s.strip() for s in m.group(1).split() if s.strip()]
    if not skill_ids:
        return NUDGE_GUIDE
    fp = (payload.get("tool_input") or {}).get("file_path") or ""
    repo_root = _find_repo_root(os.path.dirname(fp) if fp else "") or _find_repo_root(
        payload.get("cwd") or ""
    )
    resolved = [p for sid in skill_ids if (p := _resolve_in_repo_skill(repo_root, sid))]
    if not resolved:
        return NUDGE_GUIDE
    return (
        "agy: load each skill named above by calling read_file on its in-workspace SKILL.md ("
        + ", ".join(resolved)
        + "); agy has no Skill tool. Then retry."
    )


def unquote(val):
    """agy transcripts quote some args; mirror debrief_extract_agy._unquote."""
    if not isinstance(val, str):
        return ""
    s = val.strip()
    if len(s) >= 2 and s[0] == '"' and s[-1] == '"':
        try:
            dec = json.loads(s)
            if isinstance(dec, str):
                return dec
        except ValueError:
            return s[1:-1]
    return s


def _unquote_tree(node, depth=0):
    if depth > 16:
        return node
    if isinstance(node, str):
        return unquote(node)
    if isinstance(node, dict):
        return {k: _unquote_tree(v, depth + 1) for k, v in node.items()}
    if isinstance(node, list):
        return [_unquote_tree(v, depth + 1) for v in node]
    return node


def _extract_cwd(d):
    cwd = d.get("cwd")
    if isinstance(cwd, str) and cwd:
        return cwd
    ws = d.get("workspacePaths")
    return ws[0] if isinstance(ws, list) and ws and isinstance(ws[0], str) else ""


def _core_lib_dir():
    return os.environ.get("KIT_CORE_LIB_DIR") or ""


def build_in(kind, d):
    cid = d.get("conversationId")
    if not isinstance(cid, str) or not cid:
        return None
    cwd = _extract_cwd(d)
    sdir = _state.resolve_state_dir(d)
    tc = d.get("toolCall") if isinstance(d.get("toolCall"), dict) else {}
    args = tc.get("args") if isinstance(tc.get("args"), dict) else {}
    name = tc.get("name")
    base = {"session_id": cid, "cwd": cwd}
    if isinstance(d.get("stepIdx"), int):
        base["step_idx"] = d["stepIdx"]

    if kind == "session-start":
        base.update(hook_event_name="SessionStart", source="startup")
    elif kind == "skill-loaded":
        if name not in ("read_file", "view_file") or d.get("error"):
            return None
        path = unquote(args.get("Path")) or unquote(args.get("AbsolutePath"))
        m = SKILL_RE.search(path.replace("\\", "/"))
        if not m:
            return None
        base.update(hook_event_name="PostToolUse", tool_name="Skill", tool_input={"skill": m.group(1)})
    elif kind == "skill-nudge":
        if name in ("edit_file", "write_file"):
            path = unquote(args.get("Path"))
            if not path:
                return None
            path = path if path.startswith("/") or not cwd else cwd.rstrip("/") + "/" + path
            base.update(hook_event_name="PreToolUse", tool_name="Edit", tool_input={"file_path": path})
        elif name == "run_command":
            cmd = unquote(args.get("CommandLine"))
            if not cmd:
                return None
            base.update(hook_event_name="PreToolUse", tool_name="Bash", tool_input={"command": cmd})
        else:
            return None
    elif kind in ("worktree-edit-guard", "eshu-doc-staleness"):
        if name not in ("edit_file", "write_file"):
            return None
        if kind == "eshu-doc-staleness" and d.get("error"):
            return None
        path = unquote(args.get("Path"))
        if not path:
            return None
        path = path if path.startswith("/") or not cwd else cwd.rstrip("/") + "/" + path
        ev = "PostToolUse" if kind == "eshu-doc-staleness" else "PreToolUse"
        base.update(hook_event_name=ev, tool_name="Edit", tool_input={"file_path": path})
    elif kind in ("guard-live-gate", "pr-watch-guard", "issue-shape-guard", "command-deny", "proof-gate", "public-hygiene"):
        cmd = unquote(args.get("CommandLine"))
        if name != "run_command" or not cmd:
            return None
        base.update(hook_event_name="PreToolUse", tool_name="Bash", tool_input={"command": cmd})
    elif kind == "scheduled-prompt-guard":
        if name not in ("schedule", "invoke_subagent") or not args:
            return None
        base.update(hook_event_name="PreToolUse", tool_name=name, tool_input=_unquote_tree(args))
    elif kind == "owner-order-mint":
        prompt = d.get("lastUserInput")
        if not isinstance(prompt, str) or not prompt:
            return None
        if not _state.should_dedupe_prompt(sdir, "agy-mint-state.json", prompt, d.get("initialNumSteps"), skip_cont=True):
            return None
        base.update(hook_event_name="UserPromptSubmit", prompt=prompt)
    elif kind == "goal-refresh":
        prompt = d.get("lastUserInput")
        prompt_str = prompt if isinstance(prompt, str) else ""
        inv = d.get("invocationNum")
        init_steps = d.get("initialNumSteps")
        is_new_turn = bool(prompt_str) and (inv == 0 or inv is None) and _state.should_dedupe_prompt(
            sdir, "agy-refresh-state.json", prompt_str, init_steps, skip_cont=False
        )
        base.update(
            hook_event_name="UserPromptSubmit",
            prompt=prompt_str if is_new_turn else "",
            _agy_new_turn=is_new_turn,
            _agy_init_steps=init_steps,
        )
    elif kind == "on-compact":
        tp = unquote(d.get("transcriptPath"))
        fired, cp_step = _state.should_fire_compact(sdir, tp)
        if not tp or not fired:
            return None
        base.update(hook_event_name="SessionStart", source="compact")
        if cp_step is not None:
            base["checkpoint_step"] = cp_step
    elif kind in ("pr-watch-nudge", "issue-capture"):
        cmd = unquote(args.get("CommandLine"))
        if name != "run_command" or not cmd or d.get("error"):
            return None
        tr = d.get("toolResult") or d.get("result") or d.get("output") or ""
        if isinstance(tr, dict):
            tr = tr.get("output") or tr.get("stdout") or json.dumps(tr)
        base.update(
            hook_event_name="PostToolUse",
            tool_name="Bash",
            tool_input={"command": cmd},
            tool_response={"stdout": str(tr)},
        )
    elif kind == "goal-continue":
        active = d.get("continuationActive")
        if d.get("terminationReason") != "NO_TOOL_CALL" or not isinstance(active, bool):
            return None
        tid = _state.turn_id(sdir, active)
        if tid is None:
            return None
        base.update(
            hook_event_name="Stop",
            prompt_id=tid,
            stop_hook_active=active,
            transcript_path=d.get("transcriptPath") or "",
        )
    else:
        return None
    return base


def _in_payload():
    in_path = os.environ.get("KIT_AGY_IN") or ""
    if not in_path:
        return {}
    try:
        v = json.loads(_state.read_text(in_path))
        return v if isinstance(v, dict) else {}
    except ValueError:
        return {}


def _extract_additional_context(out_path):
    text = _state.read_text(out_path).strip()
    if not text:
        return ""
    try:
        v = json.loads(text)
        ctx = (v.get("hookSpecificOutput") or {}).get("additionalContext") or ""
        return ctx if isinstance(ctx, str) else ""
    except ValueError:
        return ""


def build_out(kind, rc, out_path, err_path):
    in_d = _in_payload()
    sdir = _state.resolve_state_dir(in_d)
    core_lib = _core_lib_dir()

    if kind in (
        "skill-nudge",
        "worktree-edit-guard",
        "guard-live-gate",
        "pr-watch-guard",
        "issue-shape-guard",
        "command-deny",
        "proof-gate",
        "public-hygiene",
        "scheduled-prompt-guard",
    ):
        if rc != 2:
            return {}
        reason = _state.read_text(err_path).strip()[:3500] or "blocked by an eshu-agent-kit hook"
        if kind == "skill-nudge":
            reason += "\n" + _nudge_guide_for(reason)
        return {"decision": "deny", "reason": reason}

    if kind in ("owner-order-mint", "on-compact") and rc == 0:
        ctx = _extract_additional_context(out_path)
        if ctx:
            if kind == "on-compact" and "read_file" not in ctx:
                ctx += " (agy: load skills via read_file on their SKILL.md; agy has no Skill tool.)"
            return {"injectSteps": [{"systemMessage": {"systemMessage": ctx}}]}
        return {}

    if kind == "session-start":
        cwd = in_d.get("cwd") or ""
        goal_file = os.path.join(sdir, "active-goal")
        args = ["build-anchor", sdir, cwd, "agy", "--reason", "start"]
        if os.path.isfile(goal_file):
            args += ["--goal-file", goal_file]
        ctx = _state.run_session_state(core_lib, args).strip()
        if ctx:
            return {"injectSteps": [{"systemMessage": {"systemMessage": ctx}}]}
        return {}

    if kind == "goal-refresh" and rc == 0:
        parts = []
        if in_d.get("_agy_new_turn"):
            ctx = _extract_additional_context(out_path).strip()
            if ctx:
                parts.append(ctx)
        # Always drain any queued PostToolUse notices (e.g. pr-watch-nudge, issue-capture)
        # immediately before the next model call, since agy PostToolUse has no additionalContext.
        drained = _state.run_session_state(core_lib, ["outbox-drain", sdir]).strip()
        if drained:
            parts.append(drained)
        # Debounced multi-day / high-step drift Compass Pulse.
        cwd = in_d.get("cwd") or ""
        drift_args = ["check-drift", sdir, cwd, "agy"]
        if isinstance(in_d.get("_agy_init_steps"), int):
            drift_args += ["--step", str(in_d["_agy_init_steps"])]
        goal_file = os.path.join(sdir, "active-goal")
        if os.path.isfile(goal_file):
            drift_args += ["--goal-file", goal_file]
        drift = _state.run_session_state(core_lib, drift_args).strip()
        if drift:
            parts.append(drift)
        if parts:
            return {"injectSteps": [{"systemMessage": {"systemMessage": "\n\n".join(parts)}}]}
        return {}

    if kind in ("pr-watch-nudge", "issue-capture") and rc == 0:
        # agy PostToolUse strictly accepts only {} or {"overwriteResult": ...}.
        # Queue any guidance into the session outbox so PreInvocation injects it cleanly.
        ctx = _extract_additional_context(out_path).strip()
        if ctx and core_lib:
            _state.run_session_state(core_lib, ["outbox-push", sdir, kind, ctx])
        return {}

    if kind == "goal-continue" and rc == 0:
        text = _state.read_text(out_path).strip()
        for cand in (text, text.splitlines()[-1] if text else ""):
            try:
                v = json.loads(cand)
            except ValueError:
                continue
            if isinstance(v, dict) and v.get("decision") == "block" and isinstance(v.get("reason"), str):
                _state.mark_continuation(sdir, True)
                return {"decision": "continue", "reason": v["reason"]}
            break
        _state.mark_continuation(sdir, False)
    return {}


def main(argv):
    mode = argv[1] if len(argv) > 1 else ""
    try:
        if mode == "in" and len(argv) == 3:
            d = json.loads(sys.stdin.read())
            res = build_in(argv[2], d) if isinstance(d, dict) else None
            if res is not None:
                sys.stdout.write(json.dumps(res))
        elif mode == "out":
            res = build_out(argv[2], int(argv[3]), argv[4], argv[5]) if len(argv) == 6 else {}
            sys.stdout.write(json.dumps(res))
    except Exception:
        if mode == "out":
            sys.stdout.write("{}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
