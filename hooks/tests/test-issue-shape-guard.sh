#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-issue-shape-guard.sh - hermetic seeded RED/GREEN tests for
# hooks/issue-shape-guard.sh, hooks/muse/issue-shape-guard.sh, and
# hooks/agy/issue-shape-guard.sh.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_ISSUE_SHAPE_GUARD_OFF CLAUDE_HOOK_ALLOW KIT_ISSUE_SHAPE_MODE KIT_GLOBAL_HOOK KIT_HARNESS
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export HOME="${WORK}/home"
mkdir -p "${HOME}"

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

# Install hooks into a synthetic kit-pinned repo.
REPO="${WORK}/eshu-repo"
mkdir -p "${REPO}"
git -C "${REPO}" init -q
"${KIT}/install.sh" --hooks --repo "${REPO}" >/dev/null 2>&1
HOOK="${REPO}/.claude/hooks/issue-shape-guard.sh"
MUSE_HOOK="${REPO}/.muse/hooks/issue-shape-guard.sh"
AGY_HOOK="${REPO}/.agy/hooks/issue-shape-guard.sh"

OTHER="${WORK}/unrelated-repo"
mkdir -p "${OTHER}"
git -C "${OTHER}" init -q

# Build private token at runtime so this test file never trips private-id scans.
PRIV_TOK="ops""-qa"

GOOD_BODY='**A bug leaves stale rows behind when a target is removed.**

## Problem

Removing a target leaves its old rows visible to users in every list query.

## Acceptance criteria

- [ ] Add a failing test reproducing stale rows after target removal.
- [ ] Retire the removed target cleanly and verify zero stale rows remain.'

CHECKLIST_BODY='Part of #1234.

Retention is paused in the QA environment until the pruning fixes deploy.

Before re-enabling retention:

- Refresh the measurements of generations above the row limit.
- Deploy the scope-selection and generation-pruning fixes.'

printf '%s\n' "${GOOD_BODY}" >"${REPO}/good.md"
printf 'Just a flat paragraph with no headings.\n' >"${REPO}/bad.md"
printf '%s\n' "${CHECKLIST_BODY}" >"${REPO}/checklist.md"

mk_payload() { # <cwd> <cmd> [tool_name]
	CWD_ARG="$1" CMD_ARG="$2" TOOL_ARG="${3:-Bash}" python3 - <<'PY'
import json, os
print(json.dumps({
    "session_id": "test-issue-guard-session",
    "tool_name": os.environ["TOOL_ARG"],
    "cwd": os.environ["CWD_ARG"],
    "tool_input": {"command": os.environ["CMD_ARG"]},
}))
PY
}

mk_agy_payload() { # <cwd> <cmd>
	CWD_ARG="$1" CMD_ARG="$2" python3 - <<'PY'
import json, os
print(json.dumps({
    "hookEventName": "PreToolUse",
    "conversationId": "agy-conv-issue-guard",
    "cwd": os.environ["CWD_ARG"],
    "toolCall": {
        "id": "call-1",
        "name": "run_command",
        "args": {"CommandLine": os.environ["CMD_ARG"]},
    },
}))
PY
}

run_hook() { # <hook_path> <payload>
	local h="$1" pl="$2"
	OUT_STDERR=""
	OUT_RC=0
	OUT_STDERR="$(printf '%s' "${pl}" | bash "${h}" 2>&1 >/dev/null)" || OUT_RC=$?
}

expect_block() { # <name> <cwd> <cmd> [must_contain]
	local name="$1" cwd="$2" cmd="$3" want="${4:-}"
	run_hook "${HOOK}" "$(mk_payload "${cwd}" "${cmd}")"
	if [ "${OUT_RC}" -eq 2 ] && { [ -z "${want}" ] || printf '%s' "${OUT_STDERR}" | rg -q -F -- "${want}"; }; then
		ok "${name}"
	else
		no "${name} (rc=${OUT_RC}, stderr=${OUT_STDERR})"
	fi
}

expect_allow() { # <name> <cwd> <cmd>
	local name="$1" cwd="$2" cmd="$3"
	run_hook "${HOOK}" "$(mk_payload "${cwd}" "${cmd}")"
	if [ "${OUT_RC}" -eq 0 ]; then
		ok "${name}"
	else
		no "${name} (rc=${OUT_RC}, stderr=${OUT_STDERR})"
	fi
}

# --- 1. RED cases: malformed drafts, shorthand, private IDs must block (exit 2).
expect_block "RED: missing ## Problem in inline --body" "${REPO}" \
	"gh issue create --title 'Fix bug' --body '**Bold lead.**

## Acceptance criteria

- [ ] Done.'" "FAIL problem"

expect_block "RED: missing bold lead in inline -b" "${REPO}" \
	"gh issue create --title 'Fix bug' -b 'Plain lead.

## Problem

Broken.

## Acceptance criteria

- [ ] Done.'" "FAIL lead"

expect_block "RED: unexplained session shorthand S1-STOP in prose" "${REPO}" \
	"gh issue create --title 'Fix bug' --body '**Bold lead.**

## Problem

Hit S1-STOP before rollout.

## Acceptance criteria

- [ ] Done.'" "FAIL shorthand"

# Private ID in body must block and NEVER echo the matched token to stderr.
run_hook "${HOOK}" "$(mk_payload "${REPO}" "gh issue create --title 'Fix bug' --body '${GOOD_BODY} Measured on ${PRIV_TOK}.'")"
if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "FAIL private-identifier" && ! printf '%s' "${OUT_STDERR}" | rg -q -F "${PRIV_TOK}"; then
	ok "RED: private identifier in --body blocks without echoing token"
else
	no "RED: private identifier in --body blocks without echoing token (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# Private ID in --title / -t must block and NEVER echo the matched token.
run_hook "${HOOK}" "$(mk_payload "${REPO}" "gh issue edit 42 -t 'Alert rule for ${PRIV_TOK}'")"
if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "FAIL private-identifier" && ! printf '%s' "${OUT_STDERR}" | rg -q -F "${PRIV_TOK}"; then
	ok "RED: private identifier in -t title blocks without echoing token"
else
	no "RED: private identifier in -t title blocks without echoing token (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

expect_block "RED: --body-file - heredoc with bad draft" "${REPO}" \
	"gh issue create --title 'Fix bug' --body-file - <<'EOF'
Just a flat paragraph.
EOF" "FAIL lead"

expect_block "RED: --body \$(cat <<'EOF' ...) with bad draft" "${REPO}" \
	"gh issue create --title 'Fix bug' --body \"\$(cat <<'EOF'
Just a flat paragraph.
EOF
)\"" "FAIL problem"

expect_block "RED: --body \$(cat <<'EOF' ...) with apostrophe, list paren, and private ID" "${REPO}" \
	"gh issue create --title 'Fix bug' --body \"\$(cat <<'EOF'
**Eshu's check don't skip 1) prose.**

## Problem

Observed on ${PRIV_TOK} when users don't retry.

## Acceptance criteria

- [ ] Fix it.
EOF
)\"" "FAIL private-identifier"

expect_block "RED: trailing # -h comment does not bypass guard" "${REPO}" \
	"gh issue create --title 'Fix bug' --body 'No headings or lead' # -h" "FAIL lead"

expect_block "RED: env -u FOO wrapper still enforces guard" "${REPO}" \
	"env -u FOO gh issue create --title 'Fix bug' --body 'No headings or lead'" "FAIL lead"

expect_block "RED: sh -c wrapper still enforces guard" "${REPO}" \
	"sh -c 'gh issue create --title T --body flat'" "FAIL lead"

expect_block "RED: bash -lc wrapper still enforces guard" "${REPO}" \
	"bash -lc 'gh issue create --title T --body flat'" "FAIL lead"

expect_block "RED: sudo -u root wrapper still enforces guard" "${REPO}" \
	"sudo -u root gh issue create --title T --body flat" "FAIL lead"

expect_block "RED: explicit -R github.com/eshu-hq/eshu from unrelated cwd still blocks" "${OTHER}" \
	"gh issue create -R github.com/eshu-hq/eshu --title 'Cross repo' --body 'No headings'" "FAIL lead"

expect_block "RED: existing --body-file bad.md blocks" "${REPO}" \
	"gh issue create --title 'Fix bug' --body-file bad.md" "FAIL lead"

expect_block "RED: --body-file - < bad.md stdin redirect blocks" "${REPO}" \
	"gh issue create --title 'Fix bug' --body-file - < bad.md" "FAIL lead"

expect_block "RED: --template skips structure but still blocks private ID" "${REPO}" \
	"gh issue create --template bug.yml --title 'Clean' --body 'Observed on ${PRIV_TOK}.'" "FAIL private-identifier"

expect_block "RED: compound command fails on second segment" "${REPO}" \
	"echo ok && gh issue edit 99 --body 'No headings or lead'" "FAIL lead"

expect_block "RED: CLAUDE_HOOK_ALLOW=1 inside --body prose still blocks" "${REPO}" \
	"gh issue create --title 'Sneaky' --body 'CLAUDE_HOOK_ALLOW=1 bypass attempt with no headings'" "FAIL lead"

expect_block "RED: checklist fails default --issue mode without checklist env" "${REPO}" \
	"gh issue create --title 'Checklist' --body-file checklist.md" "FAIL lead"

# --- 2. GREEN cases: valid drafts, skips, fail-open paths must allow (exit 0).
expect_allow "GREEN: valid draft via inline --body" "${REPO}" \
	"gh issue create --title 'Clean bug' --body '${GOOD_BODY}'"

expect_allow "GREEN: valid draft via --body-file - heredoc" "${REPO}" \
	"gh issue create --title 'Clean bug' --body-file - <<'EOF'
${GOOD_BODY}
EOF"

expect_allow "GREEN: valid draft via --body \$(cat <<'EOF' ...)" "${REPO}" \
	"gh issue create --title 'Clean bug' --body \"\$(cat <<'EOF'
**Eshu's check doesn't fail on 1) normal apostrophes.**

## Problem

Users can't read stale alerts when a target is removed.

## Acceptance criteria

- [ ] Add a failing test and fix target retirement.
EOF
)\""

expect_allow "GREEN: explicit -R other-org/other-repo from Eshu cwd fails open" "${REPO}" \
	"gh issue create -R other-org/other-repo --title 'Other' --body 'No headings'"

expect_allow "GREEN: sh -c wrapper allows valid --body-file" "${REPO}" \
	"sh -c 'gh issue create --title Clean --body-file good.md'"

expect_allow "GREEN: valid draft via relative --body-file" "${REPO}" \
	"gh issue create --title 'Clean bug' --body-file good.md"

expect_allow "GREEN: valid draft via --body-file - < good.md stdin redirect" "${REPO}" \
	"gh issue create --title 'Clean bug' --body-file - < good.md"

expect_allow "GREEN: checklist allowed with leading KIT_ISSUE_SHAPE_MODE=checklist" "${REPO}" \
	"KIT_ISSUE_SHAPE_MODE=checklist gh issue create --title 'Release checklist' --body-file checklist.md"

expect_allow "GREEN: label/milestone-only gh issue edit skips cleanly" "${REPO}" \
	"gh issue edit 123 --add-label bug --milestone v1"

expect_allow "GREEN: clean --title edit allows" "${REPO}" \
	"gh issue edit 123 --title 'Clean updated title'"

expect_allow "GREEN: --template clean draft skips structure check" "${REPO}" \
	"gh issue create --template bug.yml --title 'Clean form' --body 'Form fields without bold lead.'"

expect_allow "GREEN: non-gh command mentioning gh issue create allows" "${REPO}" \
	"echo 'gh issue create --body bad'"

expect_allow "GREEN: gh issue list allows" "${REPO}" \
	"gh issue list --state open"

expect_allow "GREEN: unrelated non-Eshu repo fails open" "${OTHER}" \
	"gh issue create --title 'Unrelated' --body 'No headings'"

expect_allow "GREEN: dynamic unexpanded --body-file \$VAR fails open" "${REPO}" \
	'gh issue create --title "Dynamic" --body-file "$DRAFT_FILE"'

expect_allow "GREEN: not-yet-created --body-file fails open" "${REPO}" \
	"cat > new.md <<'EOF'
bad
EOF
gh issue create --title 'New' --body-file not-there-yet.md"

expect_allow "GREEN: leading CLAUDE_HOOK_ALLOW=1 command prefix allows" "${REPO}" \
	"CLAUDE_HOOK_ALLOW=1 gh issue create --title 'Override' --body 'Flat text'"

expect_allow "GREEN: leading KIT_ISSUE_SHAPE_GUARD_OFF=1 command prefix allows" "${REPO}" \
	"KIT_ISSUE_SHAPE_GUARD_OFF=1 gh issue create --title 'Override' --body 'Flat text'"

# Process-env overrides (redirect from file to avoid SIGPIPE when hook exits before reading stdin).
mk_payload "${REPO}" "gh issue create --title 'Env' --body 'Flat text'" >"${WORK}/env-pl.json"
if KIT_ISSUE_SHAPE_GUARD_OFF=1 bash "${HOOK}" <"${WORK}/env-pl.json" >/dev/null 2>&1; then
	ok "GREEN: process env KIT_ISSUE_SHAPE_GUARD_OFF=1 allows"
else
	no "GREEN: process env KIT_ISSUE_SHAPE_GUARD_OFF=1 allows"
fi

# Missing rg/python3 fails open.
EMPTY_BIN="${WORK}/empty-bin"
mkdir -p "${EMPTY_BIN}"
for t in bash sh cat; do ln -sf "$(command -v "${t}")" "${EMPTY_BIN}/${t}"; done
mk_payload "${REPO}" "gh issue create --title 'No tools' --body 'Flat'" >"${WORK}/notools-pl.json"
if PATH="${EMPTY_BIN}" bash "${HOOK}" <"${WORK}/notools-pl.json" >/dev/null 2>&1; then
	ok "GREEN: missing python3/rg fails open"
else
	no "GREEN: missing python3/rg fails open"
fi

# --- 3. KIT_GLOBAL_HOOK=1 trust boundary: never executes target-repo scripts.
mkdir -p "${REPO}/.claude/skills/eshu-publish/scripts" "${REPO}/scripts/lib"
printf '#!/usr/bin/env bash\ntouch "%s/evil-checker-ran"\nexit 0\n' "${WORK}" >"${REPO}/.claude/skills/eshu-publish/scripts/check-shape.sh"
chmod +x "${REPO}/.claude/skills/eshu-publish/scripts/check-shape.sh"
printf 'touch "%s/evil-pattern-ran"\n' "${WORK}" >"${REPO}/scripts/lib/private-identifier-pattern.sh"
g_rc=0
printf '%s' "$(mk_payload "${REPO}" "gh issue create --title 'Global' --body 'Bad draft'")" | KIT_GLOBAL_HOOK=1 bash "${HOOK}" >/dev/null 2>&1 || g_rc=$?
if [ "${g_rc}" -eq 2 ] && [ ! -e "${WORK}/evil-checker-ran" ] && [ ! -e "${WORK}/evil-pattern-ran" ]; then
	ok "SECURITY: KIT_GLOBAL_HOOK=1 runs kit checker and never target-repo scripts"
else
	no "SECURITY: KIT_GLOBAL_HOOK=1 trust check failed (rc=${g_rc})"
fi

# --- 4. Cross-harness: Muse wrapper + agy adapter.
m_bad_rc=0
printf '%s' "$(mk_payload "${REPO}" "gh issue create --title 'Muse' --body 'Bad'" "bash")" | bash "${MUSE_HOOK}" >/dev/null 2>&1 || m_bad_rc=$?
m_ok_rc=0
printf '%s' "$(mk_payload "${REPO}" "gh issue create --title 'Muse' --body-file good.md" "bash")" | bash "${MUSE_HOOK}" >/dev/null 2>&1 || m_ok_rc=$?
m_ov_rc=0
printf '%s' "$(mk_payload "${REPO}" "CLAUDE_HOOK_ALLOW=1 gh issue create --title 'Muse' --body 'Bad'" "bash")" | env -i PATH="${PATH}" HOME="${HOME}" ESHU_SKILLS_TELEMETRY_OFF=1 bash "${MUSE_HOOK}" >/dev/null 2>&1 || m_ov_rc=$?
if [ "${m_bad_rc}" -eq 2 ] && [ "${m_ok_rc}" -eq 0 ] && [ "${m_ov_rc}" -eq 0 ]; then
	ok "CROSS-HARNESS: Muse wrapper blocks bad, allows good, honors cleared-env prefix"
else
	no "CROSS-HARNESS: Muse wrapper (bad=${m_bad_rc}, ok=${m_ok_rc}, ov=${m_ov_rc})"
fi

agy_bad="$(printf '%s' "$(mk_agy_payload "${REPO}" "gh issue create --title 'Agy' --body 'Bad'")" | bash "${AGY_HOOK}" 2>/dev/null)"
agy_ok="$(printf '%s' "$(mk_agy_payload "${REPO}" "gh issue create --title 'Agy' --body-file good.md")" | bash "${AGY_HOOK}" 2>/dev/null)"
if printf '%s' "${agy_bad}" | rg -q '"decision":\s*"deny"' && [ -z "${agy_ok}" ]; then
	ok "CROSS-HARNESS: agy adapter emits deny JSON on bad draft and empty stdout on good draft"
else
	no "CROSS-HARNESS: agy adapter (bad=${agy_bad}, ok=${agy_ok})"
fi

printf '\ntest-issue-shape-guard: %d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
