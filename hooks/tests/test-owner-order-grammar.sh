#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-owner-order-grammar.sh - the owner-order grammar is ASCII only.
#
# The mint hook and the Go parser that eshu runs must agree on every line. Python's
# defaults differ from Go's: str.lstrip() strips NBSP, U+3000, U+2003, U+001C and U+0085,
# re.IGNORECASE folds U+017F to `s`, and str.lower() turns U+0130 into two characters.
# The grammar therefore strips exactly " \t\v\f", folds case for ASCII only, and scans
# for negations with an ASCII-only lower. hooks/tests/testdata/owner-order-grammar.tsv
# holds the case table: `line<TAB>mints yes|no`, one row per line, split at the LAST tab
# (a line may begin with a tab), raw UTF-8, first row is the header. Eshu copies that
# file and runs its Go parser over the same rows.
#
# The test also checks that `ps` runs with TZ=UTC and LC_ALL=C, so the start time bound
# into a token does not depend on the time zone of the process that reads it.
set -uo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0
ok() {
	PASS=$((PASS + 1))
	printf 'ok   %s\n' "$1"
}
no() {
	FAIL=$((FAIL + 1))
	printf 'FAIL %s\n' "$1" >&2
}

MINT="${KIT}/hooks/lib/owner-order-mint.py"
TSV="${KIT}/hooks/tests/testdata/owner-order-grammar.tsv"

# --- the case table ---------------------------------------------------------------------------
out="$(
	python3 -I - "${MINT}" "${TSV}" <<'PYEOF'
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("mint", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
rows = open(sys.argv[2], encoding="utf-8", newline="").read().split("\n")
assert rows[0] == "line\tmints", rows[0]
n = bad = 0
for row in rows[1:]:
    if not row:
        continue
    line, want = row.rsplit("\t", 1)
    assert want in ("yes", "no"), row
    got = "yes" if mod.find_order_line(line) is not None else "no"
    n += 1
    if got != want:
        bad += 1
        print("MISMATCH %r want %s got %s" % (line, want, got))
print("rows=%d mismatches=%d" % (n, bad))
sys.exit(1 if bad else 0)
PYEOF
)"
rc=$?
printf '%s\n' "${out}" | sed 's/^/     /'
[ "${rc}" -eq 0 ] && ok "every row of owner-order-grammar.tsv mints as listed" || no "owner-order-grammar.tsv rows disagree with the grammar"

# The same table as one multi-line prompt, through find_order_line() directly (not the hook's
# main()): a prompt of only no-rows finds nothing, and one yes-row is enough. Rows that hold
# a CR or U+2028 are left out of the joined prompt, since a line break inside a row would
# change how the prompt splits.
python3 -I - "${MINT}" "${TSV}" <<'PYEOF' && ok "a prompt of only no-rows finds no order line; one yes-row finds it" || no "prompt-level check of the case table"
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("mint", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
rows = [r.rsplit("\t", 1) for r in open(sys.argv[2], encoding="utf-8", newline="").read().split("\n")[1:] if r]
nos = [l for l, w in rows if w == "no" and "\r" not in l and " " not in l]
assert mod.find_order_line("\n".join(nos)) is None
assert mod.find_order_line("\n".join(nos + ["push it"])) == "push it"
# the wrapper veto folds the same way: a wrapped line never mints
assert mod.find_order_line("<system-reminder>\npush it") is None
assert mod.find_order_line("<SYSTEM-REMINDER>\npush it") is None
assert mod.find_order_line("<İnternal>\npush it") == "push it"
PYEOF

# --- ps runs with TZ=UTC and LC_ALL=C -----------------------------------------------------------
STUB="${WORK}/stub"
mkdir -p "${STUB}"
cat >"${STUB}/ps" <<PSEOF
#!/usr/bin/env bash
printf 'TZ=%s LC_ALL=%s\n' "\${TZ-unset}" "\${LC_ALL-unset}" >"${WORK}/ps-env"
printf '    1 bash\n'
PSEOF
chmod +x "${STUB}/ps"
TZ="America/New_York" LC_ALL="en_US.UTF-8" PATH="${STUB}:${PATH}" python3 -I - "${MINT}" <<'PYEOF'
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("mint", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
mod.run_ps(["-o", "lstart=", "-p", "1"])
PYEOF
[ "$(cat "${WORK}/ps-env" 2>/dev/null)" = "TZ=UTC LC_ALL=C" ] && ok "ps runs with TZ=UTC and LC_ALL=C whatever the caller's environment holds" || no "ps environment is '$(cat "${WORK}/ps-env" 2>/dev/null)', want TZ=UTC LC_ALL=C"

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
