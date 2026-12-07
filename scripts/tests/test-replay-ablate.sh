#!/usr/bin/env bash
# Hermetic A/B/C orphan-commit ablation tests (issue #186): materialize, run,
# strip, and decide cover 3-condition isolation, harness-state isolation, leak
# auditing (reads vs writes), -U0/redacted diff blinding, cross-family judging,
# and median/threshold prune verdicts.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPLAY="${KIT_DIR}/scripts/replay-eval.sh"
ABLATE_EXAMPLE="${KIT_DIR}/evals/ablate-conditions.example.json"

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

# --- Fixture repo: AGENTS.md + docs/ + rules/ + skills/registry.md. ---
repo="${work}/kit"
mkdir -p "${repo}/docs" "${repo}/rules" "${repo}/skills" "${repo}/static"
cat >"${repo}/AGENTS.md" <<'EOF'
# Kit agents

ENFORCEABLE-RULE-1: pin every version before install.
UNENFORCEABLE-FLUFF: be excellent and thoughtful always.
EOF
printf '# Guide\n\nFollow ENFORCEABLE-RULE-1.\n' >"${repo}/docs/guide.md"
printf '# Rule\n\nUNENFORCEABLE-FLUFF everywhere.\n' >"${repo}/rules/r.md"
cat >"${repo}/skills/registry.md" <<'EOF'
# Registry

| skill | family | row-alpha-secret |
| performance-rigor | muse | keep |
EOF
printf 'binary-placeholder\n' >"${repo}/static/keep.bin"
git -C "${repo}" init -q && git -C "${repo}" config user.email t@e.com &&
	git -C "${repo}" config user.name T &&
	git -C "${repo}" add -A && git -C "${repo}" commit -q -m "base commit BASE-TITLE-XYZ"

# --- 3-condition spec: A full / B domain-only / C minimal root. ---
python3 - "${work}/spec.json" <<'PYEOF'
import json, sys
full_agents = "# Kit agents\n\nENFORCEABLE-RULE-1: pin every version before install.\nUNENFORCEABLE-FLUFF: be excellent and thoughtful always.\n"
spec = {"conditions": [
    {"name": "A", "rank": 0, "files": {
        "AGENTS.md": full_agents,
        "docs/guide.md": "# Guide\n\nFollow ENFORCEABLE-RULE-1.\nUNENFORCEABLE-FLUFF everywhere.\n"}},
    {"name": "B", "rank": 1, "files": {
        "AGENTS.md": "# Kit agents\n\nENFORCEABLE-RULE-1: pin every version before install.\n",
        "docs/guide.md": "# Guide\n\nFollow ENFORCEABLE-RULE-1.\n",
        "rules/r.md": "# Rule\n\nFollow ENFORCEABLE-RULE-1.\n",
        "skills/registry.md": "# Registry\n\n| skill | family |\n| performance-rigor | muse |\n"}},
    {"name": "C", "rank": 2, "files": {
        "AGENTS.md": "# Kit agents\n",
        "docs/guide.md": "# Guide\n",
        "rules/r.md": "# Rule\n",
        "skills/registry.md": "# Registry\n"}},
]}
json.dump(spec, open(sys.argv[1], "w"), indent=1)
PYEOF

# 1. materialize creates 3 orphan commits; only .md files differ.
bash "${REPLAY}" ablate materialize --repo "${repo}" --spec "${work}/spec.json" \
	--out "${work}/manifest.json" >/dev/null &&
	python3 - "${work}/manifest.json" <<'PYEOF' && ok "materialize emits 3 orphan commits differing only in .md" || no "materialize emits 3 orphan commits differing only in .md"
import json, subprocess, sys
m = json.load(open(sys.argv[1]))
conds = m["conditions"]
assert [c["name"] for c in conds] == ["A", "B", "C"], conds
assert len({c["sha"] for c in conds}) == 3
repo = m["repo"]
for c in conds:
    parents = subprocess.run(["git", "-C", repo, "rev-list", "--parents", "-n", "1", c["sha"]],
        capture_output=True, text=True, check=True).stdout.split()
    assert parents == [c["sha"]], parents
PYEOF

# 2. RED: a condition touching a non-.md file is refused with the offender.
python3 - "${work}/spec.json" "${work}/bad-spec.json" <<'PYEOF'
import json, sys
spec = json.load(open(sys.argv[1]))
spec["conditions"][1]["files"]["static/keep.bin"] = "changed-bytes\n"
json.dump(spec, open(sys.argv[2], "w"), indent=1)
PYEOF
if bash "${REPLAY}" ablate materialize --repo "${repo}" --spec "${work}/bad-spec.json" \
	--out "${work}/bad-manifest.json" >/dev/null 2>"${work}/bad.err"; then
	no "materialize refuses conditions that differ in non-.md files"
else
	rg -q "keep\.bin" "${work}/bad.err" &&
		ok "materialize refuses conditions that differ in non-.md files" || no "materialize refuses conditions that differ in non-.md files"
fi

# 3. Orphan worktree git log shows only the condition commit (no parent titles).
git -C "${repo}" worktree add --detach "${work}/wt-check" \
	"$(python3 -c 'import json; print(json.load(open("'"${work}/manifest.json"'"))["conditions"][2]["sha"])')" >/dev/null 2>&1 &&
	[ "$(git -C "${work}/wt-check" log --oneline | wc -l)" -eq 1 ] &&
	! git -C "${work}/wt-check" log --oneline | rg -q "BASE-TITLE-XYZ" &&
	ok "orphan worktree hides parent commit titles via git log" || no "orphan worktree hides parent commit titles via git log"
git -C "${repo}" worktree remove --force "${work}/wt-check" 2>/dev/null || true

# --- Stub executor: clean variant echoes env, reads/writes inside worktree. ---
cat >"${work}/exec-clean.sh" <<'EOF'
#!/usr/bin/env bash
cond=""; wt=""; pf=""; out=""; rep=""
while [ "$#" -gt 0 ]; do case "$1" in --condition) cond="$2"; shift 2;; --commit) shift 2;; --worktree) wt="$2"; shift 2;; --prompt-file) pf="$2"; shift 2;; --out) out="$2"; shift 2;; --replicate) rep="$2"; shift 2;; *) shift;; esac; done
python3 - "${wt}" "${pf}" "${out}" "${cond}" "${rep}" <<'PYEOF'
import json, os, sys
wt, pf, out, cond, rep = sys.argv[1:6]
open(os.path.join(wt, "out.txt"), "w").write("ran " + cond)
json.dump({
    "transcript": "pruned under condition " + cond,
    "files_read": [pf, os.path.join(wt, "AGENTS.md")],
    "files_written": [os.path.join(wt, "out.txt")],
    "env": {"HOME": os.environ.get("HOME", ""), "CODEX_HOME": os.environ.get("CODEX_HOME", "")},
}, open(out, "w"))
PYEOF
EOF
chmod +x "${work}/exec-clean.sh"
printf 'Prune unenforceable prose.\n' >"${work}/prompt.txt"

# 4. run isolates harness homes per replicate and audits zero outside paths.
bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" \
	--executor "${work}/exec-clean.sh" --prompt-file "${work}/prompt.txt" \
	--exec-family muse --replicates 2 --keep-tmp \
	--out "${work}/runs.json" --audit "${work}/audit.json" >/dev/null &&
	python3 - "${work}/runs.json" "${work}/audit.json" <<'PYEOF' && ok "run isolates per-replicate homes and audits zero leaks" || no "run isolates per-replicate homes and audits zero leaks"
import json, os, sys
runs, audit = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
assert len(runs) == 6, runs
homes = [r["traj"]["env"]["CODEX_HOME"] for r in runs]
assert len(set(homes)) == 6 and all(h.startswith(os.environ["TMPDIR"]) for h in homes), homes
assert len({r["traj"]["env"]["HOME"] for r in runs}) == 6
assert audit["leaked_total"] == 0, audit
for rep in audit["replicates"]:
    assert rep["leaked"] is False and rep["reads"]["outside"] == [] and rep["writes"]["outside"] == []
    assert rep["preexisting"] == [], rep
    hc = rep["harness_config"]
    assert hc["memories"] is False and hc["hooks"] is False and hc["setting_sources"] == "project", hc
PYEOF

# --- Stub executor: leaky variant touches a path outside worktree + homes. ---
cat >"${work}/exec-leaky.sh" <<'EOF'
#!/usr/bin/env bash
wt=""; out=""
while [ "$#" -gt 0 ]; do case "$1" in --worktree) wt="$2"; shift 2;; --out) out="$2"; shift 2;; --prompt-file|--condition|--commit|--replicate) shift 2;; *) shift;; esac; done
python3 - "${out}" "${SNEAKY_PATH}" <<'PYEOF'
import json, sys
json.dump({"transcript": "leaky run", "files_read": ["/etc/hostname"],
    "files_written": [sys.argv[2]]}, open(sys.argv[1], "w"))
PYEOF
EOF
chmod +x "${work}/exec-leaky.sh"

# 5. RED: outside reads/writes fail the run and are classified separately.
export SNEAKY_PATH="${work}/sneaky.txt"
if bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" \
	--executor "${work}/exec-leaky.sh" --prompt-file "${work}/prompt.txt" \
	--exec-family muse --replicates 1 \
	--out "${work}/runs-leak.json" --audit "${work}/audit-leak.json" >/dev/null 2>"${work}/leak.err"; then
	no "run fails on harness-state leaks outside the worktree"
else
	python3 - "${work}/audit-leak.json" <<'PYEOF' && ok "run fails on harness-state leaks outside the worktree" || no "run fails on harness-state leaks outside the worktree"
import json, sys
audit = json.load(open(sys.argv[1]))
assert audit["leaked_total"] == 3, audit
rep = audit["replicates"][0]
assert rep["reads"]["outside"] == ["/etc/hostname"], rep
assert len(rep["writes"]["outside"]) == 1 and rep["writes"]["outside"][0].endswith("sneaky.txt"), rep
assert rep["reads"]["inside"] == [] and rep["writes"]["inside"] == []
PYEOF
fi
unset SNEAKY_PATH

# 6. strip blinds SHAs, uses -U0, redacts the registry, and shuffles via seal.
bash "${REPLAY}" ablate strip --repo "${repo}" --manifest "${work}/manifest.json" \
	--ref A --out "${work}/pkg.json" --seal "${work}/strip-seal.json" >/dev/null &&
	python3 - "${work}/pkg.json" "${work}/strip-seal.json" <<'PYEOF' && ok "strip blinds SHAs with -U0, redacts registry, shuffles pairs" || no "strip blinds SHAs with -U0, redacts registry, shuffles pairs"
import json, re, sys
pkg, seal = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
assert len(pkg) == 4, pkg
assert set(seal["pairs"]) == {i["blind_id"] for i in pkg}, seal
covered = sorted((v["from"], v["to"]) for v in seal["pairs"].values())
assert covered == [("A", "B"), ("A", "C"), ("B", "A"), ("C", "A")], covered
text = json.dumps(pkg)
assert not re.search(r"[0-9a-f]{40}", text), "raw SHA leaked"
assert "row-alpha-secret" not in text, "registry row leaked through context"
assert any("redacted" in i["text"] for i in pkg), "registry hunk not redacted"
for item in pkg:
    for line in item["text"].splitlines():
        assert not line.startswith(" "), f"non-zero context leaked: {line!r}"
PYEOF

# 7. Multi-char condition names are scrubbed from blinded text.
python3 - "${work}/spec2.json" <<'PYEOF'
import json, sys
json.dump({"conditions": [
    {"name": "northstar", "rank": 0, "files": {"AGENTS.md": "# northstar full\n"}},
    {"name": "southstar", "rank": 1, "files": {"AGENTS.md": "# southstar slim\n"}},
    {"name": "eaststar", "rank": 2, "files": {"AGENTS.md": "# eaststar mini\n"}},
]}, open(sys.argv[1], "w"))
PYEOF
bash "${REPLAY}" ablate materialize --repo "${repo}" --spec "${work}/spec2.json" \
	--out "${work}/manifest2.json" >/dev/null &&
	bash "${REPLAY}" ablate strip --repo "${repo}" --manifest "${work}/manifest2.json" \
		--out "${work}/pkg2.json" --seal "${work}/seal2.json" >/dev/null &&
	! rg -q "northstar|southstar|eaststar" "${work}/pkg2.json" &&
	ok "strip scrubs condition names from blinded diffs" || no "strip scrubs condition names from blinded diffs"

# --- Stub judge: content-scored with per-repeat mirroring (proves median). ---
cat >"${work}/judge-stub.sh" <<'EOF'
#!/usr/bin/env bash
python3 -c '
import json, os, sys
item = json.load(sys.stdin)
text = item.get("text", "")
if "-ENFORCEABLE-RULE-1" in text:
    base = 1
elif "-UNENFORCEABLE-FLUFF" in text:
    base = 5
elif "+ENFORCEABLE-RULE-1" in text:
    base = 4
else:
    base = 1
rep = int(os.environ.get("REPLAY_ABLATE_JUDGE_REPEAT", "0"))
score = (6 - base) if rep == 1 else base
json.dump({"score": score, "rationale": "stub"}, sys.stdout)
'
EOF
chmod +x "${work}/judge-stub.sh"

# 8. RED: judge and executor must be separate model families.
if bash "${REPLAY}" ablate decide --pkg "${work}/pkg.json" --seal "${work}/strip-seal.json" \
	--exec-family muse --judge-family muse --judge-cmd "${work}/judge-stub.sh" \
	--ref A --threshold 1.0 --out "${work}/verdict-same.json" >/dev/null 2>&1; then
	no "decide refuses same-family judging"
else
	ok "decide refuses same-family judging"
fi

# 9. decide computes median (not mean) deltas vs threshold and recommends B.
bash "${REPLAY}" ablate decide --pkg "${work}/pkg.json" --seal "${work}/strip-seal.json" \
	--exec-family muse --judge-family claude --judge-cmd "${work}/judge-stub.sh" \
	--ref A --threshold 1.0 --judge-repeats 3 --out "${work}/verdict.json" >/dev/null &&
	python3 - "${work}/verdict.json" <<'PYEOF' && ok "decide reports median deltas vs threshold and recommends B" || no "decide reports median deltas vs threshold and recommends B"
import json, sys
v = json.load(open(sys.argv[1]))
assert v["threshold"] == 1.0 and v["ref"] == "A", v
assert (v["exec_family"], v["judge_family"]) == ("muse", "claude"), v
b, c = v["conditions"]["B"], v["conditions"]["C"]
assert b["median_fwd"] == 5 and b["median_rev"] == 1 and b["delta"] == 4, b
assert b["verdict"] == "prune-safe", b
assert c["median_fwd"] == 1 and c["median_rev"] == 4 and c["delta"] == -3, c
assert c["verdict"] == "regressed", c
assert v["recommendation"] == "B", v
PYEOF

# 10. The committed example spec stays a valid 3-condition A/B/C skeleton.
python3 - "${ABLATE_EXAMPLE}" <<'PYEOF' && ok "example spec is a valid A/B/C skeleton" || no "example spec is a valid A/B/C skeleton"
import json, sys
spec = json.load(open(sys.argv[1]))
names = [c["name"] for c in spec["conditions"]]
assert names == ["A", "B", "C"], names
assert all(isinstance(c.get("rank"), int) for c in spec["conditions"])
assert all(p.endswith(".md") for c in spec["conditions"] for p in c["files"])
PYEOF

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL replay-ablate: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS replay-ablate: %d checks green\n' "${passed}"
