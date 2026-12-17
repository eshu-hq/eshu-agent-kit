#!/usr/bin/env bash
# Hermetic tests for Codex skill-loaded.sh & skill-nudge.sh adapters (issue #133).
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"; rm -f /tmp/claude-skill-loaded-cdx133-* /tmp/claude-skill-nudged-cdx133-* /tmp/claude-skill-loaded-cdx170-00001-*' EXIT

export HOME="${work}/home"
export XDG_DATA_HOME="${work}/xdg"
export XDG_STATE_HOME="${HOME}/.local/state"
export CODEX_HOME="${HOME}/.codex"
export TMPDIR="${work}/tmp"
mkdir -p "${HOME}" "${XDG_DATA_HOME}" "${XDG_STATE_HOME}" "${CODEX_HOME}" "${TMPDIR}"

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

repo="${work}/repo"
mkdir -p "${repo}"
git -C "${repo}" init -q -b main
bash "${KIT_DIR}/install.sh" --hooks --repo "${repo}" </dev/null >/dev/null 2>&1

# 1. Repo install delivers Codex skill-loaded.sh and skill-nudge.sh symlinks.
if [ -L "${repo}/.codex/hooks/skill-loaded.sh" ] && [ -L "${repo}/.codex/hooks/skill-nudge.sh" ]; then
	ok "install.sh --hooks --repo delivers Codex skill-loaded.sh and skill-nudge.sh"
else
	no "install.sh --hooks --repo delivers Codex skill-loaded.sh and skill-nudge.sh"
fi

# 2. Codex skill-nudge blocks an un-loaded Go edit and logs harness=codex nudge event.
sid="cdx133-00001"
if (
	cd "${repo}"
	printf '{"session_id":"%s","tool_name":"apply_patch","tool_input":{"input":"*** Begin Patch\\n*** Update File: go/internal/queue/claim.go\\n"}}' "${sid}" |
		bash "${repo}/.codex/hooks/skill-nudge.sh" >/dev/null 2>&1
	[ "$?" -eq 2 ]
) && grep -q '"harness": "codex"' "${XDG_DATA_HOME}/eshu-agent-kit/skills-usage.jsonl"; then
	ok "Codex skill-nudge blocks un-loaded apply_patch on Go/queue path and logs harness=codex"
else
	no "Codex skill-nudge blocks un-loaded apply_patch on Go/queue path and logs harness=codex"
fi

# 3. Codex skill-loaded recognizes SKILL.md reads in exec and explicit read_skill calls.
if (
	cd "${repo}"
	printf '{"session_id":"%s","tool_name":"exec","tool_input":{"cmd":"cat /repo/skills/eshu/postgres-rigor/SKILL.md"}}' "${sid}" |
		bash "${repo}/.codex/hooks/skill-loaded.sh" &&
		printf '{"session_id":"%s","tool_name":"read_skill","tool_input":{"name":"concurrency-deadlock-rigor"}}' "${sid}" |
		bash "${repo}/.codex/hooks/skill-loaded.sh"
) && [ -f "${HOME}/.codex/state/agent-kit/${sid}/skills/postgres-rigor" ] &&
	[ -f "${HOME}/.codex/state/agent-kit/${sid}/skills/concurrency-deadlock-rigor" ] &&
	[ ! -e "/tmp/claude-skill-loaded-${sid}-postgres-rigor" ] &&
	grep -q '"skill": "postgres-rigor"' "${XDG_DATA_HOME}/eshu-agent-kit/skills-usage.jsonl" &&
	grep -q '"skill": "concurrency-deadlock-rigor"' "${XDG_DATA_HOME}/eshu-agent-kit/skills-usage.jsonl"; then
	ok "Codex skill-loaded writes markers and logs skill-load events for SKILL.md and read_skill"
else
	no "Codex skill-loaded writes markers and logs skill-load events for SKILL.md and read_skill"
fi

# 4. After skill-loaded fires, Codex skill-nudge permits the edit cleanly (exit 0).
if (
	cd "${repo}"
	printf '{"session_id":"%s","tool_name":"apply_patch","tool_input":{"input":"*** Begin Patch\\n*** Update File: go/internal/queue/claim.go\\n"}}' "${sid}" |
		bash "${repo}/.codex/hooks/skill-nudge.sh" >/dev/null 2>&1
); then
	ok "Codex skill-nudge permits edit after skill-loaded records markers"
else
	no "Codex skill-nudge permits edit after skill-loaded records markers"
fi

# 5. Codex shell commands are gated like a Bash write: RED without the skill,
# GREEN after it, and relative paths resolve against workdir, not the repo root.
mkdir -p "${repo}/go/internal/queue" "${repo}/pkg"
nsid="cdx170-00001"
nudge_rc() { # <tool_name> <tool_input-json> -> exit code of the Codex adapter
	local rc=0
	(
		cd "${repo}"
		printf '{"session_id":"%s","tool_name":"%s","tool_input":%s}' "${nsid}" "$1" "$2" |
			bash "${repo}/.codex/hooks/skill-nudge.sh" >/dev/null 2>&1
	) || rc=$?
	echo "${rc}"
}
rm -f /tmp/claude-skill-loaded-cdx170-00001-*
[ "$(nudge_rc exec_command '{"cmd":"sed -i s/a/b/ go/internal/queue/claim.go"}')" = 2 ] &&
	ok "Codex exec_command write to a governed path is refused without the skill" ||
	no "Codex exec_command write to a governed path is refused without the skill"
[ "$(nudge_rc shell '{"command":"echo hi > go/internal/queue/claim.go"}')" = 2 ] &&
	ok "Codex shell redirect to a governed path is refused without the skill" ||
	no "Codex shell redirect to a governed path is refused without the skill"
# Codex's `shell` tool takes its command as an argv array.
[ "$(nudge_rc shell '{"command":["bash","-lc","echo hi > go/internal/queue/claim.go"]}')" = 2 ] &&
	ok "Codex shell argv-array write to a governed path is refused without the skill" ||
	no "Codex shell argv-array write to a governed path is refused without the skill"
[ "$(nudge_rc shell '{"command":["sed","-i","s/a/b/","go/internal/queue/claim.go"]}')" = 2 ] &&
	ok "Codex shell argv-array sed -i on a governed path is refused" ||
	no "Codex shell argv-array sed -i on a governed path is refused"
[ "$(nudge_rc shell '{"command":["bash","-lc","cat go/internal/queue/claim.go"]}')" = 0 ] &&
	ok "Codex shell argv-array read-only command is allowed" ||
	no "Codex shell argv-array read-only command is allowed"
[ "$(nudge_rc shell '{"command":["echo","a > go/internal/queue/claim.go"]}')" = 0 ] &&
	ok "Codex shell argv-array: a '>' inside one argument is text, not a redirect" ||
	no "Codex shell argv-array: a '>' inside one argument is text, not a redirect"
[ "$(nudge_rc exec_command '{"cmd":"sed -i s/a/b/ claim.go","workdir":"'"${repo}"'/go/internal/queue"}')" = 2 ] &&
	ok "Codex relative write resolves against workdir (governed subdir is refused)" ||
	no "Codex relative write resolves against workdir (governed subdir is refused)"
[ "$(nudge_rc exec_command '{"cmd":"sed -i s/a/b/ queue/notes.txt","workdir":"'"${repo}"'/go/internal"}')" = 2 ] &&
	ok "Codex workdir decides whether a relative path is governed (internal/queue/notes.txt)" ||
	no "Codex workdir decides whether a relative path is governed (internal/queue/notes.txt)"
[ "$(nudge_rc exec_command '{"cmd":"sed -i s/a/b/ notes.txt","workdir":"'"${repo}"'/pkg"}')" = 0 ] &&
	ok "Codex relative write to an ungoverned file is allowed" ||
	no "Codex relative write to an ungoverned file is allowed"
[ "$(nudge_rc exec_command '{"cmd":"cat go/internal/queue/claim.go"}')" = 0 ] &&
	ok "Codex read-only command is allowed" || no "Codex read-only command is allowed"
mkdir -p "${HOME}/.codex/state/agent-kit/${nsid}/skills"
touch "${HOME}/.codex/state/agent-kit/${nsid}/skills/concurrency-deadlock-rigor" "${HOME}/.codex/state/agent-kit/${nsid}/skills/eshu-postgres-rigor"
[ "$(nudge_rc exec_command '{"cmd":"sed -i s/a/b/ claim.go","workdir":"'"${repo}"'/go/internal/queue"}')" = 0 ] &&
	ok "Codex shell write is allowed once the governing skills are loaded" ||
	no "Codex shell write is allowed once the governing skills are loaded"
rm -rf "${HOME}/.codex/state/agent-kit/${nsid}/skills"
move_err=""
move_rc=0
move_err="$(
	cd "${repo}"
	printf '{"session_id":"%s","tool_name":"apply_patch","tool_input":{"input":"*** Begin Patch\\n*** Update File: pkg/notes.txt\\n*** Move to: .git/eshu-review/owner-orders/m.json\\n*** End Patch"}}' "${nsid}" |
		bash "${repo}/.codex/hooks/skill-nudge.sh" 2>&1 >/dev/null
)" || move_rc=$?
if [ "${move_rc}" -eq 2 ] && [[ "${move_err}" == *"owner-orders"* ]]; then
	ok "Codex apply_patch Move to under owner-orders is refused"
else
	no "Codex apply_patch Move to under owner-orders is refused (rc=${move_rc} err=${move_err})"
fi
[ "$(nudge_rc apply_patch '{"input":"*** Begin Patch\n*** Update File: pkg/notes.txt\n*** Move to: pkg/notes2.txt\n*** End Patch"}')" = 0 ] &&
	ok "Codex apply_patch Move to an ordinary file is allowed" ||
	no "Codex apply_patch Move to an ordinary file is allowed"

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL codex-hooks: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS codex-hooks: %d checks green\n' "${passed}"
