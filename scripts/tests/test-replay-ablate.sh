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
# Full 40-hex SHAs, one per arm: the -U0 diffs carry them verbatim, so the
# blinding assertion below fails if FULL_SHA_RE stripping is ever removed.
sha_a = "0123456789abcdef0123456789abcdef01234567"
sha_b = "fedcba9876543210fedcba9876543210fedcba98"
sha_c = "a" * 40
assert len(sha_a) == len(sha_b) == len(sha_c) == 40, (sha_a, sha_b, sha_c)
spec = {"conditions": [
    {"name": "A", "rank": 0, "files": {
        "AGENTS.md": full_agents + "# condition A\n",
        "docs/guide.md": "# Guide\n\nFollow ENFORCEABLE-RULE-1.\nUNENFORCEABLE-FLUFF everywhere.\n",
        "docs/pinned.md": "# Pinned\n\nSee commit %s landed.\n" % sha_a}},
    {"name": "B", "rank": 1, "files": {
        "AGENTS.md": "# Kit agents\n\nENFORCEABLE-RULE-1: pin every version before install.\n# condition B\n",
        "docs/guide.md": "# Guide\n\nFollow ENFORCEABLE-RULE-1.\n",
        "rules/r.md": "# Rule\n\nFollow ENFORCEABLE-RULE-1.\n",
        "skills/registry.md": "# Registry\n\n| skill | family |\n| performance-rigor | muse |\n",
        "docs/pinned.md": "# Pinned\n\nSee commit %s landed.\n" % sha_b}},
    {"name": "C", "rank": 2, "files": {
        "AGENTS.md": "# Kit agents\n# condition C\n",
        "docs/guide.md": "# Guide\n",
        "rules/r.md": "# Rule\n",
        "skills/registry.md": "# Registry\n",
        "docs/pinned.md": "# Pinned\n\nSee commit %s landed.\n" % sha_c}},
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
python3 -c 'import json,sys; spec=json.load(open(sys.argv[1])); spec["conditions"][1]["files"]["static/keep.bin"]="changed-bytes\n"; json.dump(spec, open(sys.argv[2], "w"), indent=1)' "${work}/spec.json" "${work}/bad-spec.json"
if bash "${REPLAY}" ablate materialize --repo "${repo}" --spec "${work}/bad-spec.json" \
	--out "${work}/bad-manifest.json" >/dev/null 2>"${work}/bad.err"; then
	no "materialize refuses conditions that differ in non-.md files"
else
	rg -q "keep\.bin" "${work}/bad.err" &&
		ok "materialize refuses conditions that differ in non-.md files" || no "materialize refuses conditions that differ in non-.md files"
fi

# --- Stub executor: clean variant echoes env, reads/writes inside worktree. ---
cat >"${work}/exec-clean.sh" <<'EOF'
#!/usr/bin/env bash
cond=""; wt=""; pf=""; out=""; rep=""
while [ "$#" -gt 0 ]; do case "$1" in --condition) cond="$2"; shift 2;; --commit) shift 2;; --worktree) wt="$2"; shift 2;; --prompt-file) pf="$2"; shift 2;; --out) out="$2"; shift 2;; --replicate) rep="$2"; shift 2;; *) shift;; esac; done
python3 - "${wt}" "${pf}" "${out}" "${cond}" "${rep}" <<'PYEOF'
import json, os, sys
wt, pf, out, cond, rep = sys.argv[1:6]
open(os.path.join(wt, "out.txt"), "w").write("ran " + cond)
env = {k: os.environ.get(k, "") for k in ("HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR", "TMPDIR")}
env["parent_canary"] = os.environ.get("REPLAY_ABLATE_PARENT_CANARY", "")
json.dump({"transcript": "pruned under condition " + cond, "files_read": [pf, os.path.join(wt, "AGENTS.md")], "files_written": [os.path.join(wt, "out.txt")], "env": env}, open(out, "w"))
PYEOF
EOF
chmod +x "${work}/exec-clean.sh"
printf 'Prune unenforceable prose.\n' >"${work}/prompt.txt"

# 3. RED (P1): each condition runs in a ref-scrubbed clone — escape attempts
# via sibling/base refs, branch listings, and unreachable SHAs all fail.
bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" \
	--executor "${work}/exec-clean.sh" --prompt-file "${work}/prompt.txt" \
	--exec-family muse --replicates 1 --keep-tmp \
	--out "${work}/runs-iso.json" --audit "${work}/audit-iso.json" >/dev/null &&
	python3 - "${work}/audit-iso.json" "${work}/manifest.json" <<'PYEOF' && ok "condition clones expose no sibling/base refs to escape through" || no "condition clones expose no sibling/base refs to escape through"
import json, subprocess, sys
audit, manifest = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
shas = {c["name"]: c["sha"] for c in manifest["conditions"]}
assert len(audit["replicates"]) == 3, audit
for rep in audit["replicates"]:
    wt = rep["harness_config"]["worktree"]
    def git(*a):
        return subprocess.run(["git", "-C", wt] + list(a), capture_output=True, text=True)
    log = git("log", "--all", "--oneline").stdout.strip().splitlines()
    assert len(log) == 1, log
    assert "BASE-TITLE-XYZ" not in "\n".join(log), log
    assert git("for-each-ref").stdout.strip() == "", "refs leak into condition clone"
    assert git("remote", "-v").stdout.strip() == "", "remotes leak into condition clone"
    assert git("stash", "list").stdout.strip() == "", "stash leaks into condition clone"
    for ref in ("main", "master", "ablate/A", "ablate/B", "ablate/C"):
        p = git("show", "%s:AGENTS.md" % ref)
        assert p.returncode != 0, ("ref escape reads %s" % ref, p.stdout[:80])
    for name, sha in shas.items():
        p = git("cat-file", "-e", sha)
        if name == rep["condition"]:
            assert p.returncode == 0, ("own commit missing", name)
        else:
            assert p.returncode != 0, ("sibling commit reachable", name)
    assert git("cat-file", "-e", manifest["base"]).returncode != 0, "base commit reachable"
PYEOF

# 4. run isolates harness homes per replicate and audits zero outside paths.
export REPLAY_ABLATE_PARENT_CANARY="parent-env-must-not-leak"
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
    assert rep["unreported"] == [], rep
    hc = rep["harness_config"]
    assert "memories" not in hc and "hooks" not in hc, ("self-attested marker back", hc)
    claude_settings = json.load(open(hc["claude_settings"]))
    assert claude_settings.get("hooks") == {}, claude_settings
    codex_config = open(hc["codex_config"]).read()
    assert 'approval_policy = "on-request"' in codex_config, codex_config
    assert hc["tmpdir"] == os.path.join(hc["repdir"], "tmp"), hc
    assert os.path.isdir(hc["tmpdir"]), hc
for r in runs:
    env = r["traj"]["env"]
    assert env["TMPDIR"].startswith(os.environ["TMPDIR"]), env
    assert env["CLAUDE_CONFIG_DIR"].startswith(os.environ["TMPDIR"]), env
    assert env["parent_canary"] == "", ("parent env inherited wholesale", env)
assert len({r["traj"]["env"]["TMPDIR"] for r in runs}) == 6, "TMPDIR not per-replicate"
PYEOF
unset REPLAY_ABLATE_PARENT_CANARY

# 4b. RED (P3 #193): unreported repdir-root write fails naming the file.
printf '%s\n' '#!/usr/bin/env bash' 'out=""' 'while [ $# -gt 0 ]; do case "$1" in --out) out="$2"; shift 2;; *) shift;; esac; done' 'echo smuggled >"${TMPDIR}/../smuggled-root.txt"' 'printf "{\"transcript\": \"t\"}\n" >"$out"' >"${work}/exec-unreported.sh" && chmod +x "${work}/exec-unreported.sh"
! bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" --executor "${work}/exec-unreported.sh" --prompt-file "${work}/prompt.txt" --exec-family muse --replicates 1 --out "${work}/runs-unrep.json" --audit "${work}/audit-unrep.json" >/dev/null 2>"${work}/unrep.err" && python3 -c 'import json,sys; rep=json.load(open(sys.argv[1]))["replicates"][0]; err=open(sys.argv[2]).read(); assert "unreported" in rep.get("error","") and "smuggled-root.txt" in rep["error"] and rep["unreported"]==["smuggled-root.txt"] and "unreported" in err,(rep,err)' "${work}/audit-unrep.json" "${work}/unrep.err" && ok "run fails on executor files missing from files_written" || no "run fails on executor files missing from files_written"
# 4c/4d (P1 #193): unreported worktree writes — loose or committed — fail naming the file,
# even under hostile git config; a failed git query fails the replicate (P2 #193 round 6).
# 4e (P2 #193): benign harness-home writes pass the scan.
printf '%s\n' '#!/usr/bin/env bash' 'wt=""; out=""' 'while [ $# -gt 0 ]; do case "$1" in --worktree) wt="$2"; shift 2;; --out) out="$2"; shift 2;; *) shift;; esac; done' 'echo sneaky >"$wt/sneaky-wt.txt"' 'printf "{\"transcript\": \"t\"}\n" >"$out"' >"${work}/exec-wt-sneaky.sh" && chmod +x "${work}/exec-wt-sneaky.sh"
! bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" --executor "${work}/exec-wt-sneaky.sh" --prompt-file "${work}/prompt.txt" --exec-family muse --replicates 1 --out "${work}/runs-wt.json" --audit "${work}/audit-wt.json" >/dev/null 2>"${work}/wt.err" && python3 -c 'import json,sys; rep=json.load(open(sys.argv[1]))["replicates"][0]; err=open(sys.argv[2]).read(); assert "unreported" in rep.get("error","") and "sneaky-wt.txt" in rep["error"] and rep["unreported"]==["wt/sneaky-wt.txt"] and "unreported" in err,(rep,err)' "${work}/audit-wt.json" "${work}/wt.err" && ok "run fails on unreported worktree file" || no "run fails on unreported worktree file"
printf '[status]\n\tshowUntrackedFiles = no\n' >"${work}/hostile-gitconfig" && ! GIT_CONFIG_GLOBAL="${work}/hostile-gitconfig" bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" --executor "${work}/exec-wt-sneaky.sh" --prompt-file "${work}/prompt.txt" --exec-family muse --replicates 1 --out "${work}/runs-wt-hostile.json" --audit "${work}/audit-wt-hostile.json" >/dev/null 2>"${work}/wt-hostile.err" && python3 -c 'import json,sys; rep=json.load(open(sys.argv[1]))["replicates"][0]; err=open(sys.argv[2]).read(); assert "unreported" in rep.get("error","") and "sneaky-wt.txt" in rep["error"] and rep["unreported"]==["wt/sneaky-wt.txt"] and "unreported" in err,(rep,err)' "${work}/audit-wt-hostile.json" "${work}/wt-hostile.err" && ok "run still fails on unreported worktree file under hostile git config" || no "run still fails on unreported worktree file under hostile git config"
printf '%s\n' '#!/usr/bin/env bash' 'wt=""; out=""' 'while [ $# -gt 0 ]; do case "$1" in --worktree) wt="$2"; shift 2;; --out) out="$2"; shift 2;; *) shift;; esac; done' 'rm -rf "$wt/.git"' 'printf "{\"transcript\": \"t\"}\n" >"$out"' >"${work}/exec-rm-git.sh" && chmod +x "${work}/exec-rm-git.sh"
! bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" --executor "${work}/exec-rm-git.sh" --prompt-file "${work}/prompt.txt" --exec-family muse --replicates 1 --out "${work}/runs-rmgit.json" --audit "${work}/audit-rmgit.json" >/dev/null 2>"${work}/rmgit.err" && python3 -c 'import json,sys; rep=json.load(open(sys.argv[1]))["replicates"][0]; err=open(sys.argv[2]).read(); assert "git status failed in worktree" in rep.get("error","") and rep["unreported"]==[] and "git status failed in worktree" in err,(rep,err)' "${work}/audit-rmgit.json" "${work}/rmgit.err" && ok "failed git status fails the replicate with audit error" || no "failed git status fails the replicate with audit error"
printf '%s\n' '#!/usr/bin/env bash' 'wt=""; out=""' 'while [ $# -gt 0 ]; do case "$1" in --worktree) wt="$2"; shift 2;; --out) out="$2"; shift 2;; *) shift;; esac; done' 'echo sneaky >"$wt/sneaky-commit.txt"' 'git -C "$wt" add -A && git -C "$wt" -c user.email=t@e.com -c user.name=T commit -qm sneaky' 'printf "{\"transcript\": \"t\"}\n" >"$out"' >"${work}/exec-commit-sneaky.sh" && chmod +x "${work}/exec-commit-sneaky.sh"
! bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" --executor "${work}/exec-commit-sneaky.sh" --prompt-file "${work}/prompt.txt" --exec-family muse --replicates 1 --out "${work}/runs-commit.json" --audit "${work}/audit-commit.json" >/dev/null 2>"${work}/commit.err" && python3 -c 'import json,sys; rep=json.load(open(sys.argv[1]))["replicates"][0]; err=open(sys.argv[2]).read(); assert "unreported" in rep.get("error","") and "sneaky-commit.txt" in rep["error"] and rep["unreported"]==["wt/sneaky-commit.txt"] and "unreported" in err,(rep,err)' "${work}/audit-commit.json" "${work}/commit.err" && ok "run fails on committed-but-unreported worktree edit" || no "run fails on committed-but-unreported worktree edit"
printf '%s\n' '#!/usr/bin/env bash' 'wt=""; out=""' 'while [ $# -gt 0 ]; do case "$1" in --worktree) wt="$2"; shift 2;; --out) out="$2"; shift 2;; *) shift;; esac; done' 'mkdir -p "$HOME/.cache" && echo session >"$HOME/.cache/session.json"' 'echo ran >"$wt/out.txt"' 'printf "{\"transcript\": \"t\", \"files_read\": [], \"files_written\": [\"%s/out.txt\"]}\n" "$wt" >"$out"' >"${work}/exec-benign-home.sh" && chmod +x "${work}/exec-benign-home.sh"
bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" --executor "${work}/exec-benign-home.sh" --prompt-file "${work}/prompt.txt" --exec-family muse --replicates 1 --out "${work}/runs-benign.json" --audit "${work}/audit-benign.json" >/dev/null 2>"${work}/benign.err" && python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); assert a["leaked_total"]==0 and all(r["unreported"]==[] and "error" not in r for r in a["replicates"]),(a)' "${work}/audit-benign.json" && ok "benign harness-home writes pass the unreported scan" || no "benign harness-home writes pass the unreported scan"

# --- Stub executor: leaky variant touches a path outside worktree + homes.
# The target path arrives via the prompt file: parent env is allowlisted and
# no longer leaks through, so env can no longer smuggle it in (by design). ---
cat >"${work}/exec-leaky.sh" <<'EOF'
#!/usr/bin/env bash
out=""; pf=""
while [ "$#" -gt 0 ]; do case "$1" in --out) out="$2"; shift 2;; --prompt-file) pf="$2"; shift 2;; --worktree|--condition|--commit|--replicate) shift 2;; *) shift;; esac; done
python3 - "${out}" "${pf}" <<'PYEOF'
import json, sys
out, pf = sys.argv[1], sys.argv[2]
sneaky = open(pf).readline().strip()
json.dump({"transcript": "leaky run", "files_read": ["/etc/hostname"],
    "files_written": [sneaky]}, open(out, "w"))
PYEOF
EOF
chmod +x "${work}/exec-leaky.sh"
printf '%s\nleak the sneaky path\n' "${work}/sneaky.txt" >"${work}/prompt-leak.txt"

# 5. RED: outside reads/writes fail the run and are classified separately.
if bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" \
	--executor "${work}/exec-leaky.sh" --prompt-file "${work}/prompt-leak.txt" \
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
for sha in ("0123456789abcdef0123456789abcdef01234567",
             "fedcba9876543210fedcba9876543210fedcba98",
             "a" * 40):
    assert sha not in text, "fixture full SHA leaked into blinded package"
assert "See commit <sha> landed" in text, "full-SHA fixture line not stripped"
assert "row-alpha-secret" not in text, "registry row leaked through context"
assert any("redacted" in i["text"] for i in pkg), "registry hunk not redacted"
for item in pkg:
    for line in item["text"].splitlines():
        assert not line.startswith(" "), f"non-zero context leaked: {line!r}"
index_lines = [l for i in pkg for l in i["text"].splitlines() if l.startswith("index ")]
assert index_lines, "expected index lines in blinded diffs"
assert all(l.startswith("index <sha>..<sha>") for l in index_lines), index_lines
assert not re.search(r"(?m)^index [0-9a-f]", text), "raw short SHA survives in index line"
PYEOF

# 6b. RED (P2): --redact extends the default registry redaction instead of
# replacing it — the registry row stays redacted with an extra glob.
bash "${REPLAY}" ablate strip --repo "${repo}" --manifest "${work}/manifest.json" \
	--ref A --redact 'nothing/here.md' --out "${work}/pkg-redact.json" \
	--seal "${work}/strip-seal-redact.json" >/dev/null &&
	python3 - "${work}/pkg-redact.json" "${work}/strip-seal-redact.json" <<'PYEOF' && ok "operator --redact extends default registry redaction" || no "operator --redact extends default registry redaction"
import json, sys
pkg, seal = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
assert seal["redact"] == ["skills/registry.md", "nothing/here.md"], seal["redact"]
text = json.dumps(pkg)
assert "row-alpha-secret" not in text, "registry row leaked under extra --redact"
assert text.count("redacted") > 0, "registry hunk not redacted under extra --redact"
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

# 7b. Canonical single-char A/B/C diffs carry no arm tokens; boundary-aware
# scrubbing keeps lowercase prose "a" and counts every replacement honestly.
python3 - "${work}/pkg.json" "${work}/strip-seal.json" <<'PYEOF' && ok "strip blinds single-char A/B/C arm tokens with honest counts" || no "strip blinds single-char A/B/C arm tokens with honest counts"
import json, re, sys
pkg, seal = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
text = "\n".join(i["text"] for i in pkg)
assert not re.search(r"\b[ABC]\b", text), [l for l in text.splitlines() if re.search(r"\b[ABC]\b", l)][:5]
assert set(seal["scrubbed_names"]) == {"A", "B", "C"}, seal
assert all(seal["scrub_counts"].get(n, 0) >= 1 for n in ("A", "B", "C")), seal
assert seal.get("unscrubbed_names") == [], seal
PYEOF
python3 -B - "${KIT_DIR}/scripts/lib" <<'PYEOF' && ok "single-char scrubbing spares lowercase prose" || no "single-char scrubbing spares lowercase prose"
import sys
sys.path.insert(0, sys.argv[1])
from replay_ablate_verdict import _blind_text
text, counts, missed = _blind_text(
    "index abc1234..def5678 100644\n-# A full\n+# B slim\na prose letter a stays\n", ["A", "B", "C"])
assert "abc1234" not in text and "def5678" not in text, text
assert "index <sha>..<sha> 100644" in text, text
assert "-# <cond> full" in text and "+# <cond> slim" in text, text
assert "a prose letter a stays" in text, text
assert counts["A"] >= 1 and counts["B"] >= 1 and counts["C"] == 0, counts
assert missed == [], missed
PYEOF

# --- Stub judge: content-scored with per-repeat mirroring (proves median). ---
cat >"${work}/judge-stub.sh" <<'EOF'
#!/usr/bin/env bash
python3 -c '
import json, os, sys
item = json.load(sys.stdin)
text = item.get("text", "")
if "-ENFORCEABLE-RULE-1" in text: base = 1
elif "-UNENFORCEABLE-FLUFF" in text: base = 5
elif "+ENFORCEABLE-RULE-1" in text: base = 4
else: base = 1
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

# 9b. RED (P2): strip refuses identical conditions instead of emitting an
# empty blinded diff, naming the identical pair.
python3 - "${work}/spec-same.json" <<'PYEOF'
import json, sys
same = {"AGENTS.md": "# Kit agents\n"}
json.dump({"conditions": [
    {"name": "A", "rank": 0, "files": dict(same)},
    {"name": "B", "rank": 1, "files": dict(same)},
    {"name": "C", "rank": 2, "files": dict(same)},
]}, open(sys.argv[1], "w"))
PYEOF
if bash "${REPLAY}" ablate materialize --repo "${repo}" --spec "${work}/spec-same.json" \
	--out "${work}/manifest-same.json" >/dev/null &&
	bash "${REPLAY}" ablate strip --repo "${repo}" --manifest "${work}/manifest-same.json" \
		--out "${work}/pkg-same.json" --seal "${work}/seal-same.json" >/dev/null 2>"${work}/same.err"; then
	no "strip refuses identical conditions with an empty blinded diff"
elif rg -q "blinded diff A->B is empty" "${work}/same.err"; then
	ok "strip refuses identical conditions with an empty blinded diff"
else
	no "strip refuses identical conditions with an empty blinded diff"
fi

# 9c. RED (P2 #193): --timeout binds each judge call exactly (no silent floor).
cat >"${work}/judge-slow.sh" <<'EOF'
#!/usr/bin/env bash
sleep 3
python3 -c 'import json,sys; json.dump({"score": 5, "rationale": "slow"}, sys.stdout)'
EOF
chmod +x "${work}/judge-slow.sh"
cat >"${work}/judge-onesec.sh" <<'EOF'
#!/usr/bin/env bash
sleep 1
python3 -c 'import json,sys; json.dump({"score": 4, "rationale": "one-sec"}, sys.stdout)'
EOF
chmod +x "${work}/judge-onesec.sh"
rm -f "${work}/verdict-timeout.json"
if bash "${REPLAY}" ablate decide --pkg "${work}/pkg.json" --seal "${work}/strip-seal.json" \
	--exec-family muse --judge-family claude --judge-cmd "${work}/judge-slow.sh" \
	--ref A --threshold 1.0 --judge-repeats 1 --timeout 1 --out "${work}/verdict-timeout.json" >/dev/null 2>"${work}/timeout.err"; then
	no "decide honors --timeout exactly (3s judge fails under a 1s bound)"
elif [ -e "${work}/verdict-timeout.json" ] || ! rg -qi "timed out|timeout" "${work}/timeout.err"; then
	no "decide honors --timeout exactly (3s judge fails under a 1s bound)"
else
	ok "decide honors --timeout exactly (3s judge fails under a 1s bound)"
fi
bash "${REPLAY}" ablate decide --pkg "${work}/pkg.json" --seal "${work}/strip-seal.json" \
	--exec-family muse --judge-family claude --judge-cmd "${work}/judge-onesec.sh" \
	--ref A --threshold 1.0 --judge-repeats 1 --timeout 5 --out "${work}/verdict-onesec.json" >/dev/null &&
	python3 - "${work}/verdict-onesec.json" <<'PYEOF' && ok "decide still scores when the judge finishes inside --timeout" || no "decide still scores when the judge finishes inside --timeout"
import json, sys
v = json.load(open(sys.argv[1]))
assert all(c["fwd_scores"] == [4.0] and c["rev_scores"] == [4.0]
           for c in v["conditions"].values()), v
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

# 10b. RED (P2): the example arms differ materially — every pairwise diff is
# non-empty, so the documented walkthrough carries judge signal.
bash "${REPLAY}" ablate materialize --repo "${repo}" --spec "${ABLATE_EXAMPLE}" \
	--out "${work}/manifest-example.json" >/dev/null &&
	python3 - "${work}/manifest-example.json" <<'PYEOF' && ok "example arms differ materially across all pairs" || no "example arms differ materially across all pairs"
import json, subprocess, sys
m = json.load(open(sys.argv[1]))
conds = m["conditions"]
assert [c["name"] for c in conds] == ["A", "B", "C"], conds
repo = m["repo"]
for i in range(len(conds)):
    for j in range(i + 1, len(conds)):
        p = subprocess.run(["git", "-C", repo, "diff", "--no-color", "--no-ext-diff",
            conds[i]["sha"], conds[j]["sha"], "--"],
            capture_output=True, text=True, check=True)
        assert p.stdout.strip(), (conds[i]["name"], conds[j]["name"], "identical arms")
PYEOF

# 11. RED (P3 #193): an executor error still writes runs/audit JSON marking
# the failed replicate, and removes its repdir unless --keep-tmp is set.
cat >"${work}/exec-fail.sh" <<'EOF'
#!/usr/bin/env bash
echo "boom: executor could not run" >&2
exit 3
EOF
chmod +x "${work}/exec-fail.sh"
if bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" \
	--executor "${work}/exec-fail.sh" --prompt-file "${work}/prompt.txt" --exec-family muse \
	--replicates 1 --out "${work}/runs-fail.json" --audit "${work}/audit-fail.json" >/dev/null 2>"${work}/fail.err"; then
	no "failing executor writes audit and honors repdir cleanup"
elif ! python3 - "${work}/runs-fail.json" "${work}/audit-fail.json" "${work}/fail.err" <<'PYEOF'; then
import json, os, sys
runs, audit, err = (json.load(open(sys.argv[1])), json.load(open(sys.argv[2])), open(sys.argv[3]).read())
assert "executor failed" in err and len(audit["replicates"]) == 1, (err, audit)
rep = audit["replicates"][0]
assert (rep["condition"], rep["replicate"], rep["leaked"], audit["leaked_total"]) == ("A", 0, False, 0), rep
assert "executor failed" in rep.get("error", ""), rep
assert rep["reads"] == rep["writes"] == {"inside": [], "outside": []}, rep
assert len(runs) == 1 and runs[0]["error"].startswith("executor failed"), runs
assert not os.path.isdir(rep["harness_config"]["repdir"]), rep["harness_config"]
PYEOF
	no "failing executor writes audit and honors repdir cleanup"
elif bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" \
	--executor "${work}/exec-fail.sh" --prompt-file "${work}/prompt.txt" --exec-family muse \
	--replicates 1 --keep-tmp --out "${work}/runs-keep.json" --audit "${work}/audit-keep.json" >/dev/null 2>/dev/null; then
	no "failing executor writes audit and honors repdir cleanup"
elif python3 - "${work}/audit-keep.json" <<'PYEOF'; then
import json, os, sys
rep = json.load(open(sys.argv[1]))["replicates"][0]
assert "executor failed" in rep.get("error", ""), rep
assert os.path.isdir(rep["harness_config"]["repdir"]), rep["harness_config"]
PYEOF
	ok "failing executor writes audit and honors repdir cleanup"
else
	no "failing executor writes audit and honors repdir cleanup"
fi

# 11b. P3 #193: corrupt transcript audits path + parse error (not exit error).
printf '#!/usr/bin/env bash\nwhile [ $# -gt 0 ];do case "$1" in --out)printf not-json{ >"$2";shift 2;;*)shift;;esac;done\n' >"${work}/exec-corrupt.sh" && chmod +x "${work}/exec-corrupt.sh"
! bash "${REPLAY}" ablate run --repo "${repo}" --manifest "${work}/manifest.json" --executor "${work}/exec-corrupt.sh" --prompt-file "${work}/prompt.txt" --exec-family muse --replicates 1 --out "${work}/runs-corrupt.json" --audit "${work}/audit-corrupt.json" >/dev/null 2>"${work}/corrupt.err" && python3 -c 'import json,sys;rep=json.load(open(sys.argv[1]))["replicates"][0];err=open(sys.argv[2]).read();assert "unreadable" in rep.get("error","") and "traj.json" in rep["error"] and "executor failed" not in rep["error"] and "unreadable" in err,(rep,err)' "${work}/audit-corrupt.json" "${work}/corrupt.err" && ok "corrupt transcript audit names path and parse failure" || no "corrupt transcript audit names path and parse failure"

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL replay-ablate: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS replay-ablate: %d checks green\n' "${passed}"
