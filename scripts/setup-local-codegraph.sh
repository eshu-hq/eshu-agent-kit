#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# scripts/setup-local-codegraph.sh - Repeatable onboarding for Eshu's
# zero-Docker embedded SQLite local code graph on a developer or agent machine.
#
# Steps (idempotent, non-destructive):
#   1. Verify `eshu` and `eshu-mcp` binaries (PATH or ESHU_BIN / ESHU_MCP_BIN).
#   2. Index the worktree with `eshu local index` (plus `--go-typecheck` opt-in).
#   3. Install git auto-refresh hooks via `eshu local hooks install` (unless `--no-hooks`).
#   4. Print the ready-to-paste stdio MCP config via `eshu local hooks snippet`.
#
# Usage:
#   setup-local-codegraph.sh [--worktree <dir>] [--client claude|codex|antigravity]
#                            [--go-typecheck] [--no-hooks] [--dry-run] [--help]
#
# Environment:
#   ESHU_BIN      Override path or command name for the `eshu` binary.
#   ESHU_MCP_BIN  Override path or command name for the `eshu-mcp` binary.
set -euo pipefail

usage() {
	cat <<'EOF'
Usage:
  setup-local-codegraph.sh [--worktree <dir>] [--client claude|codex|antigravity]
                           [--go-typecheck] [--no-hooks] [--dry-run] [--help]

Options:
  --worktree <dir>      Target git worktree or directory (default: git toplevel or cwd)
  --client <name>       MCP client snippet format: claude, codex, or antigravity (default: claude)
  --go-typecheck        Opt in to compiler-exact Go analysis during `eshu local index`
  --no-hooks            Skip installing post-commit/post-checkout auto-refresh git hooks
  --dry-run             Skip indexing, pass `--dry-run` to hooks install, and print the snippet
  -h, --help            Show this help text and exit

Environment:
  ESHU_BIN              Explicit path or command name for `eshu` (default: `eshu` on PATH)
  ESHU_MCP_BIN          Explicit path or command name for `eshu-mcp` (default: `eshu-mcp` or `eshu-mcp-server` on PATH)
EOF
}

need_val() {
	if [ "$2" -lt 2 ] || [ -z "${3:-}" ]; then
		printf 'setup-local-codegraph.sh: %s requires a value\n' "$1" >&2
		usage >&2
		exit 2
	fi
}

resolve_bin() {
	local override="$1" fallback="$2" candidate="" dir=""
	if [ -n "${override}" ]; then
		case "${override}" in
		*/*)
			if [ -f "${override}" ] && [ -x "${override}" ]; then
				dir="$(cd "$(dirname "${override}")" && pwd -P)"
				printf '%s/%s\n' "${dir%/}" "$(basename "${override}")"
				return 0
			fi
			return 1
			;;
		*)
			candidate="$(command -v "${override}" 2>/dev/null || true)"
			if [ -n "${candidate}" ] && [ -x "${candidate}" ]; then
				printf '%s\n' "${candidate}"
				return 0
			fi
			return 1
			;;
		esac
	fi

	candidate="$(command -v "${fallback}" 2>/dev/null || true)"
	if [ -n "${candidate}" ] && [ -x "${candidate}" ]; then
		printf '%s\n' "${candidate}"
		return 0
	fi
	return 1
}

escape_quoted() {
	local s="$1"
	s="${s//\\/\\\\}"
	s="${s//\"/\\\"}"
	printf '%s' "${s}"
}

worktree=""
client="claude"
go_typecheck=0
no_hooks=0
dry_run=0

while [ $# -gt 0 ]; do
	case "$1" in
	--worktree)
		need_val "$1" "$#" "${2:-}"
		worktree="$2"
		shift 2
		;;
	--worktree=*)
		worktree="${1#--worktree=}"
		if [ -z "${worktree}" ]; then
			printf 'setup-local-codegraph.sh: --worktree requires a value\n' >&2
			usage >&2
			exit 2
		fi
		shift
		;;
	--client)
		need_val "$1" "$#" "${2:-}"
		client="$2"
		shift 2
		;;
	--client=*)
		client="${1#--client=}"
		if [ -z "${client}" ]; then
			printf 'setup-local-codegraph.sh: --client requires a value\n' >&2
			usage >&2
			exit 2
		fi
		shift
		;;
	--go-typecheck)
		go_typecheck=1
		shift
		;;
	--no-hooks)
		no_hooks=1
		shift
		;;
	--dry-run)
		dry_run=1
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		printf 'setup-local-codegraph.sh: unknown argument: %s\n' "$1" >&2
		usage >&2
		exit 2
		;;
	esac
done

case "${client}" in
claude | codex | antigravity) ;;
*)
	printf 'setup-local-codegraph.sh: unsupported --client %q (want claude, codex, or antigravity)\n' "${client}" >&2
	exit 2
	;;
esac

if [ -z "${worktree}" ]; then
	worktree="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
fi

if [ ! -d "${worktree}" ]; then
	printf 'setup-local-codegraph.sh: worktree directory not found: %s\n' "${worktree}" >&2
	exit 1
fi
worktree_abs="$(cd "${worktree}" && pwd -P)"

# Step 1: Verify `eshu` (with `local` subcommand) and `eshu-mcp` binaries.
missing_bins=()
eshu_bin=""
eshu_mcp_bin=""

if ! eshu_bin="$(resolve_bin "${ESHU_BIN:-}" "eshu")"; then
	missing_bins+=("eshu (checked ESHU_BIN='${ESHU_BIN:-}' and PATH)")
fi
if [ -n "${ESHU_MCP_BIN:-}" ]; then
	if ! eshu_mcp_bin="$(resolve_bin "${ESHU_MCP_BIN}" "eshu-mcp")"; then
		missing_bins+=("eshu-mcp (checked ESHU_MCP_BIN='${ESHU_MCP_BIN}')")
	fi
else
	if ! eshu_mcp_bin="$(resolve_bin "" "eshu-mcp")" &&
		! eshu_mcp_bin="$(resolve_bin "" "eshu-mcp-server")"; then
		missing_bins+=("eshu-mcp (checked ESHU_MCP_BIN='' and PATH for eshu-mcp / eshu-mcp-server)")
	fi
fi

if [ "${#missing_bins[@]}" -gt 0 ]; then
	printf 'setup-local-codegraph.sh: missing required binary:\n' >&2
	for item in "${missing_bins[@]}"; do
		printf '  - %s\n' "${item}" >&2
	done
	cat >&2 <<'EOF'

Install `eshu` and `eshu-mcp` on PATH (or set ESHU_BIN / ESHU_MCP_BIN):
  - Releases: https://github.com/eshu-hq/eshu/releases and https://github.com/eshu-hq/eshu-mcp/releases
  - From source:
      (cd /path/to/eshu/go && CGO_ENABLED=0 go install ./cmd/eshu)
      (cd /path/to/eshu-mcp && CGO_ENABLED=0 go install ./cmd/eshu-mcp)
EOF
	exit 1
fi

if ! "${eshu_bin}" local --help >/dev/null 2>&1; then
	cat >&2 <<EOF
setup-local-codegraph.sh: '${eshu_bin}' does not support the 'local' subcommand.
Upgrade to an eshu release with local SQLite code-graph support:
  - Releases: https://github.com/eshu-hq/eshu/releases
  - From source:
      (cd /path/to/eshu/go && CGO_ENABLED=0 go install ./cmd/eshu)
EOF
	exit 1
fi

is_git_repo=0
if git -C "${worktree_abs}" rev-parse --git-dir >/dev/null 2>&1; then
	is_git_repo=1
fi

printf '==> [1/4] Verified binaries\n'
printf '    eshu:     %s\n' "${eshu_bin}"
printf '    eshu-mcp: %s\n' "${eshu_mcp_bin}"
printf '    worktree: %s\n' "${worktree_abs}"
if [ "${is_git_repo}" -eq 0 ] && [ "${no_hooks}" -eq 0 ]; then
	printf '    git-repo: no (git hooks will be skipped)\n'
fi

# Step 2: Index the local SQLite code graph.
index_cmd=("${eshu_bin}" local index --worktree "${worktree_abs}")
if [ "${go_typecheck}" -eq 1 ]; then
	index_cmd+=(--go-typecheck)
fi

printf '==> [2/4] Indexing local SQLite code graph\n'
if [ "${dry_run}" -eq 1 ]; then
	printf '    [dry-run] would run:'
	printf ' %q' "${index_cmd[@]}"
	printf '\n'
else
	"${index_cmd[@]}"
fi

# Step 3: Install post-commit/post-checkout hooks unless skipped or non-git.
printf '==> [3/4] Git auto-refresh hooks\n'
if [ "${no_hooks}" -eq 1 ]; then
	printf '    Skipped (--no-hooks)\n'
elif [ "${is_git_repo}" -eq 0 ]; then
	printf '    Skipped (target is not a git repository; pass --no-hooks to silence)\n'
else
	hooks_cmd=("${eshu_bin}" local hooks install --worktree "${worktree_abs}" --binary "${eshu_bin}")
	if [ "${dry_run}" -eq 1 ]; then
		hooks_cmd+=(--dry-run)
	fi
	"${hooks_cmd[@]}"
fi

# Step 4: Print ready-to-paste zero-Docker stdio MCP client configuration.
printf '==> [4/4] MCP client config snippet (client=%s; eshu local mcp defaults: --surface core_router --shape structured --compact=true --auto-index=true)\n' "${client}"
"${eshu_bin}" local hooks snippet --client "${client}" --worktree "${worktree_abs}"

path_eshu="$(command -v eshu 2>/dev/null || true)"
needs_snippet_override=0
if [ -n "${ESHU_BIN:-}" ] || [ -n "${ESHU_MCP_BIN:-}" ] || [ "${path_eshu}" != "${eshu_bin}" ]; then
	needs_snippet_override=1
fi
if [ "${needs_snippet_override}" -eq 1 ]; then
	eshu_bin_q="$(escape_quoted "${eshu_bin}")"
	eshu_mcp_bin_q="$(escape_quoted "${eshu_mcp_bin}")"
	printf '\nNOTE: Non-PATH binary override detected; update the snippet above before registering it:\n'
	if [ "${client}" = "codex" ]; then
		printf '  command = "%s"\n' "${eshu_bin_q}"
		printf '  [mcp_servers.eshu_local.env]\n'
		printf '  ESHU_MCP_BIN = "%s"\n' "${eshu_mcp_bin_q}"
	else
		printf '  "command": "%s"\n' "${eshu_bin_q}"
		printf '  "env": { "ESHU_MCP_BIN": "%s" }\n' "${eshu_mcp_bin_q}"
	fi
fi
