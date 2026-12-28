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
git -C "${repo}" init -q
repo_abs="$(cd "${repo}" && pwd -P)"

plain_dir="${work}/plain-dir"
mkdir -p "${plain_dir}"
plain_abs="$(cd "${plain_dir}" && pwd -P)"

# Build stub `eshu` (logs every invocation to $STUB_LOG) and `eshu-mcp`.
stub_bin="${work}/bin"
only_eshu_bin="${work}/only-eshu"
only_mcp_bin="${work}/only-mcp"
old_eshu_bin="${work}/old-eshu"
fallback_mcp_bin="${work}/fallback-mcp"
empty_bin="${work}/empty"
mkdir -p "${stub_bin}" "${only_eshu_bin}" "${only_mcp_bin}" "${old_eshu_bin}" "${fallback_mcp_bin}" "${empty_bin}"
stub_bin_abs="$(cd "${stub_bin}" && pwd -P)"

cat >"${stub_bin}/eshu" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "local" ] && [ "${2:-}" = "--help" ]; then
	printf 'local subcommand help\n'
	exit 0
fi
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

cat >"${old_eshu_bin}/eshu" <<'EOF'
#!/usr/bin/env bash
printf 'Error: unknown command "local" for "eshu"\n' >&2
exit 1
EOF

chmod +x "${stub_bin}/eshu" "${stub_bin}/eshu-mcp" "${old_eshu_bin}/eshu"
cp "${stub_bin}/eshu" "${only_eshu_bin}/eshu"
cp "${stub_bin}/eshu-mcp" "${only_mcp_bin}/eshu-mcp"
cp "${stub_bin}/eshu-mcp" "${old_eshu_bin}/eshu-mcp"
cp "${stub_bin}/eshu" "${fallback_mcp_bin}/eshu"
cp "${stub_bin}/eshu-mcp" "${fallback_mcp_bin}/eshu-mcp-server"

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

# 4. ESHU_BIN / ESHU_MCP_BIN overrides propagate --binary to hooks and print snippet override note.
log_env="${work}/env.log"
out_env="$(PATH="${empty_bin}:/usr/bin:/bin" ESHU_BIN="${stub_bin}/eshu" ESHU_MCP_BIN="${stub_bin}/eshu-mcp" STUB_LOG="${log_env}" bash "${SETUP}" --worktree "${repo}" --client codex 2>&1)"
rc_env=$?
if [ "${rc_env}" -eq 0 ] &&
	grep -q '\[mcp_servers\.eshu_local\]' <<<"${out_env}" &&
	grep -qx -- "local index --worktree ${repo_abs}" "${log_env}" &&
	grep -qx -- "local hooks install --worktree ${repo_abs} --binary ${stub_bin_abs}/eshu" "${log_env}" &&
	grep -qx -- "local hooks snippet --client codex --worktree ${repo_abs}" "${log_env}" &&
	grep -q -- "command = \"${stub_bin_abs}/eshu\"" <<<"${out_env}" &&
	grep -q -- "ESHU_MCP_BIN = \"${stub_bin_abs}/eshu-mcp\"" <<<"${out_env}"; then
	ok "ESHU_BIN and ESHU_MCP_BIN overrides pass --binary to hooks and print snippet override note"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_env}" "${out_env}" "$(cat "${log_env}" 2>/dev/null || true)" >&2
	no "ESHU_BIN and ESHU_MCP_BIN overrides pass --binary to hooks and print snippet override note"
fi

# 5. Normal run with hooks + snippet (default claude) passes --binary and omits override note when on PATH.
log_norm="${work}/norm.log"
out_norm="$(PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_norm}" bash "${SETUP}" --worktree "${repo}" 2>&1)"
rc_norm=$?
if [ "${rc_norm}" -eq 0 ] &&
	grep -qx -- "local index --worktree ${repo_abs}" "${log_norm}" &&
	grep -qx -- "local hooks install --worktree ${repo_abs} --binary ${stub_bin}/eshu" "${log_norm}" &&
	grep -qx -- "local hooks snippet --client claude --worktree ${repo_abs}" "${log_norm}" &&
	! grep -q -- '--go-typecheck' "${log_norm}" &&
	! grep -q -- '--dry-run' "${log_norm}" &&
	! grep -q 'Non-PATH binary override detected' <<<"${out_norm}" &&
	grep -q '"eshu-local"' <<<"${out_norm}"; then
	ok "normal run indexes, installs hooks with --binary, and prints claude stdio MCP snippet"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_norm}" "${out_norm}" "$(cat "${log_norm}" 2>/dev/null || true)" >&2
	no "normal run indexes, installs hooks with --binary, and prints claude stdio MCP snippet"
fi

# 6. --dry-run skips indexing, passes --dry-run to hooks install, and prints snippet.
log_dry="${work}/dry.log"
out_dry="$(PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_dry}" bash "${SETUP}" --worktree "${repo}" --client antigravity --dry-run --go-typecheck 2>&1)"
rc_dry=$?
if [ "${rc_dry}" -eq 0 ] &&
	! grep -q '^local index ' "${log_dry}" &&
	grep -qx -- "local hooks install --worktree ${repo_abs} --binary ${stub_bin}/eshu --dry-run" "${log_dry}" &&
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
	grep -qx -- "local hooks install --worktree ${repo_abs} --binary ${stub_bin}/eshu" "${log_tc}" &&
	grep -qx -- "local hooks snippet --client claude --worktree ${repo_abs}" "${log_tc}"; then
	ok "--go-typecheck forwards --go-typecheck to eshu local index"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_tc}" "${out_tc}" "$(cat "${log_tc}" 2>/dev/null || true)" >&2
	no "--go-typecheck forwards --go-typecheck to eshu local index"
fi

# 9. Default --worktree resolves git toplevel from a nested subdir and re-runs cleanly with identical invocations.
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
	[ "$(grep -cx -- "local hooks install --worktree ${git_repo_abs} --binary ${stub_bin}/eshu" "${log_idem}")" -eq 2 ] &&
	[ "$(grep -cx -- "local hooks snippet --client claude --worktree ${git_repo_abs}" "${log_idem}")" -eq 2 ]; then
	ok "default --worktree resolves git toplevel from a subdir and re-runs cleanly"
else
	printf 'rc1=%s rc2=%s log:\n%s\n' "${rc_idem1}" "${rc_idem2}" "$(cat "${log_idem}" 2>/dev/null || true)" >&2
	no "default --worktree resolves git toplevel from a subdir and re-runs cleanly"
fi

# 10. Older `eshu` binary lacking `local` subcommand fails in Step 1 with upgrade guidance.
out_old="$(PATH="${old_eshu_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" bash "${SETUP}" --worktree "${repo}" 2>&1)"
rc_old=$?
if [ "${rc_old}" -ne 0 ] &&
	grep -q "does not support the 'local' subcommand" <<<"${out_old}" &&
	grep -q 'eshu-hq/eshu/releases' <<<"${out_old}"; then
	ok "older eshu without local subcommand fails in step 1 with upgrade guidance"
else
	printf 'rc=%s out:\n%s\n' "${rc_old}" "${out_old}" >&2
	no "older eshu without local subcommand fails in step 1 with upgrade guidance"
fi

# 11. Non-git directory skips git hooks cleanly and still indexes and prints MCP snippet.
log_plain="${work}/plain.log"
out_plain="$(PATH="${stub_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_plain}" bash "${SETUP}" --worktree "${plain_dir}" 2>&1)"
rc_plain=$?
if [ "${rc_plain}" -eq 0 ] &&
	grep -qx -- "local index --worktree ${plain_abs}" "${log_plain}" &&
	! grep -q '^local hooks install' "${log_plain}" &&
	grep -qx -- "local hooks snippet --client claude --worktree ${plain_abs}" "${log_plain}" &&
	grep -q 'not a git repository' <<<"${out_plain}" &&
	grep -q '"eshu-local"' <<<"${out_plain}"; then
	ok "non-git worktree skips hooks cleanly and completes index and snippet"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_plain}" "${out_plain}" "$(cat "${log_plain}" 2>/dev/null || true)" >&2
	no "non-git worktree skips hooks cleanly and completes index and snippet"
fi

# 12. Falls back to `eshu-mcp-server` on PATH when `eshu-mcp` is absent without printing override note.
log_fb="${work}/fb.log"
out_fb="$(PATH="${fallback_mcp_bin}:/usr/bin:/bin" ESHU_BIN="" ESHU_MCP_BIN="" STUB_LOG="${log_fb}" bash "${SETUP}" --worktree "${repo}" --dry-run 2>&1)"
rc_fb=$?
if [ "${rc_fb}" -eq 0 ] &&
	grep -q "eshu-mcp: ${fallback_mcp_bin}/eshu-mcp-server" <<<"${out_fb}" &&
	! grep -q 'Non-PATH binary override detected' <<<"${out_fb}" &&
	grep -qx -- "local hooks snippet --client claude --worktree ${repo_abs}" "${log_fb}"; then
	ok "accepts eshu-mcp-server fallback on PATH without override note"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_fb}" "${out_fb}" "$(cat "${log_fb}" 2>/dev/null || true)" >&2
	no "accepts eshu-mcp-server fallback on PATH without override note"
fi

# 13. Relative ESHU_BIN / ESHU_MCP_BIN paths are resolved to absolute paths for hooks and NOTE.
log_rel="${work}/rel.log"
out_rel="$(cd "${work}" && PATH="${empty_bin}:/usr/bin:/bin" ESHU_BIN="bin/eshu" ESHU_MCP_BIN="bin/eshu-mcp" STUB_LOG="${log_rel}" bash "${SETUP}" --worktree "${repo}" --client claude 2>&1)"
rc_rel=$?
if [ "${rc_rel}" -eq 0 ] &&
	grep -qx -- "local hooks install --worktree ${repo_abs} --binary ${stub_bin_abs}/eshu" "${log_rel}" &&
	grep -q -- "\"command\": \"${stub_bin_abs}/eshu\"" <<<"${out_rel}" &&
	grep -q -- "\"ESHU_MCP_BIN\": \"${stub_bin_abs}/eshu-mcp\"" <<<"${out_rel}"; then
	ok "relative ESHU_BIN and ESHU_MCP_BIN resolve to absolute paths for hooks and snippet note"
else
	printf 'rc=%s out:\n%s\nlog:\n%s\n' "${rc_rel}" "${out_rel}" "$(cat "${log_rel}" 2>/dev/null || true)" >&2
	no "relative ESHU_BIN and ESHU_MCP_BIN resolve to absolute paths for hooks and snippet note"
fi

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL setup-local-codegraph: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS setup-local-codegraph: %d checks green\n' "${passed}"
