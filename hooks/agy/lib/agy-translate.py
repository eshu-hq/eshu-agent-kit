#!/usr/bin/env python3
"""Translate between Antigravity (agy) hook envelopes and the kit siblings.

The kit hooks under .claude/hooks read Claude-shaped snake_case payloads and
block with exit 2 + stderr. agy sends camelCase JSON and reads ONE JSON object
on stdout, so each adapter translates in and out:

  agy-translate.py in  <kind>   agy payload on stdin -> sibling payload on
      stdout; nothing when the event is not applicable (a non-SKILL.md read,
      an unguarded tool, a Stop that is not a plain turn end, ...), which the
      wrapper turns into the neutral empty reply.
  agy-translate.py out <kind> <rc> <stdout-file> <stderr-file>
      sibling result -> the agy verdict JSON object on stdout.

kind: skill-loaded | skill-nudge | guard-live-gate | pr-watch-guard |
pr-watch-nudge | issue-shape-guard | command-deny | proof-gate |
worktree-edit-guard | scheduled-prompt-guard | owner-order-mint |
on-compact | goal-continue. Never
raises: failure prints nothing (in) or `{}` (out; agy_run turns that into
empty output). "allow" is never produced
(agy defines it as an automatic approval).
"""
import hashlib
import json
import os
import re
import sys
import uuid

SKILL_RE = re.compile(r"/skills/(?:(?:core|eshu)/)?([^/]+)/SKILL\.md$")
MISSING_SKILLS_RE = re.compile(
    r"That surface is governed by project skill\(s\) not loaded in this context:\s*(.+)"
)
NUDGE_GUIDE = (
    "agy: load each skill named above by calling read_file on its SKILL.md "
    "(.../skills/<id>/SKILL.md); agy has no Skill tool. Then retry the edit."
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
        payload = json.loads(read(in_path))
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
        + "); agy has no Skill tool. Then retry the edit."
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


def read(path):
    try:
        return open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return ""


def _safe_cid(cid):
    return re.sub(r"[^A-Za-z0-9._-]", "-", cid)[:80]


def _atomic_write(path, content):
    tmp = "%s.%d" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write(content)
        os.replace(tmp, path)
        return True
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return False


def _cont_path(cid):
    return os.path.join(os.environ.get("TMPDIR") or "/tmp", "agy-cont-" + _safe_cid(cid))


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


def _should_mint_prompt(cid, prompt, init_steps):
    """Deduplicate PreInvocation so each user prompt mints at most once.

    PreInvocation fires before every model call in a turn with the same
    lastUserInput and initialNumSteps, and Stop-hook continuations reuse
    lastUserInput with a larger initialNumSteps. Track the last processed
    (prompt_hash, initial_steps) and skip both intra-turn repeats and
    Stop-forced continuations. Fails closed (returns False) if state cannot be
    persisted, so a turn can never mint repeatedly.
    """
    state_path = os.path.join(os.environ.get("TMPDIR") or "/tmp", "agy-mint-state-" + _safe_cid(cid))
    cont_path = _cont_path(cid)
    h = hashlib.sha256(prompt.encode("utf-8", "surrogatepass")).hexdigest()
    prev = {}
    try:
        raw = read(state_path)
        if raw:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                prev = parsed
    except ValueError:
        prev = {}
    step_key = init_steps if isinstance(init_steps, int) and not isinstance(init_steps, bool) else None
    same_prompt = prev.get("prompt_hash") == h
    if same_prompt:
        if step_key is None or prev.get("initial_steps") == step_key:
            return False
        if os.path.exists(cont_path):
            _atomic_write(state_path, json.dumps({"prompt_hash": h, "initial_steps": step_key}))
            try:
                os.unlink(cont_path)
            except OSError:
                pass
            return False
    else:
        try:
            os.unlink(cont_path)
        except OSError:
            pass
    return _atomic_write(state_path, json.dumps({"prompt_hash": h, "initial_steps": step_key}))


def _count_checkpoints(transcript_path):
    """Count top-level CHECKPOINT records in an agy JSONL transcript."""
    if not transcript_path or not os.path.isfile(transcript_path):
        return 0
    count = 0
    try:
        with open(transcript_path, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if '"CHECKPOINT"' not in line:
                    continue
                try:
                    rec = json.loads(line)
                except ValueError:
                    continue
                if isinstance(rec, dict) and rec.get("type") == "CHECKPOINT":
                    count += 1
    except OSError:
        return 0
    return count


def _should_fire_compact(cid, transcript_path):
    """Fire once per newly observed CHECKPOINT in transcriptPath.

    Tracks transcript identity (dev, ino, size) alongside checkpoint count so
    transcript rotation, replacement, or truncation resets the epoch and never
    drops a compaction reminder. If state cannot be persisted, fires rather
    than suppressing so stale skill markers are always cleared.
    """
    count = _count_checkpoints(transcript_path)
    if count <= 0:
        return False
    try:
        st = os.stat(transcript_path)
        dev, ino, size = st.st_dev, st.st_ino, st.st_size
    except OSError:
        dev, ino, size = None, None, None
    state_path = os.path.join(
        os.environ.get("TMPDIR") or "/tmp", "agy-compact-state-" + _safe_cid(cid)
    )
    prev_count, prev_dev, prev_ino, prev_size = 0, None, None, None
    try:
        raw = read(state_path)
        if raw:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                if isinstance(parsed.get("checkpoints"), int):
                    prev_count = parsed["checkpoints"]
                prev_dev = parsed.get("dev")
                prev_ino = parsed.get("ino")
                prev_size = parsed.get("size")
    except ValueError:
        pass
    rotated = (
        (prev_dev is not None and dev is not None and (prev_dev != dev or prev_ino != ino))
        or (isinstance(prev_size, int) and size is not None and size < prev_size)
        or (count < prev_count)
    )
    if not rotated and count <= prev_count:
        return False
    _atomic_write(
        state_path,
        json.dumps({"checkpoints": count, "dev": dev, "ino": ino, "size": size}),
    )
    return True


def turn_id(cid, active):
    """agy has no turn id: mint one per conversation turn.

    continuationActive false starts a new turn (new id); true reuses the id
    from the state file, so the sibling's per-turn no-progress budget
    accumulates. An id that cannot be persisted returns None (neutral): a
    fresh id on every stop would reset the budget and loop.
    """
    path = os.path.join(os.environ.get("TMPDIR") or "/tmp", "agy-turn-" + _safe_cid(cid))
    tid = read(path).strip() if active else ""
    if tid:
        return tid
    tid = uuid.uuid4().hex[:16]
    if not _atomic_write(path, tid):
        return None
    return tid


def build_in(kind, d):
    cid = d.get("conversationId")
    if not isinstance(cid, str) or not cid:
        return None
    cwd = d.get("cwd")
    if not isinstance(cwd, str) or not cwd:
        ws = d.get("workspacePaths")
        cwd = ws[0] if isinstance(ws, list) and ws and isinstance(ws[0], str) else ""
    tc = d.get("toolCall") if isinstance(d.get("toolCall"), dict) else {}
    args = tc.get("args") if isinstance(tc.get("args"), dict) else {}
    name = tc.get("name")
    base = {"session_id": cid, "cwd": cwd}
    if kind == "skill-loaded":
        if name not in ("read_file", "view_file") or d.get("error"):
            return None  # a failed read is not a load
        path = unquote(args.get("Path")) or unquote(args.get("AbsolutePath"))
        m = SKILL_RE.search(path.replace("\\", "/"))
        if not m:
            return None
        base.update(hook_event_name="PostToolUse", tool_name="Skill", tool_input={"skill": m.group(1)})
    elif kind in ("skill-nudge", "worktree-edit-guard"):
        if name not in ("edit_file", "write_file"):
            return None
        path = unquote(args.get("Path"))
        if not path:
            return None
        path = path if path.startswith("/") or not cwd else cwd.rstrip("/") + "/" + path
        base.update(hook_event_name="PreToolUse", tool_name="Edit", tool_input={"file_path": path})
    elif kind in ("guard-live-gate", "pr-watch-guard", "issue-shape-guard", "command-deny", "proof-gate"):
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
        if not _should_mint_prompt(cid, prompt, d.get("initialNumSteps")):
            return None
        base.update(hook_event_name="UserPromptSubmit", prompt=prompt)
    elif kind == "on-compact":
        tp = unquote(d.get("transcriptPath"))
        if not tp or not _should_fire_compact(cid, tp):
            return None
        base.update(hook_event_name="SessionStart", source="compact")
    elif kind == "pr-watch-nudge":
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
        # Act only on a plain turn end, and only when loop protection exists
        # (continuationActive arrived in agy 1.5.6; absent => never force).
        if d.get("terminationReason") != "NO_TOOL_CALL" or not isinstance(active, bool):
            return None
        tid = turn_id(cid, active)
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


def _mark_continuation(active):
    in_path = os.environ.get("KIT_AGY_IN") or ""
    if not in_path:
        return
    try:
        cid = json.loads(read(in_path)).get("session_id")
    except ValueError:
        return
    if not isinstance(cid, str) or not cid:
        return
    cp = _cont_path(cid)
    if active:
        _atomic_write(cp, "1")
    else:
        try:
            os.unlink(cp)
        except OSError:
            pass


def build_out(kind, rc, out_path, err_path):
    if kind in ("skill-nudge", "worktree-edit-guard", "guard-live-gate", "pr-watch-guard", "issue-shape-guard", "command-deny", "proof-gate", "scheduled-prompt-guard"):
        if rc != 2:
            return {}
        reason = read(err_path).strip()[:3500] or "blocked by an eshu-agent-kit hook"
        if kind == "skill-nudge":
            reason += "\n" + _nudge_guide_for(reason)
        return {"decision": "deny", "reason": reason}
    if kind in ("owner-order-mint", "on-compact") and rc == 0:
        text = read(out_path).strip()
        try:
            v = json.loads(text) if text else {}
            ctx = (v.get("hookSpecificOutput") or {}).get("additionalContext") or ""
            if isinstance(ctx, str) and ctx:
                if kind == "on-compact":
                    ctx += " (agy: load skills via read_file on their SKILL.md; agy has no Skill tool.)"
                return {"injectSteps": [{"systemMessage": {"systemMessage": ctx}}]}
        except ValueError:
            pass
        return {}
    if kind == "pr-watch-nudge" and rc == 0:
        text = read(out_path).strip()
        try:
            v = json.loads(text) if text else {}
            ctx = (v.get("hookSpecificOutput") or {}).get("additionalContext") or ""
            if isinstance(ctx, str) and ctx:
                return {"additionalContext": ctx}
        except ValueError:
            pass
        return {}
    if kind == "goal-continue" and rc == 0:
        text = read(out_path).strip()
        for cand in (text, text.splitlines()[-1] if text else ""):
            try:
                v = json.loads(cand)
            except ValueError:
                continue
            if isinstance(v, dict) and v.get("decision") == "block" and isinstance(v.get("reason"), str):
                _mark_continuation(True)
                return {"decision": "continue", "reason": v["reason"]}
            break
        _mark_continuation(False)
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
