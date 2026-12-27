#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Hermetic tests for scripts/setup-local-codegraph.sh using stub `eshu` and
# `eshu-mcp` binaries in a temporary directory (zero external dependencies).
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SETUP="${KIT_DIR}/scripts/setup-local-codegraph.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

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

chmod +x "${SETUP}"

repo="${work}/repo"
mkdir -p "${repo}"
repo_abs="$(cd "${repo}" && pwd -P)"

# Build stub `eshu` (logs every invocation to $STUB_LOG) and `eshu-mcp`.
stub_bin="${work}/bin"
only_eshu_bin="${work}/only-eshu"
only_mcp_bin="${work}/only-mcp"
empty_bin="${work}/empty"
mkdir -p "${stub_bin}" "${only_eshu_bin}" "${only_mcp_bin}" "${empty_bin}"

cat >"${stub_bin}/eshu" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${STUB_LOG:-}" ]; then
	printf '%s\n' "$*" >>"${STUB_LOG}"
fi
case "${1:-} ${2:-} ${3:-}" in
"local index "*)
	printf '{"status":"indexed","args":"%s"}\n' "$*"
	;;
"local hooks install")
	printf '{"status":"hooks-ok","args":"%s"}\n' "$*"
	;;
"local hooks snippet")
	client="claude"
	wt="."
	shift 3
	while [ $# -gt 0 ]; do
		case "$1" in
		--client)
			client="$2"
			shift 2
			;;
		--worktree)
			wt="$2"
			shift 2
			;;
		*)
			shift
			;;
		esac
	done
	if [ "${client}" = "codex" ]; then
		printf '[mcp_servers.eshu_local]\ncommand = "eshu"\nargs = ["local", "mcp", "--worktree", "%s"]\n' "${wt}"
	else
		printf '{"mcpServers":{"eshu-local":{"command":"eshu","args":["local","mcp","--worktree","%s"]}}}\n' "${wt}"
	fi
	;;
*)
	printf 'unexpected stub call: %s\n' "$*" >&2
	exit 1
	;;
esac
EOF

cat >"${stub_bin}/eshu-mcp" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

chmod +x "${stub_bin}/eshu" "${stub_bin}/eshu-mcp"
cp "${stub_bin}/eshu" "${only_eshu_bin}/eshu"
cp "${stub_bin}/eshu-mcp" "${only_mcp_bin}/eshu-mcp"

# 1. --help prints usage and exits 0 even with empty PATH (no binaries needed).
help_out="$(PATH="${empty_bin}:/usr/bin:/bin" bash "${SETUP}" --help 2>&1)"
rc=$?
if [ "${rc}" -eq 0 ] &&
	grep -q -- '--worktree' <<<"${help_out}" &&
	grep -q -- '--client' <<<"${help_out}" &&
	grep -q -- '--go-typecheck' <<<"${help_out}" &&
	grep -q -- '--no-hooks' <<<"${help_out}" &&
	grep -q -- '--dry-run' <<<"${help_out}"; then
	ok "--help prints all flags and exits 0 without binaries"
else
	printf 'rc=%s out:\n%s\n' "${rc}" "${help_out}" >&2
	no "--help prints all flags and exits 0 without binaries"
fi

# 2. Invalid flags, bad client, and missing worktree fail cleanly.
bad_rc=0
bash "${SETUP}" --bogus >/dev/null 2>&1 || bad_rc=$((bad_rc + 1))
bash "${SETUP}" --client invalid --worktree "${repo}" >/dev/null 2>&1 || bad_rc=$((bad_rc + 1))
bash "${SETUP}" --worktree "${work}/does-not-exist" >/dev/null 2>&1 || bad_rc=$((bad_rc + 1))
bash "${SETUP}" --worktree >/dev/null 2>&1 || bad_rc=$((bad_rc + 1))
if [ "${bad_rc}" -eq 4 ]; then
	ok "rejects unknown flags, unsupported --client, missing flag value, and nonexistent worktree"
else
	no "rejects unknown flags, unsupported --client, missing flag value, and nonexistent worktree (failed=${bad_rc}/4)"
fi

# 3. Missing binaries fail with clear install guidance naming ESHU_BIN / ESHU_MCP_BIN.
out_no_eshu="$(PATH="${only_mcp_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" bash "${SETUP}" --worktree "${repo}" 2>&1)"
rc_no_eshu=$?
out_no_mcp="$(PATH="${only_eshu_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" bash "${SETUP}" --worktree "${repo}" 2>&1)"
rc_no_mcp=$?
out_no_both="$(PATH="${empty_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" bash "${SETUP}" --worktree "${repo}" 2>&1)"
rc_no_both=$?
if [ "${rc_no_eshu}" -ne 0 ] && grep -q 'ESHU_BIN' <<<"${out_no_eshu}" &&
	[ "${rc_no_mcp}" -ne 0 ] && grep -q 'ESHU_MCP_BIN' <<<"${out_no_mcp}" &&
	[ "${rc_no_both}" -ne 0 ] && grep -q 'eshu-hq/eshu' <<<"${out_no_both}" && grep -q 'eshu-hq/eshu-mcp' <<<"${out_no_both}"; then
	ok "missing eshu or eshu-mcp fails non-zero with install guidance"
else
	printf 'no_eshu(%s): %s\nno_mcp(%s): %s\nno_both(%s): %s\n' \
		"${rc_no_eshu}" "${out_no_eshu}" "${rc_no_mcp}" "${out_no_mcp}" "${rc_no_both}" "${out_no_both}" >&2
	no "missing eshu or eshu-mcp fails non-zero with install guidance"
fi

# 4. ESHU_BIN / ESHU_MCP_BIN overrides succeed even when PATH lacks both.
log_env="${work}/env.log"
out_env="$(PATH="${empty_bin}:/usr/bin:/bin" ESHU_BIN="${stub_bin}/eshu" ESHU_MCP_BIN="${stub_bin}/eshu-mcp" STUB_LOG="${log_env}" bash "${SETUP}" --worktree "${repo}" --client codex 2>&1)"
rc_env=$?
if [ "${rc_env}" -eq 0 ] &&
	grep -q '\[mcp_servers\.eshu_local\]' <<<"${out_env}" &&
	grep -q -- "local index --worktree ${repo_abs}" "${log_env}" &&
	grep -q -- "local hooks install --worktree ${repo_abs}" "${log_env}" &&
	grep -q -- "local hooks snippet --client codex --worktree ${repo_abs}" "${log_env}"; then
	ok "ESHU_BIN and ESHU_MCP_BIN overrides work without binaries on PATH"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_env}" "${out_env}" "$(cat "${log_env}" 2>/dev/null || true)" >&2
	no "ESHU_BIN and ESHU_MCP_BIN overrides work without binaries on PATH"
fi

# 5. Normal run with hooks + snippet (default claude + antigravity) does not pass --go-typecheck or --dry-run.
log_norm="${work}/norm.log"
out_norm="$(PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_norm}" bash "${SETUP}" --worktree "${repo}" 2>&1)"
rc_norm=$?
if [ "${rc_norm}" -eq 0 ] &&
	grep -qx -- "local index --worktree ${repo_abs}" "${log_norm}" &&
	grep -qx -- "local hooks install --worktree ${repo_abs}" "${log_norm}" &&
	grep -qx -- "local hooks snippet --client claude --worktree ${repo_abs}" "${log_norm}" &&
	! grep -q -- '--go-typecheck' "${log_norm}" &&
	! grep -q -- '--dry-run' "${log_norm}" &&
	grep -q '"eshu-local"' <<<"${out_norm}" &&
	grep -q -- '--surface core_router --shape structured --compact=true --auto-index=true' <<<"${out_norm}"; then
	ok "normal run indexes, installs hooks, and prints claude stdio MCP snippet"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_norm}" "${out_norm}" "$(cat "${log_norm}" 2>/dev/null || true)" >&2
	no "normal run indexes, installs hooks, and prints claude stdio MCP snippet"
fi

# 6. --dry-run skips indexing, passes --dry-run to hooks install, and prints snippet.
log_dry="${work}/dry.log"
out_dry="$(PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_dry}" bash "${SETUP}" --worktree "${repo}" --client antigravity --dry-run --go-typecheck 2>&1)"
rc_dry=$?
if [ "${rc_dry}" -eq 0 ] &&
	! grep -q '^local index ' "${log_dry}" &&
	grep -qx -- "local hooks install --worktree ${repo_abs} --dry-run" "${log_dry}" &&
	grep -qx -- "local hooks snippet --client antigravity --worktree ${repo_abs}" "${log_dry}" &&
	grep -q '\[dry-run\] would run:.*local index --worktree.*--go-typecheck' <<<"${out_dry}" &&
	grep -q '"eshu-local"' <<<"${out_dry}"; then
	ok "--dry-run skips index, runs hooks install --dry-run, and prints snippet"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_dry}" "${out_dry}" "$(cat "${log_dry}" 2>/dev/null || true)" >&2
	no "--dry-run skips index, runs hooks install --dry-run, and prints snippet"
fi

# 7. --no-hooks indexes and prints snippet while skipping hooks install.
log_nohooks="${work}/nohooks.log"
out_nohooks="$(PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_nohooks}" bash "${SETUP}" --worktree "${repo}" --no-hooks 2>&1)"
rc_nohooks=$?
if [ "${rc_nohooks}" -eq 0 ] &&
	grep -qx -- "local index --worktree ${repo_abs}" "${log_nohooks}" &&
	! grep -q '^local hooks install' "${log_nohooks}" &&
	grep -qx -- "local hooks snippet --client claude --worktree ${repo_abs}" "${log_nohooks}" &&
	grep -q 'Skipped (--no-hooks)' <<<"${out_nohooks}"; then
	ok "--no-hooks indexes and prints snippet while skipping hooks install"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_nohooks}" "${out_nohooks}" "$(cat "${log_nohooks}" 2>/dev/null || true)" >&2
	no "--no-hooks indexes and prints snippet while skipping hooks install"
fi

# 8. --go-typecheck passes --go-typecheck to `eshu local index`.
log_tc="${work}/tc.log"
out_tc="$(PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_tc}" bash "${SETUP}" --worktree "${repo}" --go-typecheck 2>&1)"
rc_tc=$?
if [ "${rc_tc}" -eq 0 ] &&
	grep -qx -- "local index --worktree ${repo_abs} --go-typecheck" "${log_tc}" &&
	grep -qx -- "local hooks install --worktree ${repo_abs}" "${log_tc}" &&
	grep -qx -- "local hooks snippet --client claude --worktree ${repo_abs}" "${log_tc}"; then
	ok "--go-typecheck forwards --go-typecheck to eshu local index"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_tc}" "${out_tc}" "$(cat "${log_tc}" 2>/dev/null || true)" >&2
	no "--go-typecheck forwards --go-typecheck to eshu local index"
fi

# 9. Default --worktree resolves git toplevel from a nested subdir and re-runs idempotently.
git_repo="${work}/git-repo"
mkdir -p "${git_repo}/sub/dir"
git -C "${git_repo}" init -q
git_repo_abs="$(cd "${git_repo}" && pwd -P)"
log_idem="${work}/idem.log"
rc_idem1=0
rc_idem2=0
(cd "${git_repo}/sub/dir" && PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_idem}" bash "${SETUP}" >/dev/null 2>&1) || rc_idem1=$?
(cd "${git_repo}/sub/dir" && PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_idem}" bash "${SETUP}" >/dev/null 2>&1) || rc_idem2=$?
if [ "${rc_idem1}" -eq 0 ] && [ "${rc_idem2}" -eq 0 ] &&
	[ "$(grep -cx -- "local index --worktree ${git_repo_abs}" "${log_idem}")" -eq 2 ] &&
	[ "$(grep -cx -- "local hooks install --worktree ${git_repo_abs}" "${log_idem}")" -eq 2 ] &&
	[ "$(grep -cx -- "local hooks snippet --client claude --worktree ${git_repo_abs}" "${log_idem}")" -eq 2 ]; then
	ok "default --worktree resolves git toplevel from a subdir and re-runs idempotently"
else
	printf 'rc1=%s rc2=%s log:\n%s\n' "${rc_idem1}" "${rc_idem2}" "$(cat "${log_idem}" 2>/dev/null || true)" >&2
	no "default --worktree resolves git toplevel from a subdir and re-runs idempotently"
fi

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL setup-local-codegraph: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS setup-local-codegraph: %d checks green\n' "${passed}"
