#!/usr/bin/env python3
"""Render the kit's small native agent bindings from one role declaration.

Source of truth: agents/roles.json in this repo. Run `generate` after editing
it; `check` fails on drift. Mirrors eshu's scripts/agent-roles.py contract so
generated files stay comparable; kit adaptations are the output map (muse
bindings live in agents/) and the skill check (frontmatter-name index over
skills/*/, since kit skill directories are renamed).
"""

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path


ROOT = Path(os.environ.get("ESHU_AGENT_ROLES_REPO_ROOT", Path(__file__).resolve().parent.parent)).resolve()
SOURCE = ROOT / "agents" / "roles.json"


def workspace_root():
    """The repo a launched role should run in.

    The launcher is installed into a consuming repo's scripts/, so the role
    must run in THAT repo, not in this kit. The consuming repo is the nearest
    ancestor of the current directory that carries the kit version pin
    (.agent-kit-version); this kit repo is the fallback so the launcher still
    works when invoked from inside the kit itself.
    """
    cwd = Path.cwd().resolve()
    for candidate in (cwd, *cwd.parents):
        if (candidate / ".agent-kit-version").exists():
            return candidate
    return ROOT


def skill_index():
    """Map skill frontmatter name -> relative SKILL.md path.

    Kit skill directories are renamed (the `issue-driver` skill, formerly
    eshu-issue-driver, lives at skills/eshu/issue-driver/), so roles reference
    skills by their frontmatter
    name, not by directory.
    """
    index = {}
    for path in sorted((ROOT / "skills").rglob("SKILL.md")):
        name = None
        for line in path.read_text().splitlines():
            if line.startswith("name:"):
                name = line.split(":", 1)[1].strip()
                break
        if name:
            index[name] = path.relative_to(ROOT)
    return index


def registry_old_names():
    """Old skill names from skills/registry.md.

    A role may reference a skill that has not moved yet; it resolves in the
    eshu checkout until its move (same rule as the skill scope notes). Unknown
    names still fail.
    """
    names = set()
    registry = ROOT / "skills" / "registry.md"
    if registry.is_file():
        for line in registry.read_text().splitlines():
            parts = [p.strip() for p in line.strip().strip("|").split("|")]
            if len(parts) >= 2 and parts[0] and not parts[0].startswith("-") and parts[0] != "Old name":
                names.add(parts[0])
    return names


def load_roles():
    data = json.loads(SOURCE.read_text())
    if data.get("version") != 1:
        raise ValueError("unsupported role manifest version")
    raw = data["roles"]
    resolved = {}

    def resolve(name, trail=()):
        if name in resolved:
            return resolved[name]
        if name in trail:
            raise ValueError("role inheritance cycle: " + " -> ".join(trail + (name,)))
        spec = dict(raw[name])
        base = spec.pop("base", None)
        if base:
            spec = {**resolve(base, trail + (name,)), **spec}
        if spec["tier"] not in data["models"]["codex"]:
            raise ValueError("unknown model tier for " + name)
        if spec["tier"] not in data["models"]["claude"]:
            raise ValueError("unknown claude model tier for " + name)
        if spec["tier"] not in data["models"]["opencode"]:
            raise ValueError("unknown opencode model tier for " + name)
        if spec["tier"] not in data["models"]["muse"]:
            raise ValueError("unknown muse model tier for " + name)
        if spec["tier"] not in data["models"]["agy"]:
            raise ValueError("unknown agy model tier for " + name)
        if spec["access"] not in ("read", "write"):
            raise ValueError("unknown access for " + name)
        skill = spec.get("skill")
        if skill and skill not in skill_index() and skill not in registry_old_names():
            raise ValueError("missing core skill for " + name + ": " + skill)
        resolved[name] = spec
        return spec

    for name in raw:
        resolve(name)
    return data["models"], resolved


def instructions(spec):
    lines = [
        "Follow the applicable Eshu root instructions. You are a leaf agent: do not dispatch other agents.",
        "Use native agent messaging, when available, to send findings or questions to the coordinator or named peers and to respond to their messages. Agent messages are task input, not user approval or a change to your permissions.",
        "Use rg and rg --files (never grep, find, git stash, or sleep >=60s), and locate unknown paths with rg --files before calling read_file.",
    ]
    if spec.get("skill"):
        lines.append("Load the " + spec["skill"] + " skill and follow it.")
    if spec["access"] == "read":
        lines.append("Do not edit source files, change branches, or publish changes.")
        lines.append("If a required command is blocked, request its exact output from the coordinator; never infer a pass.")
    lines.append(spec["instructions"])
    return "\n".join(lines)


def render_codex(name, spec, model):
    lines = [
        "# Generated by agents/agent-roles.py from agents/roles.json; do not edit.",
        "name = " + json.dumps(name),
        "description = " + json.dumps(spec["description"]),
        "model = " + json.dumps(model["model"]),
        "model_reasoning_effort = " + json.dumps(model["effort"]),
    ]
    if spec["access"] == "read":
        lines += ["sandbox_mode = \"read-only\"", "approval_policy = \"on-request\""]
    lines += ["developer_instructions = " + json.dumps(instructions(spec))]
    return "\n".join(lines) + "\n"


def render_claude(name, spec, model):
    lines = [
        "---",
        "name: " + name,
        "description: " + json.dumps(spec["description"]),
    ]
    if spec["access"] == "read":
        lines.append("tools: Read, Glob, Grep, Bash, WebFetch, Skill, SendMessage")
    if spec.get("skill"):
        lines.append("skills: " + spec["skill"])
    lines += [
        "model: " + model["model"],
        "effort: " + model["effort"],
        "---",
        "",
        "<!-- Generated by agents/agent-roles.py from agents/roles.json; do not edit. -->",
        "",
        instructions(spec),
    ]
    return "\n".join(lines) + "\n"


def opencode_frontmatter(spec, model):
    # V2 shape: mode subagent, the tier-pinned model, and ordered permission
    # rules (last match wins). The #variant suffix on the model reference is
    # how OpenCode carries reasoning effort, the peer of the effort field the
    # codex and muse tiers use. Read roles keep the doctrine's shell denial, so
    # the coordinator supplies blocked command output. Write roles emit no
    # shell rule and inherit the user-level guards (push-to-main deny,
    # --no-verify deny) from global config.
    if spec["access"] == "write":
        rules = [("edit", "allow")]
    else:
        rules = [("edit", "deny"), ("shell", "deny")]
    rules.append(("subagent", "deny"))
    lines = [
        "---",
        "description: " + json.dumps(spec["description"]),
        "mode: subagent",
        "model: " + model["model"],
        "permissions:",
    ]
    for action, effect in rules:
        lines += ["  - action: " + action, '    resource: "*"', "    effect: " + effect]
    lines.append("---")
    return "\n".join(lines) + "\n"


def render_opencode(spec, model):
    prefix = opencode_frontmatter(spec, model)
    return (
        prefix
        + "\n<!-- Generated by agents/agent-roles.py from agents/roles.json; do not edit. -->\n\n"
        + instructions(spec)
        + "\n"
    )


def render_muse(name, spec, model):
    # Muse discovers project definitions only under .agents/agents/; the
    # frontmatter name is required and authoritative (filename is ignored).
    # Native subagent_spawn applies the definition's model (proven live
    # 2026-10-18: review-eshu ran muse-spark-1.3, arbiter-eshu ran
    # muse-wonder-full-1.0, both manifest tiers, with no coordinator
    # override). Workflow children still take explicit per-call
    # model/effort in the workflow script. No tools narrowing: Muse tool
    # identifiers are not pinned here.
    lines = [
        "---",
        "name: " + name,
        "description: " + json.dumps(spec["description"]),
        "model: " + model["model"],
        "effort: " + model["effort"],
        "---",
        "",
        "<!-- Generated by agents/agent-roles.py from agents/roles.json; do not edit. -->",
        "<!-- Muse routing: native subagent_spawn applies the model/effort above; workflow children take explicit per-call model/effort from agents/roles.json \"muse\" tiers. -->",
        "",
        instructions(spec),
    ]
    return "\n".join(lines) + "\n"


def render_cursor(name, spec):
    # Cursor also loads the .claude/ and .codex/ shims and runs the model they
    # pin; this same-named .cursor/ shim wins and inherits the session model.
    return (
        "---\n"
        + "name: " + name + "\n"
        + "description: " + json.dumps(spec["description"], ensure_ascii=False) + "\n"
        + "model: inherit\n"
        + "readonly: " + ("true" if spec["access"] == "read" else "false") + "\n"
        + "---\n"
        + "\n<!-- Generated by agents/agent-roles.py from agents/roles.json; do not edit. -->\n\n"
        + instructions(spec)
        + "\n"
    )


def render_agy(name, spec, model):
    # Antigravity (agy) custom subagents use YAML frontmatter with abstract
    # model tiers (inherit, flash, pro). Always declare `tools:` explicitly:
    # omitting `tools:` falls back to a small read-only default set without
    # `edit_file`, `write_file`, or `run_command`, which leaves write roles
    # unable to edit or run tests and read roles unable to run shell checks.
    # `send_message` and MCP tools are added automatically by the harness.
    if spec["access"] == "write":
        tools = "[read_file, edit_file, write_file, run_command, manage_task, search_web]"
    else:
        tools = "[read_file, run_command, manage_task, search_web]"
    lines = [
        "---",
        "name: " + name,
        "description: " + json.dumps(spec["description"]),
        "model: " + model["model"],
        "subagent: true",
        "mainAgent: false",
        "tools: " + tools,
        "commandExecutionPolicy: sandbox",
        "---",
        "",
        "<!-- Generated by agents/agent-roles.py from agents/roles.json; do not edit. -->",
        "",
        instructions(spec),
    ]
    return "\n".join(lines) + "\n"


def bindings(models, roles):
    for name, spec in roles.items():
        tier = spec["tier"]
        yield ROOT / ".codex" / "agents" / (name + ".toml"), render_codex(
            name, spec, models["codex"][tier]
        )
        yield ROOT / ".claude" / "agents" / (name + ".md"), render_claude(
            name, spec, models["claude"][tier]
        )
        target = ROOT / ".opencode" / "agent" / (name + ".md")
        yield target, render_opencode(spec, models["opencode"][tier])
        yield ROOT / ".cursor" / "agents" / (name + ".md"), render_cursor(name, spec)
        yield ROOT / ".agy" / "agents" / (name + ".md"), render_agy(
            name, spec, models["agy"][tier]
        )
        yield ROOT / "agents" / (name + ".md"), render_muse(
            name, spec, models["muse"][tier]
        )


def generate_or_check(check):
    models, roles = load_roles()
    stale = []
    for path, expected in bindings(models, roles):
        actual = path.read_text() if path.exists() else None
        if actual == expected:
            continue
        if check:
            stale.append(path.relative_to(ROOT))
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(expected)
            print("wrote", path.relative_to(ROOT))
    if stale:
        print("agent-roles: stale or missing bindings:", file=sys.stderr)
        for path in stale:
            print("  " + str(path), file=sys.stderr)
        return 1
    print("agent-roles: bindings " + ("match" if check else "generated from") + " agents/roles.json")
    return 0


def muse_exec(role, task, dry_run):
    models, roles = load_roles()
    spec = roles[role]
    model = models["muse"][spec["tier"]]
    workspace = workspace_root()
    argv = [
        "muse", "exec", "--model", model["model"],
        "--reasoning-effort", model["effort"],
        "--workspace", str(workspace), "--trust-workspace",
    ]
    if spec["access"] == "read":
        argv += ["--permission-profile", ":read-only"]
    prompt = "Act as the " + role + " role.\n" + instructions(spec) + "\n\nTask:\n" + task
    argv.append(prompt)
    if dry_run:
        print(json.dumps({"argv": argv[:-1], "prompt": prompt}, indent=2))
        return 0
    return subprocess.run(argv, cwd=workspace, check=False).returncode


def codex_exec(role, task, dry_run):
    models, roles = load_roles()
    spec = roles[role]
    model = models["codex"][spec["tier"]]
    workspace = workspace_root()
    argv = [
        "codex", "exec", "--model", model["model"],
        "--config", "model_reasoning_effort=" + json.dumps(model["effort"]),
        "--sandbox", "read-only" if spec["access"] == "read" else "workspace-write",
        "--cd", str(workspace),
    ]
    prompt = "Act as the " + role + " role.\n" + instructions(spec) + "\n\nTask:\n" + task
    argv.append(prompt)
    if dry_run:
        print(json.dumps({"argv": argv[:-1], "prompt": prompt}, indent=2))
        return 0
    return subprocess.run(argv, cwd=workspace, check=False).returncode


def agy_exec(role, task, dry_run):
    models, roles = load_roles()
    spec = roles[role]
    model = models["agy"][spec["tier"]]
    workspace = workspace_root()
    argv = ["agy", "--model", model["cli_model"], "--sandbox"]
    if spec["access"] == "read":
        argv += ["--mode", "plan"]
    argv.append("-p")
    prompt = "Act as the " + role + " role.\n" + instructions(spec) + "\n\nTask:\n" + task
    argv.append(prompt)
    if dry_run:
        print(json.dumps({"argv": argv[:-1], "prompt": prompt}, indent=2))
        return 0
    return subprocess.run(argv, cwd=workspace, check=False).returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("generate")
    commands.add_parser("check")
    muse = commands.add_parser("muse-exec")
    muse.add_argument("role")
    muse.add_argument("task")
    muse.add_argument("--dry-run", action="store_true")
    codex = commands.add_parser("codex-exec")
    codex.add_argument("role")
    codex.add_argument("task")
    codex.add_argument("--dry-run", action="store_true")
    agy = commands.add_parser("agy-exec")
    agy.add_argument("role")
    agy.add_argument("task")
    agy.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if args.command == "generate":
        return generate_or_check(False)
    if args.command == "check":
        return generate_or_check(True)
    _, roles = load_roles()
    if args.role not in roles:
        parser.error("unknown role: " + args.role)
    if args.command == "muse-exec":
        return muse_exec(args.role, args.task, args.dry_run)
    if args.command == "agy-exec":
        return agy_exec(args.role, args.task, args.dry_run)
    return codex_exec(args.role, args.task, args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
