#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Enforces CONTRIBUTING.md suite registration:
#   - Every scripts/tests/test-*.sh and hooks/tests/test-*.sh (excluding declared
#     sourced helpers) MUST appear in scripts/run-tests.sh.
#   - Every suite listed in scripts/run-tests.sh MUST exist on disk.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "${KIT_DIR}" <<'EOF'
import pathlib
import re
import sys
import tempfile

root = pathlib.Path(sys.argv[1])

# Declared sourced helpers (not standalone suites; sourced by parent suites).
SOURCED_HELPERS = {
    "hooks/tests/test-goal-continue-hook-cases.sh",
    "hooks/tests/test-goal-continue-hook-budget-cases.sh",
    "hooks/tests/test-goal-targets-sidecar-cases.sh",
}

passed = 0
failed = 0


def ok(msg: str) -> None:
    global passed
    print(f"ok - {msg}")
    passed += 1


def no(msg: str) -> None:
    global failed
    print(f"not ok - {msg}")
    failed += 1


def check_repo(
    repo_root: pathlib.Path,
    sourced_helpers: set[str] | None = None,
) -> tuple[list[str], list[str]]:
    helpers = SOURCED_HELPERS if sourced_helpers is None else sourced_helpers
    passes: list[str] = []
    failures: list[str] = []

    runner = repo_root / "scripts" / "run-tests.sh"
    if not runner.is_file():
        failures.append("missing scripts/run-tests.sh")
        return passes, failures

    text = runner.read_text(encoding="utf-8")
    m = re.search(r"(?ms)^suites=\(\n(.*?)\n\)", text)
    if not m:
        failures.append("could not locate suites=(...) array in scripts/run-tests.sh")
        return passes, failures

    listed = []
    for raw in m.group(1).splitlines():
        entry = raw.strip()
        if not entry or entry.startswith("#"):
            continue
        listed.append(entry)

    listed_set = set(listed)

    # 1. Every suite listed in scripts/run-tests.sh exists on disk and is unique.
    missing = [s for s in listed if not (repo_root / s).is_file()]
    if missing:
        for s in missing:
            failures.append(f"listed suite exists on disk: {s}")
    else:
        passes.append(f"all {len(listed)} listed suites in scripts/run-tests.sh exist on disk")

    dups = sorted({s for s in listed if listed.count(s) > 1})
    if dups:
        for s in dups:
            failures.append(f"duplicate entry in scripts/run-tests.sh: {s}")
    else:
        passes.append("no duplicate entries in scripts/run-tests.sh")

    # 2. Declared sourced helpers actually exist and are not listed as standalone suites.
    for helper in sorted(helpers):
        hp = repo_root / helper
        if not hp.is_file():
            failures.append(f"declared sourced helper exists on disk: {helper}")
        elif helper in listed_set:
            failures.append(f"declared sourced helper is not listed as standalone suite: {helper}")
        else:
            passes.append(f"declared sourced helper accounted for: {helper}")

    # 3. Every scripts/tests/test-*.sh and hooks/tests/test-*.sh (except helpers) is registered.
    on_disk = []
    for rel_dir in ("scripts/tests", "hooks/tests"):
        for p in sorted((repo_root / rel_dir).glob("test-*.sh")):
            rel = p.relative_to(repo_root).as_posix()
            if rel in helpers:
                continue
            on_disk.append(rel)

    if len(on_disk) == 0:
        failures.append("no standalone test suites discovered under scripts/tests or hooks/tests")
    else:
        unregistered = [s for s in on_disk if s not in listed_set]
        if unregistered:
            for s in unregistered:
                failures.append(f"standalone test suite registered in scripts/run-tests.sh: {s}")
        else:
            passes.append(
                f"all {len(on_disk)} standalone suites under scripts/tests and hooks/tests are registered"
            )

    return passes, failures


# Real repository check.
repo_passes, repo_failures = check_repo(root)
for msg in repo_passes:
    ok(msg)
for msg in repo_failures:
    no(msg)

# Hermetic RED/GREEN self-tests against temporary trees.
with tempfile.TemporaryDirectory() as td:
    tmp = pathlib.Path(td)

    # RED (a): unregistered scripts/tests/test-orphan.sh must fail.
    r_orphan = tmp / "orphan"
    (r_orphan / "scripts" / "tests").mkdir(parents=True)
    (r_orphan / "scripts" / "run-tests.sh").write_text(
        "#!/usr/bin/env bash\nsuites=(\n  scripts/tests/test-known.sh\n)\n",
        encoding="utf-8",
    )
    (r_orphan / "scripts" / "tests" / "test-known.sh").write_text("#!/usr/bin/env bash\n", encoding="utf-8")
    (r_orphan / "scripts" / "tests" / "test-orphan.sh").write_text("#!/usr/bin/env bash\n", encoding="utf-8")
    _, orphan_failures = check_repo(r_orphan, set())
    if any("scripts/tests/test-orphan.sh" in f for f in orphan_failures):
        ok("RED: unregistered scripts/tests/test-orphan.sh fails")
    else:
        no(f"RED: expected unregistered test-orphan.sh failure, got {orphan_failures}")

    # RED (b): zero suites on disk must fail loudly (never pass vacuously).
    r_empty = tmp / "empty"
    (r_empty / "scripts" / "tests").mkdir(parents=True)
    (r_empty / "hooks" / "tests").mkdir(parents=True)
    (r_empty / "scripts" / "run-tests.sh").write_text(
        "#!/usr/bin/env bash\nsuites=(\n\n)\n",
        encoding="utf-8",
    )
    _, empty_failures = check_repo(r_empty, set())
    if any("no standalone test suites discovered" in f for f in empty_failures):
        ok("RED: zero suites on disk fails loudly")
    else:
        no(f"RED: expected zero-suites failure, got {empty_failures}")

print(f"\nsuite-registration: {passed} passed, {failed} failed")
sys.exit(0 if failed == 0 else 1)
EOF
