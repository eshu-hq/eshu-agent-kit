#!/bin/bash
# skill-nudge.sh — PreToolUse hook for Edit|MultiEdit|Write|Bash. Refuses an
# edit to a surface governed by a project skill until that skill is loaded in
# the current context window.
#
# A Bash call is checked too (#170): an agent that edits through `sed -i`, a
# redirect, `tee`, or a Python heredoc skips the Edit tools entirely, and in a
# measured run never loaded a skill. lib/bash-write-targets.py lists the files
# a shell command writes; each one goes through the same governed-path check as
# an Edit's file_path. A command with no resolvable write target is allowed.
#
# This was advisory once: exit 0 with additionalContext, a sentence in front of
# the agent and nothing more. Measured in the session that first observed it
# firing, it fired three times and zero of the named skills were loaded. An
# advisory hook is prose delivered by a hook, which is the tier the repo's
# prose -> skill -> hook ladder already found insufficient. It now exits 2,
# which fails the tool call.
#
# The requirement is satisfied by `.claude/hooks/skill-loaded.sh`, a PostToolUse
# hook on the Skill tool that records what was actually loaded. So this checks
# loading, not acknowledgement: retrying without loading is refused again.
#
# This table maps repo source paths to project skills. The builtin arms below
# describe the Eshu monorepo layout; a consuming repo overrides them with its
# own `.agents/nudge-table.sh` defining `nudge_ids_for` (sourced after the
# builtin, so a redefinition wins). Keep arms narrow-above-broad: bash `case`
# takes the FIRST match.
set -u

INPUT=$(cat)

# Only act inside a kit-pinned checkout. This hook can be installed at user level,
# which puts it in front of every repository on the machine -- and blocking an
# edit in someone else's project over a project skill would be indefensible.
# Walk up from the edited file looking for the kit version pin; works from the
# main checkout and from any worktree.
#
# kit_root_path is shared with the goal hooks' skill nudge, which needs the
# resolved root path rather than just this boolean gate -- see
# lib/skill-nudge-lib.sh for why keeping one implementation matters here.
# shellcheck source=hooks/lib/skill-nudge-lib.sh
# shellcheck disable=SC1091 # repo runs shellcheck without -x, so sources are never followed; path above is verified present for -x/editor runs
. "$(dirname "${BASH_SOURCE[0]}")/lib/skill-nudge-lib.sh"
# shellcheck source=hooks/lib/skills-insights-events.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib/skills-insights-events.sh" 2>/dev/null || true

command -v python3 >/dev/null 2>&1 || exit 0

# nudge_bash_screen <payload> -- succeeds when the payload's Bash command might
# write a file. Pure bash, no interpreter: this hook now sits in front of every
# Bash call on the machine, and a Python start costs about as much as the whole
# guard-live-gate hook. It reads only the command string (never the description
# or cwd, whose ordinary words trip substring checks), strips the redirects that
# never write a file, and then looks for any substring a recognized write form
# needs. The screen is a superset of the shell-level write forms
# bash-write-targets.py reads, so a miss here is a command that cannot write a
# recognized file, and a false hit only costs a Python start. (A write through
# a call the helper does not list, such as Python's shutil.copyfile, is outside
# both.) JSON may spell any character, in a key or a value, as \uXXXX (hex in
# either case), which no substring test can see through, so a payload holding
# any \u escape goes to the helper, which decodes the JSON.
nudge_bash_screen() {
	local rest piece trail cmd="" noise
	local cont='\\\n'
	[[ "$1" == *'\u'* ]] && return 0
	[[ "$1" =~ \"command\"[[:space:]]*:[[:space:]]*\" ]] || return 1
	rest="${1#*"${BASH_REMATCH[0]}"}"
	while :; do
		piece="${rest%%\"*}"
		cmd="${cmd}${piece}"
		[ "$piece" = "$rest" ] && break
		trail="${piece##*[!\\]}"
		[ $((${#trail} % 2)) -eq 1 ] || break # an odd run of backslashes escapes the quote
		cmd="${cmd}\""
		rest="${rest#*\"}"
	done
	cmd="${cmd} "
	# Redirects that never name a file, only when a space ends them: `>&2.go`
	# writes a file called 2.go, and stays in the screen.
	for noise in '2>&1 ' '>&2 ' '2>/dev/null ' '&>/dev/null ' '>/dev/null ' '> /dev/null '; do
		cmd="${cmd//"$noise"/ }"
	done
	# Shell quote removal joins t'e'e, s\ed and "m"v into one word, and the helper
	# reads the joined word, so match on a copy with every quote and backslash
	# gone. Dropping them can only add hits. A backslash-newline continuation
	# joins a word too; in the raw JSON it reads as an escaped backslash and the
	# \n escape, so the screen also reads a copy with those four characters gone.
	cmd="${cmd} ${cmd//"$cont"/}"
	cmd="${cmd//[\'\"\\]/}"
	[[ "$cmd" == *">"* || "$cmd" == *tee* || "$cmd" == *sed* ||
		"$cmd" == *perl* || "$cmd" == *cp* || "$cmd" == *mv* || "$cmd" == *open* ||
		"$cmd" == *write_* || "$cmd" == *gofmt* || "$cmd" == *goimports* ||
		"$cmd" == *checkout* || "$cmd" == *restore* || "$cmd" == *apply* ||
		"$cmd" == *patch* || "$cmd" == *install* || "$cmd" == *of=* ||
		"$cmd" == *truncate* ]]
}

# SID is the 12-character session id the skill markers use. TARGETS holds the
# paths to check, one per line: an Edit's file_path, else every file the Bash
# command writes. Either way, nothing to check means exit 0 (fail open).
SID="na"
PAYLOAD_SID=""
FP=""
TARGETS=""
PAYLOAD_CWD=""
HELPER="$(dirname "${BASH_SOURCE[0]}")/lib/bash-write-targets.py"
if [[ "$INPUT" == *'"file_path"'* ]]; then
	# No eval: file_path can carry shell metacharacters (injection risk).
	PARSED=$(printf '%s' "$INPUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(str(d.get("session_id", "na"))[:12])
cwd = d.get("cwd")
print(cwd if isinstance(cwd, str) else "")
print((d.get("tool_input") or {}).get("file_path") or "")' 2>/dev/null)
	SID="${PARSED%%$'\n'*}"
	PARSED="${PARSED#*$'\n'}"
	PAYLOAD_CWD="${PARSED%%$'\n'*}"
	[[ "$PARSED" == *$'\n'* ]] && FP="${PARSED#*$'\n'}"
	[ -n "${SID:-}" ] || SID="na"
	TARGETS="$FP"
fi
if [ -z "$TARGETS" ]; then
	nudge_bash_screen "$INPUT" || exit 0
	# The helper names the session, but it is also what may fail, so read the id
	# here the same way the screen reads the command. A quote inside a JSON
	# string is always escaped, so an embedded `"session_id":` cannot match.
	if [[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]]; then
		PAYLOAD_SID="${BASH_REMATCH[1]:0:12}"
	fi
	if [ ! -f "$HELPER" ]; then
		command -v si_event >/dev/null 2>&1 && si_event "nudge-helper-error" "${PAYLOAD_SID:-na}" "reason=helper-missing"
		exit 0
	fi
	HELPER_RC=0
	OUT=$(printf '%s' "$INPUT" | python3 "$HELPER" 2>/dev/null) || HELPER_RC=$?
	if [ "$HELPER_RC" -ne 0 ]; then
		# Fail open, but never silently: a helper that crashes is a gate that
		# stopped working, which is how #170 went unnoticed in the first place.
		command -v si_event >/dev/null 2>&1 && si_event "nudge-helper-error" "${PAYLOAD_SID:-na}" "reason=helper-failed" "rc=${HELPER_RC}"
		exit 0
	fi
	SID="${OUT%%$'\n'*}"
	OUT="${OUT#*$'\n'}"
	PAYLOAD_CWD="${OUT%%$'\n'*}"
	[[ "$OUT" == *$'\n'* ]] && TARGETS="${OUT#*$'\n'}"
	[ -n "${SID:-}" ] || SID="na"
fi
[ -z "${TARGETS:-}" ] && exit 0

# Owner push-order tokens live under eshu-review/owner-orders/ and only the
# owner's prompt hook may write there (docs/eshu/owner-order-tokens.md). A write
# into it is refused outright, in any repo and before the skill check, so it
# cannot be cleared by loading a skill. Pure bash (zero extra python starts):
# normalizes relative paths, `..`, and symlinked parent dirs, and lower-cases
# for case-insensitive file systems. Reading and listing never reach this check.
nudge_norm_path() {
	local segs seg out=() n res=""
	IFS=/ read -r -a segs <<<"$1"
	for seg in "${segs[@]}"; do
		case "$seg" in
		"" | .) ;;
		..)
			n=${#out[@]}
			[ "$n" -gt 0 ] && unset "out[$((n - 1))]"
			out=("${out[@]+"${out[@]}"}")
			;;
		*) out+=("$seg") ;;
		esac
	done
	for seg in "${out[@]+"${out[@]}"}"; do res="${res}/${seg}"; done
	printf '%s\n' "${res:-/}"
}
nudge_orders_hit() {
	local low
	low="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
	case "$low/" in
	*/eshu-review/owner-orders/*) return 0 ;;
	esac
	return 1
}
nudge_is_orders_path() {
	local raw="$1" cwd="${PAYLOAD_CWD:-$PWD}" cand dir real tail
	case "$raw" in
	/*) cand="$raw" ;;
	*) cand="${cwd%/}/${raw}" ;;
	esac
	nudge_orders_hit "$cand" && return 0
	nudge_orders_hit "$(nudge_norm_path "$cand")" && return 0
	dir="$(dirname "$cand")"
	while [ -n "$dir" ] && [ "$dir" != "/" ] && [ ! -d "$dir" ]; do
		dir="$(dirname "$dir")"
	done
	if [ -d "$dir" ]; then
		real="$(cd -P "$dir" 2>/dev/null && pwd -P)" || real=""
		if [ -n "$real" ]; then
			tail="${cand#"$dir"}"
			nudge_orders_hit "$(nudge_norm_path "${real}${tail}")" && return 0
		fi
	fi
	return 1
}
while IFS= read -r target; do
	[ -n "$target" ] || continue
	if nudge_is_orders_path "$target"; then
		printf 'BLOCKED (auto-hook): a write under eshu-review/owner-orders/ is refused. Owner push-order tokens come only from the owner'"'"'s own prompt; an agent may not write them. Ask the owner to type `push it`, or to push from their own terminal.\n' >&2
		exit 2
	fi
done <<TARGET_LIST
$TARGETS
TARGET_LIST

# Match the arms against the repo-relative path, not the absolute checkout
# path: a worktree directory whose name contains a domain word (e.g.
# eshu-6694-cypher-edge) would otherwise trip the broad `*cypher*` arm for
# every file in the tree and misroute all nudges there. The leading slash
# keeps the `*/...` arms matching identically to the absolute form.

# NUDGE_EXEMPT_BEGIN
# Skills with no characteristic file path. They are triggered by an event or an
# intent, so a PreToolUse Edit|Write arm could never fire for them. Listed so
# scripts/verify-agent-canon.sh can tell "deliberately exempt" from "forgotten".
#
# These are the HARNESS-VISIBLE names, the ones a consuming repo sees in its
# skill tree. The alias manifest renames some kit skills for the harness (the
# kit's skills/eshu/code-review installs as eshu-code-review), so a kit
# directory name here would not match what the consumer's census sees, and
# the consuming repo's drift check would report the skill as unrouted.
#   eshu-code-review        runs against a final diff, not a path
#   eshu-issue-driver       invoked with an issue or epic number
#   eshu-release            invoked by release intent
#   resolve-review-threads  invoked with a PR number
#   eshu-session-lifecycle  session events; nudged by on-compact.sh
#   eshu-executor-preflight run by an executor at handoff, not on a path
#   papercut                invoked on agent friction events, not a file path
#   goal-creator            invoked to draft a /goal prompt, not on a file path
# NUDGE_EXEMPT_END

# IDS is the canonical, space-separated list this hook enforces. NOTE is the
# human half -- guidance that belongs in the message but is not a skill id.
# Keep them separate: matching on the prose would make "dirgate" a skill.
IDS=""
NOTE=""
# bash `case` takes the FIRST match, so the narrow gate surfaces below must stay
# above the broad `.github/workflows/*` and `scripts/verify-*` arms, and the
# `*.go` fallback must stay last of all. A consuming repo replaces this whole
# table by defining its own nudge_ids_for in .agents/nudge-table.sh (sourced
# below, so a redefinition wins).
nudge_ids_for() { # /repo-relative-path -> sets IDS and NOTE
	case "$1" in
	*.github/workflows/security-scan.yml) IDS="eshu-security-scan-gates" ;;
	*/go/go.mod | */go/go.sum)
		IDS="eshu-security-scan-gates golang-engineering"
		NOTE="a toolchain or dependency bump moves govulncheck and nancy"
		;;
	*/internal/telemetry/* | */scripts/verify-telemetry-coverage.sh | *eshu-operator-overview.json | */observability/*) IDS="telemetry-coverage-discipline" ;;
	*/internal/queue/*) IDS="concurrency-deadlock-rigor eshu-postgres-rigor" ;;
	*/scripts/run-remote-e2e-* | *_bench_test.go) IDS="eshu-performance-rigor" ;;
	*/storage/cypher/* | *cypher* | */storage/neo4j/*) IDS="cypher-query-rigor" ;;
	*/internal/reducer/* | */internal/projector/*) IDS="eshu-correlation-truth eshu-diagnostic-rigor" ;;
	*/storage/postgres/* | *.sql) IDS="eshu-postgres-rigor" ;;
	*/factschema/* | *fact-kind-registry* | *fixturepack*) IDS="eshu-contract-rigor" ;;
	*/testdata/cassettes/* | */testdata/golden/* | *golden-corpus*) IDS="eshu-golden-corpus-rigor" ;;
	*/internal/mcp/* | */internal/query/*)
		IDS="eshu-mcp-call-rigor"
		NOTE="for tool contracts"
		;;
	*.github/workflows/* | */scripts/verify-*) IDS="generator-script-discipline" ;;
	*/cmd/dirgate/* | */verify-dirgate.sh)
		IDS="golang-engineering"
		NOTE="dirgate: no ledger; growth past max(40, base count) needs a Dirgate-Growth trailer in the commit message"
		;;
	*/cmd/eshu/* | */internal/cli/*)
		IDS="golang-engineering eshu-folder-doc-keeper"
		NOTE="cobra wrapper vs package split; doc.go/README/AGENTS lockstep"
		;;
	*/doc.go | */AGENTS.md | */README.md)
		IDS="eshu-folder-doc-keeper eshu-publish"
		NOTE="durable package contract/architecture only; follow publish wording rules and never append PR evidence markers"
		;;
	*/docs/public/*.md)
		IDS="eshu-publish"
		NOTE="apply publish wording rules and docs/public/documentation-style-guide.md (Diátaxis page type, plain colleague voice, docs-catalog metadata, docs/mkdocs.yml nav)"
		;;
	*/docs/internal/*.md)
		IDS="eshu-publish"
		NOTE="apply publish wording rules; durable handbooks and active designs only (never commit ephemeral PR proof or arbiter rulings)"
		;;
	*.go) IDS="golang-engineering" ;;
	esac
}
# The one root whose repo nudge table may run: the project the session was
# started in (CLAUDE_PROJECT_DIR), else the kit root of the payload's cwd. A
# command or an Edit can name a path in any directory on the machine, and
# sourcing `.agents/nudge-table.sh` from an untrusted clone would run its code
# inside this hook. Every other root is checked against the builtin table only.
# A root matches by canonical path (symlinks, a trailing slash and `..` resolved)
# or as a linked git worktree of the trusted root; see nudge_root_trusted.
if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
	TRUSTED_ROOT="$(kit_root_path "$CLAUDE_PROJECT_DIR")" || TRUSTED_ROOT=""
else
	TRUSTED_ROOT="$(kit_root_path "${PAYLOAD_CWD:-$PWD}")" || TRUSTED_ROOT=""
fi

TRUSTED_CANON=""

# nudge_canon_dir <dir> -- prints the physical path of an existing directory
# (symlinks, a trailing slash and `..` resolved). Pure bash builtins, no fork
# beyond the command substitution.
nudge_canon_dir() {
	(cd -P "$1" 2>/dev/null && pwd -P)
}

# nudge_root_trusted <kit-root> -- sets the caller's `canon` (declared local
# there, so this function leaves it unlocal on purpose) to the canonical path it
# judged, and succeeds when the root is the trusted project
# root, or a linked git worktree of it. A worktree is accepted only when its
# `.git` file names an entry under <trusted>/.git/worktrees/ AND that entry's
# `gitdir` back-link names this root's `.git`, so a foreign clone cannot claim
# the relationship by writing a pointer file.
nudge_root_trusted() {
	local root="$1" gd line="" back=""
	[ -n "$TRUSTED_ROOT" ] || return 1
	if [ -z "$TRUSTED_CANON" ]; then
		TRUSTED_CANON="$(nudge_canon_dir "$TRUSTED_ROOT")" || TRUSTED_CANON=""
		[ -n "$TRUSTED_CANON" ] || return 1
	fi
	canon="$(nudge_canon_dir "$root")" || return 1
	[ "$canon" = "$TRUSTED_CANON" ] && return 0
	[ -f "$canon/.git" ] || return 1
	IFS= read -r line 2>/dev/null <"$canon/.git" || [ -n "$line" ]
	[[ "$line" == "gitdir: "* ]] || return 1
	gd="${line#gitdir: }"
	[[ "$gd" == /* ]] || gd="$canon/$gd"
	gd="$(nudge_canon_dir "$gd")" || return 1
	[[ "$gd" == "$TRUSTED_CANON/.git/worktrees/"* ]] || return 1
	[ -f "$gd/gitdir" ] || return 1
	IFS= read -r back 2>/dev/null <"$gd/gitdir" || [ -n "$back" ]
	[[ "$back" == */.git ]] || return 1
	back="$(nudge_canon_dir "${back%/.git}")" || return 1
	[ "$back" = "$canon" ]
}

# The builtin table, kept as text so each checked path starts from it: a repo
# table sourced for one path must not stay in force for the next.
BUILTIN_NUDGE_DEF="$(declare -f nudge_ids_for)"

# Skills missing across every checked path, deduplicated, with the paths and
# notes that explain them. A command can write several governed surfaces; it
# is refused once, naming all of them.
UNTRUSTED_LOGGED=""
MISSING_ALL=""
BLOCKED_PATHS=""
NOTES_ALL=""

# nudge_check_path <absolute-path> -- records the project skills the path
# requires and this context window has not loaded. Never blocks by itself;
# returns 0 whether or not anything is missing.
nudge_check_path() {
	local fp="$1" root rel id canon missing=""
	root="$(kit_root_path "$fp")" || return 0
	# A repo table runs only for the trusted project root, and never in a global
	# install (KIT_GLOBAL_HOOK=1): machine-wide hooks run before trust, and repo
	# code must not execute pre-trust.
	local table=""
	if [ -z "${KIT_GLOBAL_HOOK:-}" ] && [ -f "$root/.agents/nudge-table.sh" ]; then
		if nudge_root_trusted "$root"; then
			# Source the path that was judged, never a fresh resolution of $root: a
			# symlink swapped after the check must not redirect what runs.
			table="$canon/.agents/nudge-table.sh"
		elif [ -z "$UNTRUSTED_LOGGED" ]; then
			# Never silent: a table that exists but is skipped means the builtin
			# table decides, which can differ from the project's own.
			UNTRUSTED_LOGGED=1
			command -v si_event >/dev/null 2>&1 && si_event "nudge-table-untrusted" "${SID:-na}" "reason=root-not-trusted"
		fi
	fi
	# A repo agy copy that stands down beside a working global install still owes
	# the repo's own nudge table (the global copy never sources it); with no table
	# there is nothing left for this copy to add.
	[ -n "${KIT_GLOBAL_PEER:-}" ] && [ -z "$table" ] && return 0
	eval "$BUILTIN_NUDGE_DEF"
	# shellcheck source=/dev/null # owner-local optional table; absent from the repo by design
	[ -n "$table" ] && . "$table"
	rel="${fp#"$root"/}"
	# The table only assigns on a match, so clear both before each lookup.
	IDS=""
	NOTE=""
	nudge_ids_for "/$rel"
	[ -z "$IDS" ] && return 0

	# Which required skills are not loaded in THIS context window?
	# Accept either the harness alias (`eshu-<name>`) or the canonical kit name
	# (`<name>`) so loading the canonical skill satisfies an alias arm without a
	# forced double-load.
	for id in $IDS; do
		canon="${id#eshu-}"
		[ -f "/tmp/claude-skill-loaded-${SID}-${id}" ] && continue
		[ -f "/tmp/claude-skill-loaded-${SID}-${canon}" ] && continue
		[ -f "/tmp/claude-skill-loaded-${SID}-eshu-${canon}" ] && continue
		missing="${missing}${missing:+ }${id}"
	done
	[ -z "$missing" ] && return 0

	for id in $missing; do
		[[ " $MISSING_ALL " == *" $id "* ]] || MISSING_ALL="${MISSING_ALL}${MISSING_ALL:+ }${id}"
	done
	BLOCKED_PATHS="${BLOCKED_PATHS}${BLOCKED_PATHS:+, }${fp}"
	if [ -n "$NOTE" ] && [[ "; $NOTES_ALL; " != *"; $NOTE; "* ]]; then
		NOTES_ALL="${NOTES_ALL}${NOTES_ALL:+; }${NOTE}"
	fi
	return 0
}

# Not a pipe: a `| while` body runs in a subshell and would lose the totals.
while IFS= read -r target; do
	[ -n "$target" ] && nudge_check_path "$target"
done <<TARGET_LIST
$TARGETS
TARGET_LIST
[ -z "$MISSING_ALL" ] && exit 0

# Explicit, deliberate escape hatch. A skill can be genuinely unloadable -- most
# often when it lives on a branch the session's project directory cannot see --
# and a permanent block on editing a whole surface is worse than the rule it
# enforces. This is not an automatic degrade: nothing here relaxes on its own,
# because a silent fallback would hide exactly the case worth knowing about.
OVERRIDE="/tmp/claude-skill-override-${SID}"
[ -f "$OVERRIDE" ] && exit 0

# Only skill ids are logged; file paths stay out of telemetry by design.
command -v si_event >/dev/null 2>&1 && si_event "nudge-block" "${SID:-na}" "skills=${MISSING_ALL}"
printf 'BLOCKED (auto-hook): %s\n' "$BLOCKED_PATHS" >&2
printf 'That surface is governed by project skill(s) not loaded in this context: %s\n' "$MISSING_ALL" >&2
[ -n "$NOTES_ALL" ] && printf 'Note: %s\n' "$NOTES_ALL" >&2
printf 'Invoke each via the Skill tool, then retry. Compaction clears loaded skills, so having loaded it earlier in the session does not count.\n' >&2
printf 'TDD applies: failing test first.\n' >&2
printf 'If a skill genuinely cannot be loaded here, say so and run: touch %s\n' "$OVERRIDE" >&2
exit 2
