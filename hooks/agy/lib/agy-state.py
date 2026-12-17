#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
"""Per-conversation state helpers for Antigravity (agy) hook adapters.

All state lives inside agy's own boundary:
  1. KIT_STATE_DIR env var if set
  2. <artifactDirectoryPath>/scratch/agent-kit when artifactDirectoryPath is present
  3. ${XDG_STATE_HOME:-$HOME/.local/state}/agy/agent-kit/<safe_cid>
  4. ${TMPDIR:-/tmp}/agent-kit-agy/<safe_cid> (fallback when HOME is unset)

Never writes into `.claude/` or `/tmp/claude-*`.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import uuid

sys.dont_write_bytecode = True


def safe_cid(cid):
    return re.sub(r"[^A-Za-z0-9._-]", "-", str(cid or "na"))[:80]


def resolve_state_dir(payload):
    env_dir = (os.environ.get("KIT_STATE_DIR") or "").strip()
    if env_dir:
        return env_dir.rstrip("/")
    art = ""
    cid = "na"
    if isinstance(payload, dict):
        raw_art = payload.get("artifactDirectoryPath")
        if isinstance(raw_art, str) and raw_art.strip():
            art = raw_art.strip()
        raw_cid = payload.get("conversationId") or payload.get("session_id")
        if isinstance(raw_cid, str) and raw_cid.strip():
            cid = raw_cid.strip()
    if art:
        return os.path.join(art.rstrip("/"), "scratch", "agent-kit")
    home = os.environ.get("HOME") or ""
    if home:
        base = os.environ.get("XDG_STATE_HOME") or os.path.join(home, ".local", "state")
        return os.path.join(base.rstrip("/"), "agy", "agent-kit", safe_cid(cid))
    return os.path.join(os.environ.get("TMPDIR") or "/tmp", "agent-kit-agy", safe_cid(cid))


def read_text(path):
    try:
        return open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return ""


def atomic_write(path, content):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
    except OSError:
        return False
    tmp = f"{path}.{os.getpid()}"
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


def _cont_path(state_dir):
    return os.path.join(state_dir, "agy-cont")


def mark_continuation(state_dir, active):
    cp = _cont_path(state_dir)
    if active:
        atomic_write(cp, "1")
    else:
        try:
            os.unlink(cp)
        except OSError:
            pass


def should_dedupe_prompt(state_dir, fname, prompt, init_steps, skip_cont=True):
    """Deduplicate PreInvocation so each user prompt runs at most once."""
    state_path = os.path.join(state_dir, fname)
    cont_path = _cont_path(state_dir)
    h = hashlib.sha256(prompt.encode("utf-8", "surrogatepass")).hexdigest()
    prev = {}
    try:
        raw = read_text(state_path)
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
        if skip_cont and os.path.exists(cont_path):
            atomic_write(state_path, json.dumps({"prompt_hash": h, "initial_steps": step_key}))
            try:
                os.unlink(cont_path)
            except OSError:
                pass
            return False
    elif skip_cont:
        try:
            os.unlink(cont_path)
        except OSError:
            pass
    return atomic_write(state_path, json.dumps({"prompt_hash": h, "initial_steps": step_key}))


def scan_checkpoints(transcript_path):
    """Return (count, last_step_index) of top-level CHECKPOINT records."""
    if not transcript_path or not os.path.isfile(transcript_path):
        return 0, None
    count = 0
    last_step = None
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
                    si = rec.get("step_index")
                    if isinstance(si, int) and not isinstance(si, bool):
                        last_step = si
    except OSError:
        return 0, None
    return count, last_step


def should_fire_compact(state_dir, transcript_path):
    """Return (fired, last_checkpoint_step) once per newly observed CHECKPOINT."""
    count, last_step = scan_checkpoints(transcript_path)
    if count <= 0:
        return False, None
    try:
        st = os.stat(transcript_path)
        dev, ino, size = st.st_dev, st.st_ino, st.st_size
    except OSError:
        dev, ino, size = None, None, None
    state_path = os.path.join(state_dir, "agy-compact-state.json")
    prev_count, prev_dev, prev_ino, prev_size = 0, None, None, None
    try:
        raw = read_text(state_path)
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
        return False, None
    atomic_write(
        state_path,
        json.dumps({"checkpoints": count, "dev": dev, "ino": ino, "size": size, "last_step": last_step}),
    )
    return True, last_step


def turn_id(state_dir, active):
    """Mint one turn id per conversation turn inside agy's state dir."""
    path = os.path.join(state_dir, "agy-turn-id")
    tid = read_text(path).strip() if active else ""
    if tid:
        return tid
    tid = uuid.uuid4().hex[:16]
    if not atomic_write(path, tid):
        return None
    return tid


def run_session_state(core_lib_dir, args):
    """Invoke hooks/lib/session-state.py without writing bytecode."""
    script = os.path.join(core_lib_dir, "session-state.py")
    if not os.path.isfile(script):
        return ""
    try:
        r = subprocess.run(
            [sys.executable, "-I", "-B", script, *args],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=5,
            text=True,
        )
        return r.stdout if r.returncode == 0 else ""
    except Exception:
        return ""
