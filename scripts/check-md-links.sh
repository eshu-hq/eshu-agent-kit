#!/usr/bin/env bash
# scripts/check-md-links.sh
#
# Fail when a relative Markdown link in this repo points at nothing, or when
# tracked skills/ or docs/ markdown files carry hardcoded `.md:<line>`
# line-number citations (rules/docs.md: "Cite sections by heading, not line
# number"). Covers every tracked *.md file. External http(s) links are lychee's
# job in CI; this script owns relative-path resolution and line-citation checks.
#
# Usage: bash scripts/check-md-links.sh [ROOT_DIR]
# Exit 0 when every check passes, 1 with reasons otherwise.
#
# Testdata fixtures are excluded: they carry intentionally invalid content
# (same precedent as layer-lint.sh). Fragments (#...) are ignored.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="${1:-${KIT_DIR}}"

python3 - "${ROOT_DIR}" <<'EOF'
import pathlib
import re
import subprocess
import sys

root = pathlib.Path(sys.argv[1])
tracked = set(
    subprocess.run(
        ["git", "-C", str(root), "ls-files", "*.md"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.splitlines()
)

dangling = []
line_cites = []
url_re = re.compile(r"https?://\S+")
line_cite_re = re.compile(r"[\w./-]+\.md:\d+")

for rel in sorted(tracked):
    md = root / rel
    if "/testdata/" in rel or rel.startswith("testdata/"):
        continue
    try:
        text = md.read_text(encoding="utf-8", errors="replace")
    except OSError:
        continue
    for m in re.finditer(r"\]\(([^)]+?\.md)(?:#[^)]*)?\)", text):
        t = m.group(1)
        if t.startswith(("http://", "https://")):
            continue
        if not (md.parent / t).exists():
            dangling.append(f"{rel}:{t}")
    if rel.startswith(("skills/", "docs/")):
        for lineno, line in enumerate(text.splitlines(), 1):
            stripped = url_re.sub("", line)
            for m in line_cite_re.finditer(stripped):
                line_cites.append(f"{rel}:{lineno}:{m.group(0)}")

failed = False
if dangling:
    print("FAIL md-links: dangling relative links:\n" + "\n".join(dangling), file=sys.stderr)
    failed = True
if line_cites:
    print(
        "FAIL md-links: hardcoded .md:<line> citations in skills/ or docs/ (cite by heading instead):\n"
        + "\n".join(line_cites),
        file=sys.stderr,
    )
    failed = True
if failed:
    sys.exit(1)

print("md-links: every relative .md link resolves and no .md:<line> citations found")
EOF
