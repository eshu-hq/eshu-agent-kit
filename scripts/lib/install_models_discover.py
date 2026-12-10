#!/usr/bin/env python3
"""Model discovery and tier lookup helpers for install.sh.

Subcommands:
  role-tiers <roles.json>
      Print tab-separated ``role<TAB>tier`` rows sorted by role name.
  discover <harness> <roles.json> <installed_dir>
      Print ``META<TAB><live><TAB><source>`` followed by
      ``MODEL<TAB><id><TAB><is_live><TAB><hint>`` rows for the harness.
  provider-summary <harness> <source>
      Read model IDs from stdin and print a wrapped per-provider count summary.
"""

from __future__ import annotations

import collections
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
from typing import Any

ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
OPENCODE_MODEL_RE = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._:@/+=-]+$")
TIER_ORDER = ("fast", "workhorse", "deep", "arbiter")


def _load_json(path: pathlib.Path) -> dict[str, Any]:
    """Load a JSON object from disk, returning an empty dict on error."""
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _strip_jsonc(raw: str) -> str:
    """Strip // comments, /* */ comments, and trailing commas string-safely."""
    out: list[str] = []
    i, n, in_str = 0, len(raw), False
    while i < n:
        c = raw[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(raw[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
        elif c == '"':
            in_str = True
            out.append(c)
            i += 1
        elif raw.startswith("//", i):
            while i < n and raw[i] != "\n":
                i += 1
        elif raw.startswith("/*", i):
            j = raw.find("*/", i + 2)
            i = n if j < 0 else j + 2
        else:
            out.append(c)
            i += 1
    no_comments = "".join(out)

    cleaned: list[str] = []
    i, n, in_str = 0, len(no_comments), False
    while i < n:
        c = no_comments[i]
        if in_str:
            cleaned.append(c)
            if c == "\\" and i + 1 < n:
                cleaned.append(no_comments[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
        elif c == '"':
            in_str = True
            cleaned.append(c)
            i += 1
        elif c == ",":
            j = i + 1
            while j < n and no_comments[j] in " \t\r\n":
                j += 1
            if j < n and no_comments[j] in "}]":
                i += 1
            else:
                cleaned.append(c)
                i += 1
        else:
            cleaned.append(c)
            i += 1
    return "".join(cleaned)


def cmd_role_tiers(roles_path: pathlib.Path) -> int:
    """Emit sorted role<TAB>tier lines from agents/roles.json."""
    data = _load_json(roles_path)
    raw = data.get("roles")
    if not isinstance(raw, dict):
        return 0
    resolved: dict[str, str] = {}

    def get_tier(name: str, trail: tuple[str, ...] = ()) -> str:
        if name in resolved:
            return resolved[name]
        if name in trail or name not in raw or not isinstance(raw[name], dict):
            return ""
        spec = raw[name]
        tier = spec.get("tier") if isinstance(spec.get("tier"), str) else ""
        if not tier and isinstance(spec.get("base"), str):
            tier = get_tier(spec["base"], trail + (name,))
        resolved[name] = tier
        return tier

    for name in sorted(raw):
        print(f"{name}\t{get_tier(name)}")
    return 0


def _kit_defaults(roles_data: dict[str, Any], harness: str) -> list[str]:
    """Return deduplicated kit default models for one harness in tier order."""
    models_sec = roles_data.get("models")
    if not isinstance(models_sec, dict):
        return []
    sec = models_sec.get(harness)
    if not isinstance(sec, dict):
        return []
    keys = list(TIER_ORDER) + [k for k in sec if k not in TIER_ORDER]
    out: list[str] = []
    for tier in keys:
        entry = sec.get(tier)
        if isinstance(entry, dict):
            val = entry.get("model")
            if isinstance(val, str) and val and val not in out:
                out.append(val)
    return out


def _installed_models(installed_dir: pathlib.Path) -> list[str]:
    """Read custom model values from already-installed regular agent files."""
    out: list[str] = []
    if not installed_dir.is_dir():
        return out
    for fp in sorted(installed_dir.iterdir()):
        if not fp.is_file() or fp.is_symlink() or fp.stat().st_size == 0:
            continue
        if fp.suffix not in (".md", ".toml"):
            continue
        try:
            for line in fp.read_text(encoding="utf-8", errors="replace").splitlines():
                m = re.match(r'^model\s*[:=]\s*"?([^"]+)"?\s*$', line)
                if m:
                    val = m.group(1).strip()
                    if val and val not in out:
                        out.append(val)
                    break
        except OSError:
            pass
    return out


def _opencode_variant_hints() -> dict[str, str]:
    """Load effort-variant hints from the local OpenCode models.json cache."""
    home = pathlib.Path.home()
    xdg_cache = pathlib.Path(os.environ.get("XDG_CACHE_HOME") or (home / ".cache"))
    data = _load_json(xdg_cache / "opencode" / "models.json")
    hints: dict[str, str] = {}
    for prov, pinfo in data.items():
        if not isinstance(pinfo, dict):
            continue
        models = pinfo.get("models")
        if not isinstance(models, dict):
            continue
        for mid, minfo in models.items():
            if not isinstance(minfo, dict):
                continue
            opts = minfo.get("reasoning_options")
            if not isinstance(opts, list):
                continue
            for opt in opts:
                if isinstance(opt, dict) and opt.get("type") == "effort":
                    vals = [str(v) for v in (opt.get("values") or []) if v]
                    if vals:
                        hints[f"{prov}/{mid}"] = "variants: " + "|".join(vals)
                        break
    return hints


def _opencode_config_models() -> list[str]:
    """Extract configured models from ~/.config/opencode/opencode.jsonc safely."""
    cfg = pathlib.Path.home() / ".config" / "opencode" / "opencode.jsonc"
    if not cfg.is_file():
        return []
    try:
        raw = cfg.read_text(encoding="utf-8")
        try:
            data = json.loads(raw)
        except Exception:
            data = json.loads(_strip_jsonc(raw))
    except Exception:
        return []
    if not isinstance(data, dict):
        return []
    out: list[str] = []
    top = data.get("model")
    if isinstance(top, str) and top:
        out.append(top)
    for key in ("agents", "agent"):
        sec = data.get(key)
        if not isinstance(sec, dict):
            continue
        for entry in sec.values():
            if isinstance(entry, dict):
                val = entry.get("model")
                if isinstance(val, str) and val and val not in out:
                    out.append(val)
    return out


def _emit(live: bool, source: str, rows: list[tuple[str, bool, str]]) -> None:
    """Print META and deduplicated MODEL tab-separated rows."""
    print(f"META\t{1 if live else 0}\t{source}")
    seen: set[str] = set()
    for mid, is_live, hint in rows:
        if not mid or mid in seen:
            continue
        seen.add(mid)
        print(f"MODEL\t{mid}\t{1 if is_live else 0}\t{hint}")


def _run_opencode_models(argv: list[str], timeout: float = 5.0) -> list[str]:
    """Run one `opencode models` invocation and return sorted valid model IDs."""
    try:
        res = subprocess.run(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=timeout,
            check=False,
        )
    except Exception:
        return []
    if res.returncode != 0:
        return []
    found: list[str] = []
    for line in res.stdout.splitlines():
        clean = ANSI_RE.sub("", line).strip()
        if OPENCODE_MODEL_RE.match(clean):
            found.append(clean)
    return sorted(set(found))


def cmd_discover(harness: str, roles_path: pathlib.Path, installed_dir: pathlib.Path) -> int:
    """Discover available models for one harness and print META/MODEL rows."""
    roles_data = _load_json(roles_path)
    home = pathlib.Path.home()

    if harness == "opencode":
        found: list[str] = []
        if shutil.which("opencode"):
            xdg_config = pathlib.Path(os.environ.get("XDG_CONFIG_HOME") or (home / ".config"))
            has_service = (xdg_config / "opencode" / "service.json").is_file()
            attempts = (
                [["opencode", "models"], ["opencode", "models", "--standalone"]]
                if has_service
                else [["opencode", "models", "--standalone"], ["opencode", "models"]]
            )
            for argv in attempts:
                found = _run_opencode_models(argv, timeout=3.0 if len(argv) == 2 else 5.0)
                if found:
                    break
        if found:
            vhints = _opencode_variant_hints()
            _emit(True, "opencode models", [(m, True, vhints.get(m, "")) for m in found])
        else:
            rows = [(m, False, "kit default") for m in _kit_defaults(roles_data, "opencode")]
            for m in _opencode_config_models():
                rows.append((m, False, "configured"))
            _emit(False, "kit defaults", rows)
        return 0

    if harness == "codex":
        cache_data = _load_json(home / ".codex" / "models_cache.json")
        models = cache_data.get("models") if isinstance(cache_data.get("models"), list) else []
        listed = [
            str(m.get("slug", "")).strip()
            for m in models
            if isinstance(m, dict) and m.get("visibility") == "list" and m.get("slug")
        ]
        if not listed:
            listed = [
                str(m.get("slug", "")).strip()
                for m in models
                if isinstance(m, dict) and m.get("slug")
            ]
        cached = [slug for slug in listed if slug]
        if cached:
            rows = [(m, True, "cache") for m in cached]
            for m in _kit_defaults(roles_data, "codex"):
                rows.append((m, False, "kit default"))
            _emit(True, "~/.codex/models_cache.json", rows)
        else:
            rows = [(m, False, "kit default") for m in _kit_defaults(roles_data, "codex")]
            for m in _installed_models(installed_dir):
                rows.append((m, False, "installed"))
            _emit(False, "kit defaults", rows)
        return 0

    if harness == "claude":
        rows = [(m, False, "") for m in _kit_defaults(roles_data, "claude")]
        rows.append(("inherit", False, ""))
        for m in _installed_models(installed_dir):
            rows.append((m, False, "installed"))
        _emit(False, "claude aliases", rows)
        return 0

    if harness == "agy":
        rows = [(m, False, "") for m in _kit_defaults(roles_data, "agy")]
        for m in _installed_models(installed_dir):
            rows.append((m, False, "installed"))
        _emit(False, "agy subagent tiers", rows)
        return 0

    if harness == "cursor":
        rows = [("inherit", False, "")]
        for m in _installed_models(installed_dir):
            rows.append((m, False, "installed"))
        _emit(False, "cursor defaults", rows)
        return 0

    rows = [(m, False, "") for m in _kit_defaults(roles_data, harness)]
    for m in _installed_models(installed_dir):
        rows.append((m, False, "installed"))
    _emit(False, "kit defaults", rows)
    return 0


def cmd_provider_summary(harness: str, source: str) -> int:
    """Summarize model counts by provider prefix from stdin."""
    ids = [line.strip() for line in sys.stdin if line.strip()]
    counts = collections.Counter(m.split("/", 1)[0] if "/" in m else "default" for m in ids)
    parts = [f"{prov} ({cnt})" for prov, cnt in sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))]
    print(f"Available models for {harness}: {len(ids)} across {len(counts)} providers (from {source}):")
    line = "  "
    for idx, part in enumerate(parts):
        sep = ", " if idx + 1 < len(parts) else ""
        if len(line) + len(part) + len(sep) > 84 and line.strip():
            print(line.rstrip())
            line = "  "
        line += part + sep
    if line.strip():
        print(line.rstrip())
    return 0


def main(argv: list[str]) -> int:
    """Dispatch CLI subcommands."""
    if len(argv) < 2:
        sys.stderr.write("usage: install_models_discover.py (role-tiers|discover|provider-summary) ...\n")
        return 2
    sub = argv[1]
    if sub == "role-tiers" and len(argv) == 3:
        return cmd_role_tiers(pathlib.Path(argv[2]))
    if sub == "discover" and len(argv) == 5:
        return cmd_discover(argv[2], pathlib.Path(argv[3]), pathlib.Path(argv[4]))
    if sub == "provider-summary" and len(argv) == 4:
        return cmd_provider_summary(argv[2], argv[3])
    sys.stderr.write(f"error: invalid arguments for {sub}\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
