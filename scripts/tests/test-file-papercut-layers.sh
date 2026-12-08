#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Layer triage for papercuts (issue #195): file-papercut.sh --target-layer
# persistence plus from-papercut structural filtering. Runs fully offline
# with --dry-run and temp snapshot files.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLI="${KIT_DIR}/scripts/file-papercut.sh"
REPLAY="${KIT_DIR}/scripts/replay-eval.sh"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
export XDG_DATA_HOME="${work}/xdg" HOME="${work}/home" TMPDIR="${work}/tmp"
mkdir -p "${XDG_DATA_HOME}" "${HOME}" "${TMPDIR}"

passed=0
failed=0
ok() {
	printf 'ok - %s\n' "$1"
	passed=$((passed + 1))
}
no() {
	printf 'not ok - %s\n' "$1"
	failed=$((failed + 1))
}

# 1. --target-layer L3 is persisted in the filed body.
layer_out="$(bash "${CLI}" file \
	--skill "debrief" \
	--title "gap table off by one" \
	--tried "Ran aggregate on zero sessions." \
	--expected "Empty valid report." \
	--happened "Exited 1 on missing field." \
	--fix "Default optional field to 0." \
	--repo "eshu-hq/eshu-agent-kit" \
	--target-layer L3 \
	--dry-run --no-dedupe 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s' "${layer_out}" | grep -q '^target_layer: L3$'; then
	ok "--target-layer L3 is persisted as target_layer: L3"
else
	no "--target-layer L3 is persisted as target_layer: L3 (rc=${rc}: ${layer_out})"
fi

# 2. L1-L6 selection prints push-down guidance toward structural /correct fixes.
if printf '%s' "${layer_out}" | grep -qi 'push-down'; then
	ok "L3 selection prints push-down guidance"
else
	no "L3 selection prints push-down guidance (${layer_out})"
fi

# 2b. L6 selection persists target_layer: L6 and prints push-down guidance:
# L6 is structural (fix the gate/script/feedback surface in-repo), not an eval draft.
l6_out="$(bash "${CLI}" file \
	--skill "debrief" \
	--title "slow local hint" \
	--tried "Ran check." --expected "Fast hint." \
	--happened "Hint took minutes." --fix "Cache the hint." \
	--repo "eshu-hq/eshu-agent-kit" \
	--target-layer L6 \
	--dry-run --no-dedupe 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s' "${l6_out}" | grep -q '^target_layer: L6$' &&
	printf '%s' "${l6_out}" | grep -qi 'push-down'; then
	ok "L6 selection persists target_layer: L6 with push-down guidance"
else
	no "L6 selection persists target_layer: L6 with push-down guidance (rc=${rc}: ${l6_out})"
fi
if printf '%s' "${l6_out}" | grep -qi 'in-repo'; then
	ok "L6 guidance directs the fix in-repo instead of an eval draft"
else
	no "L6 guidance directs the fix in-repo instead of an eval draft (${l6_out})"
fi

# 3. Lowercase layer input normalizes to uppercase.
lower_out="$(bash "${CLI}" file \
	--skill "debrief" \
	--title "gap table off by one" \
	--tried "Ran aggregate." --expected "Empty report." \
	--happened "Exited 1." --fix "Default field." \
	--repo "eshu-hq/eshu-agent-kit" \
	--target-layer l2 \
	--dry-run --no-dedupe 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s' "${lower_out}" | grep -q '^target_layer: L2$'; then
	ok "lowercase --target-layer l2 normalizes to L2"
else
	no "lowercase --target-layer l2 normalizes to L2 (rc=${rc}: ${lower_out})"
fi

# 4. Omitted --target-layer records unclassified and requires classification.
def_out="$(bash "${CLI}" file \
	--skill "debrief" \
	--title "gap table off by one" \
	--tried "Ran aggregate." --expected "Empty report." \
	--happened "Exited 1." --fix "Default field." \
	--repo "eshu-hq/eshu-agent-kit" \
	--dry-run --no-dedupe 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s' "${def_out}" | grep -q '^target_layer: unclassified$' &&
	printf '%s' "${def_out}" | grep -qi 'classif'; then
	ok "omitted --target-layer records unclassified and asks for classification"
else
	no "omitted --target-layer records unclassified and asks for classification (rc=${rc}: ${def_out})"
fi

# 5. Invalid layers fail fast with exit 2.
if bash "${CLI}" file --skill debrief --tried a --expected b --happened c --fix d \
	--target-layer L9 --dry-run --no-dedupe >/dev/null 2>&1; then
	no "--target-layer L9 is rejected"
else
	rc=$?
	if [ "${rc}" -eq 2 ]; then
		ok "--target-layer L9 is rejected with exit 2"
	else
		no "--target-layer L9 is rejected with exit 2 (rc=${rc})"
	fi
fi

# 6. L7 selection prints no push-down guidance (evals are the right home).
l7_out="$(bash "${CLI}" file \
	--skill "debrief" \
	--title "ambiguous owner wording" \
	--tried "Read the guide." --expected "Clear owner." \
	--happened "Two owners plausible." --fix "Clarify wording." \
	--repo "eshu-hq/eshu-agent-kit" \
	--target-layer L7 \
	--dry-run --no-dedupe 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s' "${l7_out}" | grep -q '^target_layer: L7$' &&
	! printf '%s' "${l7_out}" | grep -qi 'push-down'; then
	ok "L7 records target_layer without push-down guidance"
else
	no "L7 records target_layer without push-down guidance (rc=${rc}: ${l7_out})"
fi

# 7. from-papercut filters L1-L6 (plus unclassified) by default with a
# summary, drafting only L7 eval candidates.
cat >"${work}/layered.json" <<'EOF'
[
  {
    "number": 301,
    "title": "[papercut] debrief: off-by-one bucket",
    "state": "OPEN",
    "body": "skill: debrief\ntarget_layer: L2\n\n## Tried\nRan aggregate.\n\n## Expected\nExact bucket.\n\n## Happened\nOff by one.\n\n## Smallest fix\nFix the bucket boundary in code."
  },
  {
    "number": 302,
    "title": "[papercut] debrief: flaky sim seed",
    "state": "OPEN",
    "body": "skill: debrief\ntarget_layer: L5\n\n## Tried\nRan sim.\n\n## Expected\nDeterministic replay.\n\n## Happened\nSeed drifted.\n\n## Smallest fix\nPin the sim seed."
  },
  {
    "number": 303,
    "title": "[papercut] debrief: slow local hint",
    "state": "OPEN",
    "body": "skill: debrief\ntarget_layer: L6\n\n## Tried\nRan check.\n\n## Expected\nFast hint.\n\n## Happened\nHint took minutes.\n\n## Smallest fix\nCache the hint."
  },
  {
    "number": 304,
    "title": "[papercut] debrief: ambiguous owner wording",
    "state": "OPEN",
    "body": "skill: debrief\ntarget_layer: L7\n\n## Tried\nRead the guide.\n\n## Expected\nOne clear owner.\n\n## Happened\nTwo owners plausible.\n\n## Smallest fix\nClarify the wording."
  },
  {
    "number": 305,
    "title": "[papercut] debrief: untriaged friction",
    "state": "OPEN",
    "body": "skill: debrief\n\n## Tried\nRan aggregate.\n\n## Expected\nClean run.\n\n## Happened\nConfusing error.\n\n## Smallest fix\nUnknown layer."
  }
]
EOF

filt_out="$(bash "${REPLAY}" from-papercut --papercuts "${work}/layered.json" \
	--mode ablation --out "${work}/pc-l7-only.json" 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && python3 - "${work}/pc-l7-only.json" <<'PYEOF'; then
import json, sys
drafts = json.load(open(sys.argv[1]))
assert len(drafts) == 1, drafts
assert drafts[0]["source_issue"] == 304, drafts
PYEOF
	ok "from-papercut defaults to L7-only drafts"
else
	no "from-papercut defaults to L7-only drafts (rc=${rc}: ${filt_out})"
fi

if printf '%s' "${filt_out}" | grep -qi 'structural'; then
	ok "from-papercut prints a structural push-down summary"
else
	no "from-papercut prints a structural push-down summary (${filt_out})"
fi

# 7b. The skip summary names L1-L6+unclassified as skipped and L7-only drafts unchanged.
if printf '%s' "${filt_out}" | grep -q 'L1-L6+unclassified' &&
	printf '%s' "${filt_out}" | grep -q 'L7-only drafts unchanged'; then
	ok "from-papercut skip summary names L1-L6+unclassified skipped, L7-only drafts unchanged"
else
	no "from-papercut skip summary names L1-L6+unclassified skipped, L7-only drafts unchanged (${filt_out})"
fi
if printf '%s' "${filt_out}" | grep -q 'L6=1' &&
	printf '%s' "${filt_out}" | grep -q 'unclassified=1'; then
	ok "from-papercut skip summary counts the skipped L6 and unclassified papercuts"
else
	no "from-papercut skip summary counts the skipped L6 and unclassified papercuts (${filt_out})"
fi

# 8. --include-structural drafts every layer including unclassified.
struct_out="$(bash "${REPLAY}" from-papercut --papercuts "${work}/layered.json" \
	--mode ablation --include-structural --out "${work}/pc-all.json" 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && python3 - "${work}/pc-all.json" <<'PYEOF'; then
import json, sys
drafts = json.load(open(sys.argv[1]))
assert len(drafts) == 5, drafts
assert sorted(d["source_issue"] for d in drafts) == [301, 302, 303, 304, 305], drafts
PYEOF
	ok "--include-structural drafts all layers"
else
	no "--include-structural drafts all layers (rc=${rc}: ${struct_out})"
fi

# 9. Trigger mode follows the same default: L7 only unless --include-structural.
trig_out="$(bash "${REPLAY}" from-papercut --papercuts "${work}/layered.json" \
	--mode trigger --out "${work}/pc-trig-l7.json" 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && python3 - "${work}/pc-trig-l7.json" <<'PYEOF'; then
import json, sys
trig = json.load(open(sys.argv[1]))
assert trig["version"] == 1 and len(trig["cases"]) == 1, trig
assert "304" in trig["cases"][0]["id"], trig
PYEOF
	ok "trigger mode defaults to L7-only drafts"
else
	no "trigger mode defaults to L7-only drafts (rc=${rc}: ${trig_out})"
fi

# 10. --skill/--issue selection applies before the L7-only skip count:
# a 2-item snapshot (L2 skill=debrief + L7 skill=other) run with --skill other
# must not report the L2 item as skipped; the unfiltered run still counts it.
cat >"${work}/sel-skill.json" <<'EOF'
[
  {
    "number": 401,
    "title": "[papercut] debrief: l2 boundary",
    "state": "OPEN",
    "body": "skill: debrief\ntarget_layer: L2\n\n## Tried\nRan aggregate.\n\n## Expected\nExact bucket.\n\n## Happened\nOff by one.\n\n## Smallest fix\nFix the bucket boundary in code."
  },
  {
    "number": 402,
    "title": "[papercut] other: ambiguous wording",
    "state": "OPEN",
    "body": "skill: other\ntarget_layer: L7\n\n## Tried\nRead the guide.\n\n## Expected\nOne clear owner.\n\n## Happened\nTwo owners plausible.\n\n## Smallest fix\nClarify the wording."
  }
]
EOF

sel_out="$(bash "${REPLAY}" from-papercut --papercuts "${work}/sel-skill.json" \
	--skill other --mode ablation --out "${work}/pc-sel.json" 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && python3 - "${work}/pc-sel.json" <<'PYEOF'; then
import json, sys
drafts = json.load(open(sys.argv[1]))
assert len(drafts) == 1, drafts
assert drafts[0]["source_issue"] == 402, drafts
PYEOF
	ok "--skill other drafts only the selected L7 papercut"
else
	no "--skill other drafts only the selected L7 papercut (rc=${rc}: ${sel_out})"
fi

if ! printf '%s' "${sel_out}" | grep -qi 'skipped'; then
	ok "--skill other does not report the unselected L2 item as skipped"
else
	no "--skill other does not report the unselected L2 item as skipped (${sel_out})"
fi

unsel_out="$(bash "${REPLAY}" from-papercut --papercuts "${work}/sel-skill.json" \
	--mode ablation --out "${work}/pc-unsel.json" 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s' "${unsel_out}" | grep -q 'L2=1'; then
	ok "unfiltered run still counts the L2 papercut as skipped"
else
	no "unfiltered run still counts the L2 papercut as skipped (rc=${rc}: ${unsel_out})"
fi

# 10b. --issue selection also applies before the L7-only skip count: --issue 401
# explicitly selects the structural L2 item, so it is still counted as skipped.
iss401_out="$(bash "${REPLAY}" from-papercut --papercuts "${work}/sel-skill.json" \
	--issue 401 --mode ablation --out "${work}/pc-iss401.json" 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && python3 - "${work}/pc-iss401.json" <<'PYEOF'; then
import json, sys
drafts = json.load(open(sys.argv[1]))
assert len(drafts) == 0, drafts
PYEOF
	ok "--issue 401 drafts nothing for the explicitly selected L2 papercut"
else
	no "--issue 401 drafts nothing for the explicitly selected L2 papercut (rc=${rc}: ${iss401_out})"
fi

if [ "${rc}" -eq 0 ] && printf '%s' "${iss401_out}" | grep -q 'L2=1'; then
	ok "--issue 401 still counts the explicitly selected L2 item as skipped"
else
	no "--issue 401 still counts the explicitly selected L2 item as skipped (rc=${rc}: ${iss401_out})"
fi

# 10c. --issue 402 selects the L7 item and drafts it without skip noise.
iss402_out="$(bash "${REPLAY}" from-papercut --papercuts "${work}/sel-skill.json" \
	--issue 402 --mode ablation --out "${work}/pc-iss402.json" 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] && python3 - "${work}/pc-iss402.json" <<'PYEOF'; then
import json, sys
drafts = json.load(open(sys.argv[1]))
assert len(drafts) == 1, drafts
assert drafts[0]["source_issue"] == 402, drafts
PYEOF
	ok "--issue 402 drafts the selected L7 papercut"
else
	no "--issue 402 drafts the selected L7 papercut (rc=${rc}: ${iss402_out})"
fi

if ! printf '%s' "${iss402_out}" | grep -qi 'skipped'; then
	ok "--issue 402 drafts without skip noise"
else
	no "--issue 402 drafts without skip noise (${iss402_out})"
fi

printf '\nfile-papercut-layers: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
