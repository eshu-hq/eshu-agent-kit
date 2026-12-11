#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Enforces shellcheck/shfmt hygiene on tracked *.sh files and bans AI
# attribution markers across tracked files, with hermetic RED/GREEN tests.
# Pass --attribution-only to run only the attribution checks (docs CI lane).
# Pass --require-tools (or set CI=true) to fail when shellcheck or shfmt is
# missing on PATH instead of recording a skip.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MODE="all"
REQUIRE_TOOLS=0
for arg in "$@"; do
	case "${arg}" in
	--attribution-only)
		MODE="attribution-only"
		;;
	--require-tools)
		REQUIRE_TOOLS=1
		;;
	*)
		printf 'unknown argument: %s\n' "${arg}" >&2
		exit 2
		;;
	esac
done

python3 - "${KIT_DIR}" "${MODE}" "${REQUIRE_TOOLS}" <<'EOF'
import os, pathlib, re, shutil, subprocess, sys, tempfile

root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
require_tools = sys.argv[3] == "1" or os.environ.get("CI", "").lower() == "true"
passed = failed = skipped = 0
AI_PAT = re.compile(
    r"(?:^\s*(?:(?:#|//|\*)\s*)?Co-Authored-By:.*"
    r"(?:Claude|Anthropic|OpenAI|Gemini|Copilot|Cursor|ChatGPT|Codex|Windsurf|Aider|Devin|Muse)"
    r"|Generated with.*Claude Code)",
    re.IGNORECASE,
)


def report(cond: bool, ok_msg: str, fail_msg: str = "") -> None:
    global passed, failed
    if cond:
        print(f"ok - {ok_msg}")
        passed += 1
    else:
        print(f"not ok - {fail_msg or ok_msg}")
        failed += 1


def missing_tool(tool: str) -> None:
    global failed, skipped
    if require_tools:
        print(f"not ok - {tool} not installed on PATH (required by --require-tools / CI=true)")
        failed += 1
    else:
        print(f"skip - {tool} not installed on PATH")
        skipped += 1


def git_files(*patterns: str) -> list[str]:
    return subprocess.run(
        ["git", "-C", str(root), "ls-files", *patterns],
        capture_output=True, text=True, check=True,
    ).stdout.splitlines()


def check_attribution(entries: list[tuple[str, pathlib.Path]]) -> list[str]:
    hits: list[str] = []
    for rel, path in entries:
        if rel == "scripts/tests/test-shell-hygiene.sh" or rel.startswith("testdata/") or "/testdata/" in rel:
            continue
        if not path.is_file():
            continue
        for idx, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if AI_PAT.search(line):
                hits.append(f"{rel}:{idx}:{line}")
    return hits


if mode == "all":
    sh_files = [str(root / rel) for rel in git_files("*.sh") if (root / rel).is_file()]
    if shutil.which("shellcheck"):
        res = subprocess.run(["shellcheck", "--severity=error", *sh_files], capture_output=True, text=True)
        report(
            res.returncode == 0,
            f"shellcheck --severity=error passed on {len(sh_files)} tracked *.sh files",
            f"shellcheck --severity=error failed:\n{res.stdout}{res.stderr}",
        )
    else:
        missing_tool("shellcheck")

    if shutil.which("shfmt"):
        res = subprocess.run(["shfmt", "--diff", *sh_files], capture_output=True, text=True)
        report(
            res.returncode == 0 and res.stdout == "",
            f"shfmt --diff clean on {len(sh_files)} tracked *.sh files",
            f"shfmt --diff found unformatted shell:\n{res.stdout}{res.stderr}",
        )
        with tempfile.TemporaryDirectory() as td:
            bad = pathlib.Path(td) / "bad.sh"
            bad.write_text("#!/usr/bin/env bash\nif [ 1 = 1 ];then\necho hi\nfi\n", encoding="utf-8")
            good = pathlib.Path(td) / "good.sh"
            good.write_text("#!/usr/bin/env bash\nif [ 1 = 1 ]; then\n\techo hi\nfi\n", encoding="utf-8")
            rb = subprocess.run(["shfmt", "--diff", str(bad)], capture_output=True, text=True)
            rg = subprocess.run(["shfmt", "--diff", str(good)], capture_output=True, text=True)
            report(
                (rb.returncode != 0 or rb.stdout != "") and rg.returncode == 0 and rg.stdout == "",
                "RED/GREEN: shfmt --diff catches unformatted shell and accepts formatted shell",
                f"RED/GREEN: shfmt self-check failed (bad rc={rb.returncode}, good rc={rg.returncode})",
            )
    else:
        missing_tool("shfmt")

tracked_all = git_files()
repo_hits = check_attribution([(rel, root / rel) for rel in tracked_all])
report(
    not repo_hits,
    f"no banned AI attribution markers across {len(tracked_all)} tracked files",
    "banned AI attribution found:\n" + "\n".join(repo_hits),
)

with tempfile.TemporaryDirectory() as td:
    tmp = pathlib.Path(td)
    b1, b2, b3, clean = (
        tmp / "coauthor.md",
        tmp / "gen.md",
        tmp / "cursor.md",
        tmp / "clean.md",
    )
    b1.write_text("Summary\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n", encoding="utf-8")
    b2.write_text("Generated with [Claude Code](https://example.invalid)\n", encoding="utf-8")
    b3.write_text("Summary\n\nCo-Authored-By: Cursor Agent <cursoragent@cursor.com>\n", encoding="utf-8")
    clean.write_text("Technical note with zero attribution trailers.\n", encoding="utf-8")
    red_hits = check_attribution([("coauthor.md", b1), ("gen.md", b2), ("cursor.md", b3)])
    green_hits = check_attribution([("clean.md", clean)])
    report(
        len(red_hits) == 3 and green_hits == [],
        "RED/GREEN: AI attribution checker catches banned markers (Claude, Generated-with, Cursor) and accepts clean files",
        f"RED/GREEN: AI attribution self-check failed (red={red_hits}, green={green_hits})",
    )

# Build output must not be tracked: bytecode caches are recreated by every test run.
tracked_bytecode = [
    f for f in subprocess.run(["git", "ls-files"], capture_output=True, text=True, check=True).stdout.splitlines()
    if f.endswith(".pyc") or "/__pycache__/" in f
]
report(
    tracked_bytecode == [],
    "no Python bytecode cache is tracked",
    "tracked bytecode:\n" + "\n".join(tracked_bytecode),
)

print(f"\nshell-hygiene: {passed} passed, {failed} failed, {skipped} skipped")
sys.exit(0 if failed == 0 else 1)
EOF
