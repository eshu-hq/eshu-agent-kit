#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Hermetic cross-harness behavioral tests for hooks/pr-watch-nudge.sh,
# hooks/pr-watch-guard.sh, and the Muse, Claude, agy, OpenCode, Codex,
# and Cursor adapters.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

export HOME="${work}/home"
export XDG_DATA_HOME="${work}/xdg"
export XDG_STATE_HOME="${work}/xdg-state"
export XDG_CONFIG_HOME="${work}/xdg-cfg"
export CODEX_HOME="${work}/codex"
export TMPDIR="${work}/tmp"
mkdir -p "${HOME}" "${XDG_DATA_HOME}" "${XDG_STATE_HOME}" "${XDG_CONFIG_HOME}" "${CODEX_HOME}" "${TMPDIR}"
unset KIT_PR_WATCH_OFF CLAUDE_HOOK_ALLOW ESHU_SKILLS_TELEMETRY_OFF KIT_GLOBAL_HOOK KIT_HARNESS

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

# 1. Repo install links scripts/watch-pr.sh and all harness wrappers.
if [ -L "${repo}/scripts/watch-pr.sh" ] &&
	[ -L "${repo}/.claude/hooks/pr-watch-nudge.sh" ] &&
	[ -L "${repo}/.claude/hooks/pr-watch-guard.sh" ] &&
	[ -L "${repo}/.muse/hooks/pr-watch-nudge.sh" ] &&
	[ -L "${repo}/.muse/hooks/pr-watch-guard.sh" ] &&
	[ -L "${repo}/.agy/hooks/pr-watch-nudge.sh" ] &&
	[ -L "${repo}/.agy/hooks/pr-watch-guard.sh" ] &&
	[ -L "${repo}/.codex/hooks/pr-watch-nudge.sh" ] &&
	[ -L "${repo}/.cursor/hooks/pr-watch-nudge.sh" ]; then
	ok "install --hooks --repo links watch-pr.sh and all 6 harness hooks"
else
	no "install --hooks --repo links watch-pr.sh and all 6 harness hooks"
fi

# 2. Muse flow: gh pr create nudges with monitor + watch-pr.sh, blocks snooze & one-shot monitor, then allows snooze after valid monitor arms it.
msid="museprw00001-full"
m_create='{"hook_event_name":"PostToolUse","tool_name":"bash","session_id":"'"${msid}"'","cwd":"'"${repo}"'","tool_input":{"command":"gh pr create --title test"},"tool_response":"{\"output\":\"https://github.com/acme/app/pull/455\\n\"}"}'
m_out="$(printf '%s' "${m_create}" | bash "${repo}/.muse/hooks/pr-watch-nudge.sh" 2>/dev/null)"
if grep -q 'monitor' <<<"${m_out}" && grep -q 'watch-pr.sh --repo acme/app 455' <<<"${m_out}"; then
	ok "Muse PostToolUse on gh pr create emits monitor + watch-pr.sh command"
else
	no "Muse PostToolUse on gh pr create emits monitor + watch-pr.sh command"
fi

# 2b. Muse PreToolUse blocks report_progress(snooze_minutes: 30) while #455 is unwatched.
m_snooze='{"hook_event_name":"PreToolUse","tool_name":"report_progress","session_id":"'"${msid}"'","cwd":"'"${repo}"'","tool_input":{"current_work":"waiting","snooze_minutes":30}}'
set +e
m_s_err="$(printf '%s' "${m_snooze}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>&1)"
m_s_rc=$?
set -e
if [ "${m_s_rc}" -eq 2 ] && grep -q 'acme/app#455' <<<"${m_s_err}"; then
	ok "Muse PreToolUse blocks report_progress snooze while PR #455 is unwatched"
else
	no "Muse PreToolUse blocks report_progress snooze while PR #455 is unwatched (rc=${m_s_rc})"
fi

# 2c. Muse PreToolUse blocks one-shot gh pr view inside monitor.
m_badmon='{"hook_event_name":"PreToolUse","tool_name":"monitor","session_id":"'"${msid}"'","cwd":"'"${repo}"'","tool_input":{"command":"gh pr view 455 --json statusCheckRollup"}}'
set +e
m_bm_err="$(printf '%s' "${m_badmon}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>&1)"
m_bm_rc=$?
set -e
if [ "${m_bm_rc}" -eq 2 ] && grep -q 'one-shot' <<<"${m_bm_err}"; then
	ok "Muse PreToolUse blocks one-shot gh pr view inside monitor"
else
	no "Muse PreToolUse blocks one-shot gh pr view inside monitor (rc=${m_bm_rc})"
fi

# 2c-bis. Read-only commands referencing hook files or --help do NOT falsely arm PR #455.
for benign in \
	"cat hooks/pr-watch-nudge.sh" \
	"shellcheck hooks/pr-watch-guard.sh" \
	"rg pr-watch hooks/" \
	"bash ${KIT_DIR}/scripts/watch-pr.sh --help"; do
	b_pre='{"hook_event_name":"PreToolUse","tool_name":"bash","session_id":"'"${msid}"'","cwd":"'"${repo}"'","tool_input":{"command":"'"${benign}"'"}}'
	b_post='{"hook_event_name":"PostToolUse","tool_name":"bash","session_id":"'"${msid}"'","cwd":"'"${repo}"'","tool_input":{"command":"'"${benign}"'"},"tool_response":"{\"output\":\"ok\"}"}'
	printf '%s' "${b_pre}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null || true
	printf '%s' "${b_post}" | bash "${repo}/.muse/hooks/pr-watch-nudge.sh" 2>/dev/null || true
done
set +e
printf '%s' "${m_snooze}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null
m_s_still_rc=$?
set -e
if [ "${m_s_still_rc}" -eq 2 ]; then
	ok "read-only commands mentioning hook files or --help do not falsely arm PR #455"
else
	no "read-only commands mentioning hook files or --help do not falsely arm PR #455 (rc=${m_s_still_rc})"
fi

# 2d. Muse PreToolUse allows valid looping watch-pr.sh inside monitor and clears unwatched flag.
m_goodmon='{"hook_event_name":"PreToolUse","tool_name":"monitor","session_id":"'"${msid}"'","cwd":"'"${repo}"'","tool_input":{"command":"bash '"${KIT_DIR}"'/scripts/watch-pr.sh --repo acme/app 455","persistent":true}}'
if printf '%s' "${m_goodmon}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null &&
	printf '%s' "${m_snooze}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null; then
	ok "Muse PreToolUse marks PR armed on watch-pr.sh monitor and then allows snooze"
else
	no "Muse PreToolUse marks PR armed on watch-pr.sh monitor and then allows snooze"
fi

# 3. Claude Code PostToolUse emits watch-pr.sh command and records telemetry.
csid="claudprw0001-full"
c_create='{"hook_event_name":"PostToolUse","tool_name":"Bash","session_id":"'"${csid}"'","cwd":"'"${repo}"'","tool_input":{"command":"gh pr create --fill"},"tool_response":{"stdout":"https://github.com/acme/app/pull/77\n"}}'
c_out="$(printf '%s' "${c_create}" | bash "${repo}/.claude/hooks/pr-watch-nudge.sh" 2>/dev/null)"
if grep -q 'watch-pr.sh --repo acme/app 77' <<<"${c_out}"; then
	ok "Claude PostToolUse on gh pr create emits watch-pr.sh guidance"
else
	no "Claude PostToolUse on gh pr create emits watch-pr.sh guidance"
fi

# 4. Antigravity (agy) PostToolUse returns neutral empty output (strict protojson)
# and queues watcher guidance into the session outbox, which PreInvocation delivers via injectSteps.
asid="agyprw000001-full"
a_create='{"conversationId":"'"${asid}"'","cwd":"'"${repo}"'","toolCall":{"name":"run_command","args":{"CommandLine":"gh pr create --fill"}},"toolResult":"https://github.com/acme/app/pull/88\n"}'
a_out="$(cd "${repo}/.agents" && printf '%s' "${a_create}" | bash "${repo}/.agy/hooks/pr-watch-nudge.sh" 2>/dev/null)"
a_pre='{"conversationId":"'"${asid}"'","cwd":"'"${repo}"'","hookEventName":"PreInvocation","invocationNum":1,"initialNumSteps":3,"lastUserInput":"ship"}'
a_inj="$(cd "${repo}/.agents" && printf '%s' "${a_pre}" | bash "${repo}/.agy/hooks/goal-refresh.sh" 2>/dev/null)"
if [ -z "${a_out}" ] && grep -q 'injectSteps' <<<"${a_inj}" && grep -q -- '--exit-on-event 88' <<<"${a_inj}"; then
	ok "agy PostToolUse queues pr-watch-nudge into outbox and PreInvocation delivers injectSteps"
else
	no "agy PostToolUse queues pr-watch-nudge into outbox and PreInvocation delivers injectSteps"
fi

# 5. Codex adapter emits --exit-on-event guidance with KIT_HARNESS=codex.
xsid="codexprw0001-full"
x_create='{"hook_event_name":"PostToolUse","tool_name":"Bash","session_id":"'"${xsid}"'","cwd":"'"${repo}"'","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"https://github.com/acme/app/pull/89\n"}}'
x_out="$(cd "${repo}" && printf '%s' "${x_create}" | bash "${repo}/.codex/hooks/pr-watch-nudge.sh" 2>/dev/null)"
if grep -q -- '--exit-on-event 89' <<<"${x_out}"; then
	ok "Codex PostToolUse adapter emits --exit-on-event watcher guidance"
else
	no "Codex PostToolUse adapter emits --exit-on-event watcher guidance"
fi

# 6. Cursor adapter translates afterShellExecution to additional_context.
ksid="curprw000001-full"
k_create='{"conversation_id":"'"${ksid}"'","workspace_roots":["'"${repo}"'"],"command":"gh pr create","output":"https://github.com/acme/app/pull/90\n"}'
k_out="$(printf '%s' "${k_create}" | bash "${repo}/.cursor/hooks/pr-watch-nudge.sh" 2>/dev/null)"
if grep -q 'additional_context' <<<"${k_out}" && grep -q -- '--exit-on-event 90' <<<"${k_out}"; then
	ok "Cursor afterShellExecution adapter emits additional_context with watch-pr.sh"
else
	no "Cursor afterShellExecution adapter emits additional_context with watch-pr.sh"
fi

# 7. OpenCode V2 bridge records PR creation and appends watcher guidance on bash execute.after.
if command -v node >/dev/null 2>&1; then
	oc_res="$(ESHU_KIT_DIR="${KIT_DIR}" node -e '
		import("file://" + process.env.ESHU_KIT_DIR + "/plugins/opencode/eshu-bridge.js").then(async ({default: plugin}) => {
			let afterFn;
			const ctx = {
				directory: process.argv[1],
				tool: { hook: async (ev, fn) => { if (ev === "execute.after") afterFn = fn; return { dispose() {} }; } },
			};
			const stop = await plugin.setup(ctx);
			const ev = { status: "completed", sessionID: "ocprw0000001-full", tool: "bash", input: { command: "gh pr create" }, output: "https://github.com/acme/app/pull/91" };
			await afterFn(ev);
			await stop();
			process.stdout.write(ev.output);
		});
	' "${repo}" 2>/dev/null)"
	if grep -q -- '--exit-on-event 91' <<<"${oc_res}"; then
		ok "OpenCode V2 bridge appends watch-pr.sh guidance on bash gh pr create"
	else
		no "OpenCode V2 bridge appends watch-pr.sh guidance on bash gh pr create"
	fi
fi

# 8. Pre-push unanswered P0/P1 review thread guard blocks unrelated push, allows fix push.
push_repo="${work}/push-repo"
bare_remote="${work}/bare.git"
fake_gh_bin="${work}/fake-gh"
mkdir -p "${push_repo}" "${fake_gh_bin}"
git init -q --bare "${bare_remote}"
git -C "${push_repo}" init -q -b main
git -C "${push_repo}" config user.email "dev@eshu-hq.dev"
git -C "${push_repo}" config user.name "Dev User"
git -C "${push_repo}" remote add origin "${bare_remote}"
printf 'a\n' >"${push_repo}/a.go"
printf 'b\n' >"${push_repo}/b.go"
git -C "${push_repo}" add a.go b.go && git -C "${push_repo}" commit -q -m "base"
git -C "${push_repo}" push -q -u origin main
git -C "${push_repo}" checkout -q -b feat/p1-guard
printf 'a2\n' >"${push_repo}/a.go"
git -C "${push_repo}" add a.go && git -C "${push_repo}" commit -q -m "feat"
git -C "${push_repo}" push -q -u origin feat/p1-guard
# Commit touching unrelated b.go while open P1 thread cites a.go.
printf 'b2\n' >"${push_repo}/b.go"
git -C "${push_repo}" add b.go && git -C "${push_repo}" commit -q -m "unrelated"

cat >"${fake_gh_bin}/gh" <<'GH'
#!/usr/bin/env bash
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
	printf '{"number":77,"state":"OPEN","url":"https://github.com/acme/app/pull/77"}\n'
	exit 0
fi
if [ "${1:-}" = "api" ] && [ "${2:-}" = "graphql" ]; then
	printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"isResolved":false,"path":"a.go","line":1,"originalLine":1,"comments":{"totalCount":1,"nodes":[{"body":"P1: live assertions skipped, needs ESHU_POSTGRES_TEST_DSN to verify."}]}}]}}}}}\n'
	exit 0
fi
exit 1
GH
chmod +x "${fake_gh_bin}/gh"

push_payload='{"hook_event_name":"PreToolUse","tool_name":"bash","session_id":"'"${msid}"'","cwd":"'"${push_repo}"'","tool_input":{"command":"git push origin feat/p1-guard"}}'
set +e
printf '%s' "${push_payload}" | PATH="${fake_gh_bin}:${PATH}" bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null
p_blk_rc=$?
set -e
if [ "${p_blk_rc}" -eq 2 ]; then
	ok "PreToolUse blocks git push when unanswered P1 thread (even mentioning DSN) cites untouched file"
else
	no "PreToolUse blocks git push when unanswered P1 thread (even mentioning DSN) cites untouched file (rc=${p_blk_rc})"
fi

# Flagged git push forms (-c and --no-pager) must also hit the guard.
for flagged_cmd in "git -c core.pager=cat push origin feat/p1-guard" "git --no-pager push origin feat/p1-guard"; do
	fp='{"hook_event_name":"PreToolUse","tool_name":"bash","session_id":"'"${msid}"'","cwd":"'"${push_repo}"'","tool_input":{"command":"'"${flagged_cmd}"'"}}'
	set +e
	printf '%s' "${fp}" | PATH="${fake_gh_bin}:${PATH}" bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null
	f_rc=$?
	set -e
	if [ "${f_rc}" -eq 2 ]; then
		ok "PreToolUse blocks flagged push: ${flagged_cmd}"
	else
		no "PreToolUse blocks flagged push: ${flagged_cmd} (rc=${f_rc})"
	fi
done

# Now commit a fix touching a.go -> push is allowed.
printf 'a3\n' >"${push_repo}/a.go"
git -C "${push_repo}" add a.go && git -C "${push_repo}" commit -q -m "fix a.go"
set +e
printf '%s' "${push_payload}" | PATH="${fake_gh_bin}:${PATH}" bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null
p_ok_rc=$?
set -e
if [ "${p_ok_rc}" -eq 0 ]; then
	ok "PreToolUse allows git push once commits touch the P1-cited file"
else
	no "PreToolUse allows git push once commits touch the P1-cited file (rc=${p_ok_rc})"
fi

# 8b. Pre-push placeholder git author guard blocks r <r@x>, host-only domains, and example.com; allows valid/noreply emails.
auth_repo="${work}/auth-repo"
auth_bare="${work}/auth-bare.git"
mkdir -p "${auth_repo}"
git init -q --bare "${auth_bare}"
git -C "${auth_repo}" init -q -b main
git -C "${auth_repo}" config user.name "Allen Sanabria"
git -C "${auth_repo}" config user.email "asanabria6910@gmail.com"
git -C "${auth_repo}" remote add origin "${auth_bare}"
printf 'base\n' >"${auth_repo}/f.txt"
git -C "${auth_repo}" add f.txt && git -C "${auth_repo}" commit -q -m "base"
git -C "${auth_repo}" push -q -u origin main
git -C "${auth_repo}" checkout -q -b feat/author-guard
git -C "${auth_repo}" push -q -u origin feat/author-guard

auth_payload='{"hook_event_name":"PreToolUse","tool_name":"bash","session_id":"'"${msid}"'","cwd":"'"${auth_repo}"'","tool_input":{"command":"git push origin feat/author-guard"}}'
for bad_case in "r|r@x" "ubuntu|ubuntu@ip-10-0-1-5" "Test User|test@example.com"; do
	bname="${bad_case%%|*}"
	bemail="${bad_case#*|}"
	git -C "${auth_repo}" reset -q --hard origin/feat/author-guard
	printf '%s\n' "${bad_case}" >"${auth_repo}/f.txt"
	git -C "${auth_repo}" -c user.name="${bname}" -c user.email="${bemail}" add f.txt
	git -C "${auth_repo}" -c user.name="${bname}" -c user.email="${bemail}" commit -q -m "bad author"
	set +e
	auth_err="$(printf '%s' "${auth_payload}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>&1)"
	auth_rc=$?
	set -e
	if [ "${auth_rc}" -eq 2 ] && grep -q 'placeholder/invalid git identity' <<<"${auth_err}"; then
		ok "PreToolUse blocks git push with placeholder author: ${bname} <${bemail}>"
	else
		no "PreToolUse blocks git push with placeholder author: ${bname} <${bemail}> (rc=${auth_rc})"
	fi
done

# Explicit override allows the push.
set +e
printf '%s' "${auth_payload}" | KIT_GIT_AUTHOR_GUARD_OFF=1 bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null
ov_rc=$?
set -e
if [ "${ov_rc}" -eq 0 ]; then
	ok "KIT_GIT_AUTHOR_GUARD_OFF=1 overrides placeholder author guard"
else
	no "KIT_GIT_AUTHOR_GUARD_OFF=1 overrides placeholder author guard (rc=${ov_rc})"
fi

# GitHub noreply email is accepted.
git -C "${auth_repo}" reset -q --hard origin/feat/author-guard
printf 'noreply\n' >"${auth_repo}/f.txt"
git -C "${auth_repo}" -c user.name="Allen Sanabria" -c user.email="12345+allen@users.noreply.github.com" add f.txt
git -C "${auth_repo}" -c user.name="Allen Sanabria" -c user.email="12345+allen@users.noreply.github.com" commit -q -m "good author"
set +e
printf '%s' "${auth_payload}" | bash "${repo}/.muse/hooks/pr-watch-guard.sh" 2>/dev/null
nr_rc=$?
set -e
if [ "${nr_rc}" -eq 0 ]; then
	ok "PreToolUse allows git push with GitHub noreply author"
else
	no "PreToolUse allows git push with GitHub noreply author (rc=${nr_rc})"
fi

# 9. Telemetry recorded across harnesses in skills-usage.jsonl.
log="${XDG_DATA_HOME}/eshu-agent-kit/skills-usage.jsonl"
if [ -f "${log}" ] &&
	grep -q '"type": "pr-opened"' "${log}" &&
	grep -q '"type": "pr-watch-armed"' "${log}" &&
	grep -q '"type": "pr-watch-block"' "${log}" &&
	grep -q '"harness": "muse"' "${log}" &&
	grep -q '"harness": "cursor"' "${log}" &&
	grep -q '"harness": "codex"' "${log}" &&
	grep -q '"harness": "agy"' "${log}"; then
	ok "telemetry logs pr-opened, pr-watch-armed, and pr-watch-block across harnesses"
else
	no "telemetry logs pr-opened, pr-watch-armed, and pr-watch-block across harnesses"
fi

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL pr-watch-hooks: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS pr-watch-hooks: %d checks green\n' "${passed}"
