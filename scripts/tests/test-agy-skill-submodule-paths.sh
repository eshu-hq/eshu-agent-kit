#!/usr/bin/env bash
# Regression coverage for Antigravity (agy) in-repo submodule skill paths:
# 1. skill-loaded recognizes <repo>/eshu-agent-kit/skills/(eshu|core)/<id>/SKILL.md
# 2. skill-nudge recommends the in-workspace submodule SKILL.md instead of an
#    external symlink target outside the workspace boundary.
set -uo pipefail

kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
td="${kit}/hooks/tests/testdata"
work="$(mktemp -d)"
sid="agysub01-0000-0000-0000-000000000001"
sid12="${sid:0:12}"
trap 'rm -rf "${work}"; rm -f /tmp/claude-skill-loaded-agysub01-000-*' EXIT
unset CLAUDE_GOAL_FILE CLAUDE_GOAL_OFF CLAUDE_GOAL_CONSENT CLAUDE_GOAL_MAX_NUDGES KIT_GLOBAL_HOOK KIT_HARNESS ESHU_SKILLS_TELEMETRY_OFF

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
check() {
	local d="$1"
	shift
	if "$@"; then ok "$d"; else no "$d"; fi
}

export HOME="${work}/home" XDG_DATA_HOME="${work}/xdg" XDG_CONFIG_HOME="${work}/cfg" XDG_STATE_HOME="${work}/home/.local/state" TMPDIR="${work}/tmp"
mkdir -p "${HOME}" "${XDG_DATA_HOME}" "${XDG_CONFIG_HOME}" "${XDG_STATE_HOME}" "${TMPDIR}"

repo="${work}/repo"
ext_kit="${work}/external-kit"
mkdir -p \
	"${repo}/go/internal/storage/postgres" \
	"${repo}/eshu-agent-kit/skills/eshu/postgres-rigor" \
	"${repo}/eshu-agent-kit/skills/core/architect" \
	"${repo}/.agents/skills" \
	"${ext_kit}/skills/eshu/postgres-rigor"
printf '# Postgres Rigor\n' >"${repo}/eshu-agent-kit/skills/eshu/postgres-rigor/SKILL.md"
printf '# Architect\n' >"${repo}/eshu-agent-kit/skills/core/architect/SKILL.md"
printf '# External Postgres Rigor\n' >"${ext_kit}/skills/eshu/postgres-rigor/SKILL.md"
ln -s "${ext_kit}/skills/eshu/postgres-rigor" "${repo}/.agents/skills/postgres-rigor"

git -C "${repo}" init -q
(HOME="${work}/ih" "${kit}/install.sh" --hooks --repo "${repo}" >/dev/null 2>&1)

pl() {
	PL_SID="${sid}" PL_REPO="${repo}" python3 -c '
import json, os, sys
raw = open(sys.argv[1]).read().replace("SID", os.environ["PL_SID"]).replace("REPO", os.environ["PL_REPO"])
d = json.loads(raw)
exec(sys.argv[2] if len(sys.argv) > 2 else "")
print(json.dumps(d))
' "${td}/$1" "${2:-}"
}

hook_cmd() {
	python3 -c '
import json, sys
doc = json.load(open(sys.argv[1] + "/.agents/hooks.json"))["eshu-agent-kit"]
for groups in doc.values():
    for g in groups:
        for h in g.get("hooks", [g]):
            if "/" + sys.argv[2] + ".sh" in h["command"]:
                print(h["command"]); raise SystemExit(0)
raise SystemExit(1)
' "$1" "$2"
}

run() {
	local cmd
	cmd="$(hook_cmd "${repo}" "$1")" || {
		out=""
		rc=99
		return
	}
	out="$(cd "${repo}/.agents" && printf '%s' "$2" | sh -c "${cmd}" 2>"${work}/err")"
	rc=$?
}

field() {
	python3 -c 'import json,sys; print(json.loads(sys.stdin.read()).get(sys.argv[1], ""))' "$1" <<<"${out}" 2>/dev/null
}

# 1. PreToolUse skill-nudge recommends in-workspace submodule SKILL.md (not external symlink).
run skill-nudge "$(pl agy-pretool-edit.json 'd["toolCall"]["args"]["Path"] = d["cwd"] + "/go/internal/storage/postgres/foo.go"')"
reason="$(field reason)"
check "skill-nudge denies edit before skill load" test "$(field decision)" = "deny"
check "skill-nudge points to in-workspace submodule SKILL.md" rg -q --fixed-strings "${repo}/eshu-agent-kit/skills/eshu/postgres-rigor/SKILL.md" <<<"${reason}"
check "skill-nudge never points to external symlink target" bash -c '! rg -q --fixed-strings "$1" <<<"$2"' _ "${ext_kit}" "${reason}"

# 2. PostToolUse skill-loaded accepts both eshu/ and core/ submodule SKILL.md paths.
run skill-loaded "$(pl agy-posttool-read.json 'd["toolCall"]["args"]["Path"] = d["cwd"] + "/eshu-agent-kit/skills/eshu/postgres-rigor/SKILL.md"')"
check "submodule eshu skill read is neutral" test -z "${out}" -a "${rc}" -eq 0
check "submodule eshu skill read writes loaded marker" test -f "${HOME}/.local/state/agy/agent-kit/${sid}/skills/postgres-rigor" -a ! -e "/tmp/claude-skill-loaded-${sid12}-postgres-rigor"

run skill-loaded "$(pl agy-posttool-read.json 'd["toolCall"]["args"]["Path"] = d["cwd"] + "/eshu-agent-kit/skills/core/architect/SKILL.md"')"
check "submodule core skill read is neutral" test -z "${out}" -a "${rc}" -eq 0
check "submodule core skill read writes loaded marker" test -f "${HOME}/.local/state/agy/agent-kit/${sid}/skills/architect" -a ! -e "/tmp/claude-skill-loaded-${sid12}-architect"

# 3. Retrying the edit now succeeds (neutral empty stdout) once submodule SKILL.md was loaded.
run skill-nudge "$(pl agy-pretool-edit.json 'd["toolCall"]["args"]["Path"] = d["cwd"] + "/go/internal/storage/postgres/foo.go"')"
check "edit passes after loading in-workspace submodule SKILL.md" test -z "${out}" -a "${rc}" -eq 0

printf '\nagy-skill-submodule-paths: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
