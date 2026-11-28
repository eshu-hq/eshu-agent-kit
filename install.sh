#!/usr/bin/env bash
# Install eshu-agent-kit skills, agents, hooks, and rules into a harness or a repo checkout.
# Usage: ./install.sh --help for the full reference. Common forms:
#   ./install.sh --global [harness...|--all] | ./install.sh --repo /path/to/repo [--aliases manifest.tsv]
#   ./install.sh --version v0.2.0 --global | ./install.sh --doctor [--repo /path/to/repo]
#   ./install.sh --agents --hooks --repo /path/to/repo   (one call, several parts)
#   ./install.sh --pick [--repo DIR | --global [harness...]]   (choose parts interactively)
# Harness names for the global modes: claude, codex, opencode, muse, cursor, agy, or all/--all.
# When omitted, --global auto-detects installed harnesses (falling back to all if none exist).
# Global agent upgrades preserve existing per-agent model choices; Enter or EOF keeps defaults.
# Every mode prunes stale kit-owned artifacts it manages (printed per file);
# pass --no-prune after the mode to keep them.
set -euo pipefail

# Curl-pipe-bash bootstrap: when stdin was piped and sibling scripts/lib/ are
# absent, fetch and verify the requested release (or latest) and stage it.
_kit_cand=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
	_kit_cand="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [ -z "$_kit_cand" ] || [ ! -f "$_kit_cand/scripts/lib/install-version.sh" ]; then
	_bs_ver="" _bs_next=0 _bs_args=()
	_bs_repo="${ESHU_AGENT_KIT_REPO_URL:-https://github.com/eshu-hq/eshu-agent-kit.git}"
	_bs_api="${ESHU_AGENT_KIT_RELEASES_API:-https://api.github.com/repos/eshu-hq/eshu-agent-kit/releases/latest}"
	_bs_base="${ESHU_AGENT_KIT_RELEASE_BASE:-https://github.com/eshu-hq/eshu-agent-kit/releases/download}"
	for _a in "$@"; do
		if [ "$_bs_next" = 1 ]; then
			_bs_ver="$_a"
			_bs_next=0
			continue
		fi
		case "$_a" in
		--version) _bs_next=1 ;;
		--version=*) _bs_ver="${_a#--version=}" ;;
		*) _bs_args+=("$_a") ;;
		esac
	done
	if [ -z "$_bs_ver" ] || [ "$_bs_ver" = latest ]; then
		_bs_ver="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$_bs_api" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name",""))' 2>/dev/null || true)"
		[ -n "$_bs_ver" ] || _bs_ver="$(git ls-remote --tags --refs "$_bs_repo" 'v*' 2>/dev/null | awk -F/ '{print $NF}' | sort -V | tail -n 1 || true)"
		[ -n "$_bs_ver" ] || _bs_ver="main"
	fi
	case "$_bs_ver" in [0-9]*.[0-9]*) _bs_ver="v$_bs_ver" ;; esac
	_bs_tmp="$(mktemp -d)"
	_bs_tgz="eshu-agent-kit-${_bs_ver}.tar.gz"
	if curl -fsSL "${_bs_base%/}/${_bs_ver}/${_bs_tgz}" -o "$_bs_tmp/$_bs_tgz" 2>/dev/null; then
		curl -fsSL "${_bs_base%/}/${_bs_ver}/SHA256SUMS" -o "$_bs_tmp/SHA256SUMS" || {
			rm -rf "$_bs_tmp"
			echo "error: missing SHA256SUMS for $_bs_ver" >&2
			exit 1
		}
		_bs_want="$(awk -v f="$_bs_tgz" '$2==f||$2=="*"f{print $1;exit}' "$_bs_tmp/SHA256SUMS")"
		_bs_got="$({ sha256sum "$_bs_tmp/$_bs_tgz" 2>/dev/null || shasum -a 256 "$_bs_tmp/$_bs_tgz"; } | awk '{print $1}')"
		[ -n "$_bs_want" ] && [ "$_bs_got" = "$_bs_want" ] || {
			rm -rf "$_bs_tmp"
			echo "error: checksum mismatch for $_bs_tgz" >&2
			exit 1
		}
		tar -xzf "$_bs_tmp/$_bs_tgz" -C "$_bs_tmp"
		_bs_dir="$(dirname "$(find "$_bs_tmp" -maxdepth 2 -name install.sh -print | head -n 1)")"
	else
		git clone --depth 1 --branch "$_bs_ver" --quiet "$_bs_repo" "$_bs_tmp/repo"
		_bs_dir="$_bs_tmp/repo"
	fi
	_bs_rc=0
	bash "$_bs_dir/install.sh" --stage ${_bs_args[@]+"${_bs_args[@]}"} </dev/null || _bs_rc=$?
	rm -rf "$_bs_tmp"
	exit "$_bs_rc"
fi
KIT_DIR="$_kit_cand"
unset _kit_cand
HARNESSES=(claude codex opencode muse cursor agy)
selected=()
DETECTED_HARNESSES=()

link_dir() {
	local src="$1" dest="$2"
	mkdir -p "$dest"
	for skill in "$src"/*/; do
		[ -d "$skill" ] || continue
		local name
		name="$(basename "$skill")"
		if [ -e "$dest/$name" ] && [ ! -L "$dest/$name" ]; then
			echo "preserving existing skill: $dest/$name" >&2
			continue
		fi
		ln -sfn "$skill" "$dest/$name"
	done
}

link_files() {
	local pattern="$1" dest="$2" mode="${3:-link}" f base out tmp
	mkdir -p "$dest"
	for f in $pattern; do
		[ -f "$f" ] || continue
		if [ ! -r "$f" ] || [ ! -s "$f" ]; then
			echo "error: refusing to install from empty or unreadable file: $f" >&2
			return 1
		fi
		base="$(basename "$f")"
		out="$dest/$base"
		if [ ! -L "$out" ] && [ "$f" -ef "$out" ]; then
			echo "error: refusing to overwrite kit source file in place: $f" >&2
			return 1
		fi
		if [ "$mode" = copy ]; then
			tmp="$(mktemp "$dest/.install-XXXXXX")" || return 1
			if ! cp -p "$f" "$tmp" || [ ! -s "$tmp" ]; then
				rm -f "$tmp"
				echo "error: failed to copy kit file: $f" >&2
				return 1
			fi
			mv -f "$tmp" "$out" # atomic rename replaces any old symlink without touching its target
		else
			ln -sfn "$f" "$out"
		fi
	done
}

resolve_harnesses() {
	local h
	selected=()
	for h in "$@"; do
		case "$h" in
		all | --all | claude | codex | opencode | muse | cursor | agy) : ;;
		*)
			printf 'unknown harness: %s (choose: claude, codex, opencode, muse, cursor, agy, all)\n' "$h" >&2
			return 1
			;;
		esac
	done
	if [ "$#" -eq 0 ]; then
		if [ "${KIT_RESOLVE_ALL_DEFAULT:-0}" = 1 ]; then
			selected=("${HARNESSES[@]}")
			return 0
		fi
		detect_harnesses
		if [ "${#DETECTED_HARNESSES[@]}" -gt 0 ]; then
			selected=("${DETECTED_HARNESSES[@]}")
			printf 'detected harnesses: %s (pass all or --all for every harness)\n' "${selected[*]}" >&2
		else
			selected=("${HARNESSES[@]}")
			printf 'no harnesses detected under %s; installing all: %s\n' "$HOME" "${selected[*]}" >&2
		fi
		return 0
	fi
	for h in "$@"; do
		if [ "$h" = all ] || [ "$h" = --all ]; then
			selected=("${HARNESSES[@]}")
			return 0
		fi
		case " ${selected[*]-} " in
		*" $h "*) : ;;
		*) selected+=("$h") ;;
		esac
	done
}

skills_dir_for() {
	case "$1" in
	claude) printf '%s\n' "$HOME/.claude/skills" ;;
	codex) printf '%s\n' "$HOME/.codex/skills" ;;
	opencode) printf '%s\n' "$HOME/.config/opencode/skill" ;;
	muse) printf '%s\n' "$HOME/.agents/skills" ;;
	cursor) printf '%s\n' "$HOME/.cursor/skills" ;;
	agy) printf '%s\n' "$HOME/.gemini/config/skills" ;;
	esac
}

agents_src_for() {
	case "$1" in
	claude) printf '%s\n' "$KIT_DIR/.claude/agents/*.md" ;;
	codex) printf '%s\n' "$KIT_DIR/.codex/agents/*.toml" ;;
	opencode) printf '%s\n' "$KIT_DIR/.opencode/agent/*.md" ;;
	muse) printf '%s\n' "$KIT_DIR/agents/*.md" ;;
	cursor) printf '%s\n' "$KIT_DIR/.cursor/agents/*.md" ;;
	agy) printf '%s\n' "$KIT_DIR/.agy/agents/*.md" ;;
	esac
}

agents_dir_for() {
	case "$1" in
	claude) printf '%s\n' "$HOME/.claude/agents" ;;
	codex) printf '%s\n' "$HOME/.codex/agents" ;;
	opencode) printf '%s\n' "$HOME/.config/opencode/agents" ;;
	muse) printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/muse/agents" ;;
	cursor) printf '%s\n' "$HOME/.cursor/agents" ;;
	agy) printf '%s\n' "$HOME/.gemini/config/agents" ;;
	esac
}

# Kit default model for one role, read from that harness's own mirror file.
agent_model_default() {
	local harness="$1" role="$2" f
	for f in $(agents_src_for "$harness"); do
		case "$f" in
		*/"$role".md | */"$role".toml)
			sed -n 's/^model[ ]*[:=][ ]*"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$f" | head -1
			return 0
			;;
		esac
	done
	printf 'inherit\n'
}

# Existing per-role model choice from an already-installed regular agent file,
# so upgrades preserve custom models while ignoring legacy symlinks or 0-byte files.
agent_installed_model() {
	local harness="$1" role="$2" dir f
	dir="$(agents_dir_for "$harness")"
	for f in "$dir/$role.md" "$dir/$role.toml"; do
		if [ -f "$f" ] && [ ! -L "$f" ] && [ -s "$f" ]; then
			sed -n 's/^model[ ]*[:=][ ]*"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$f" | head -1
			return 0
		fi
	done
}

# One prompt line; EOF or empty input keeps the default, so it is scriptable.
ask_model() {
	local label="$1" def="$2" ans=""
	printf '%s [%s]: ' "$label" "$def" >&2
	read -r ans || true
	printf '%s\n' "${ans:-$def}"
}

# Rewrite the model line of one agent file into the global directory.
write_agent_file() {
	local src="$1" dest="$2" model="$3" base out tmp
	# Never write an empty or model-less agent file: an empty or unreadable
	# source (or a broken checkout) must fail loudly instead of installing
	# 0-byte agents, and an empty model would write a blank `model:` line.
	if [ ! -r "$src" ] || [ ! -s "$src" ]; then
		echo "error: refusing to install from empty or unreadable agent file: $src" >&2
		return 1
	fi
	if [ -z "$model" ]; then
		echo "error: refusing to write an agent file with no model: $src" >&2
		return 1
	fi
	mkdir -p "$dest"
	base="$(basename "$src")"
	out="$dest/$base"
	if [ ! -L "$out" ] && [ "$src" -ef "$out" ]; then
		echo "error: refusing to overwrite kit source file in place: $src" >&2
		return 1
	fi
	# Write to a sibling temp file and rename into place so an existing
	# symlink at $out (e.g. from older kit installs that symlinked global
	# agents into $KIT_DIR) is replaced atomically instead of truncated
	# through the symlink into $src, and a failed write never leaves a
	# 0-byte agent behind.
	tmp="$(mktemp "$dest/.agent-XXXXXX")" || return 1
	if ! KIT_AGENT_MODEL="$model" awk '
	BEGIN { m = ENVIRON["KIT_AGENT_MODEL"] }
	!done && /^model = / { printf "model = \"%s\"\n", m; done=1; next }
	!done && /^model: /  { printf "model: %s\n", m;      done=1; next }
	{ print }
	' "$src" >"$tmp" || [ ! -s "$tmp" ]; then
		rm -f "$tmp"
		echo "error: failed to write non-empty agent file from: $src" >&2
		return 1
	fi
	chmod 0644 "$tmp"
	mv -f "$tmp" "$out"
}

install_agents_for() {
	local harness="$1" f role model
	[ "$harness" = muse ] && [ -d "$HOME/.agents/agents" ] && printf 'note: muse agents now install to %s; model choices under ~/.agents/agents are no longer read\n' "$(agents_dir_for muse)" >&2
	for f in $(agents_src_for "$harness"); do
		[ -f "$f" ] || continue
		role="$(basename "$f")"
		role="${role%.*}"
		model="$(agent_installed_model "$harness" "$role")"
		[ -n "$model" ] || model="$(agent_model_default "$harness" "$role")"
		model="$(ask_model "$role" "$model")"
		write_agent_file "$f" "$(agents_dir_for "$harness")" "$model"
	done
	prune_dir "$(agents_dir_for "$harness")" "$(agents_src_for "$harness")"
	echo "installed kit agents for $harness"
}

install_agents_global() {
	local harness
	for harness in "${selected[@]}"; do
		if [ "$harness" = opencode ]; then
			install_opencode_agents
		else
			install_agents_for "$harness"
		fi
	done
}

# stamp_version_pin <target> — record the kit version this repo installs.
#
# The pin is not only a version marker: the role launcher resolves the
# workspace it runs in by walking up to the nearest ancestor carrying
# .agent-kit-version. A partial-mode install (--agents, --hooks, --rules)
# that did not stamp it left the launcher resolving to this kit instead of
# the consuming repo -- the exact bug the launcher fix addressed.
stamp_version_pin() {
	local target="$1" src="$KIT_DIR/VERSION" out tmp
	if [ ! -r "$src" ] || [ ! -s "$src" ]; then
		echo "error: refusing to stamp empty or unreadable VERSION: $src" >&2
		return 1
	fi
	mkdir -p "$target"
	out="$target/.agent-kit-version"
	if [ ! -L "$out" ] && [ "$src" -ef "$out" ]; then
		echo "error: refusing to overwrite kit VERSION in place: $src" >&2
		return 1
	fi
	tmp="$(mktemp "$target/.agent-kit-version-XXXXXX")" || return 1
	if ! cat "$src" >"$tmp" || [ ! -s "$tmp" ]; then
		rm -f "$tmp"
		echo "error: failed to write version pin: $out" >&2
		return 1
	fi
	chmod 0644 "$tmp"
	mv -f "$tmp" "$out"
}

install_agents_repo() {
	local target="$1"
	# The manifest is the role binding of record: a consuming repo's router
	# reads .agents/roles.json to pick a role's tier and model, and its
	# drift check compares that file against the kit. Install it alongside
	# the shims that were generated from it.
	mkdir -p "$target/.agents"
	ln -sfn "$KIT_DIR/agents/roles.json" "$target/.agents/roles.json"
	link_files "$KIT_DIR/agents/*.md" "$target/.agents/agents" copy # Muse rejects symlinked project definitions
	link_files "$KIT_DIR/.claude/agents/*.md" "$target/.claude/agents"
	link_files "$KIT_DIR/.codex/agents/*.toml" "$target/.codex/agents"
	link_files "$KIT_DIR/.opencode/agent/*.md" "$target/.opencode/agent"
	link_files "$KIT_DIR/.cursor/agents/*.md" "$target/.cursor/agents"
	link_files "$KIT_DIR/.agy/agents/*.md" "$target/.agy/agents"
	prune_dir "$target/.agents/agents" "$KIT_DIR/agents/*.md"
	prune_dir "$target/.claude/agents" "$KIT_DIR/.claude/agents/*.md"
	prune_dir "$target/.codex/agents" "$KIT_DIR/.codex/agents/*.toml"
	prune_dir "$target/.opencode/agent" "$KIT_DIR/.opencode/agent/*.md"
	prune_dir "$target/.cursor/agents" "$KIT_DIR/.cursor/agents/*.md"
	prune_dir "$target/.agy/agents" "$KIT_DIR/.agy/agents/*.md"
	# The launcher belongs in the consuming repo: scripts/goal-role-router.py
	# tells the coordinator to run `scripts/agent-roles.py muse-exec ROLE
	# TASK` and `codex-exec ROLE TASK`, so a repo that does not have it
	# loses the documented fallback for harnesses whose spawn tool cannot
	# select a custom role.
	mkdir -p "$target/scripts"
	ln -sfn "$KIT_DIR/agents/agent-roles.py" "$target/scripts/agent-roles.py"
	echo "installed kit agents into $target"
}

# Skill alias wrappers live in scripts/lib/install-aliases.sh to keep
# this entrypoint under the 500-line cap.
# shellcheck source=scripts/lib/install-aliases.sh
source "$KIT_DIR/scripts/lib/install-aliases.sh"
# shellcheck source=scripts/lib/install-hooks.sh
source "$KIT_DIR/scripts/lib/install-hooks.sh"
# shellcheck source=scripts/lib/install-prune.sh
source "$KIT_DIR/scripts/lib/install-prune.sh"
# shellcheck source=scripts/lib/install-hooks-global.sh
source "$KIT_DIR/scripts/lib/install-hooks-global.sh"
# shellcheck source=scripts/lib/install-hooks-global-claude.sh
source "$KIT_DIR/scripts/lib/install-hooks-global-claude.sh"
# shellcheck source=scripts/lib/install-hooks-global-opencode.sh
source "$KIT_DIR/scripts/lib/install-hooks-global-opencode.sh"
# shellcheck source=scripts/lib/install-hooks-agy.sh
source "$KIT_DIR/scripts/lib/install-hooks-agy.sh"
# shellcheck source=scripts/lib/install-uninstall.sh
source "$KIT_DIR/scripts/lib/install-uninstall.sh"
# shellcheck source=scripts/lib/install-select.sh
source "$KIT_DIR/scripts/lib/install-select.sh"
# shellcheck source=scripts/lib/install-opencode.sh
source "$KIT_DIR/scripts/lib/install-opencode.sh"
# shellcheck source=scripts/lib/install-version.sh
source "$KIT_DIR/scripts/lib/install-version.sh"
# shellcheck source=scripts/lib/install-doctor.sh
source "$KIT_DIR/scripts/lib/install-doctor.sh"

kit_maybe_reexec_staged "$@"
set -- ${KIT_PASSTHROUGH_ARGS[@]+"${KIT_PASSTHROUGH_ARGS[@]}"}

install_skills_global() {
	local harness dir
	for harness in "${selected[@]}"; do
		dir="$(skills_dir_for "$harness")"
		link_dir "$KIT_DIR/skills/core" "$dir"
		link_dir "$KIT_DIR/skills/eshu" "$dir"
		prune_dir "$dir" "$KIT_DIR/skills/core/*" "$KIT_DIR/skills/eshu/*"
	done
	kit_update_current_link "$KIT_DIR"
}

install_global() {
	install_skills_global
	install_agents_global
	kit_update_current_link "$KIT_DIR"
	echo "installed kit skills and agents globally from $KIT_DIR for: ${selected[*]}"
}

case "${1:-}" in
-h | --help)
	print_install_help
	;;
--doctor)
	install_doctor "${@:2}"
	;;
--pick)
	shift || true
	install_pick "$@"
	;;
--uninstall)
	uninstall_main "${@:2}" || exit 1
	;;
*)
	PARTS=""
	REST=()
	for _part_arg in "$@"; do
		case "$_part_arg" in
		--agents | --hooks | --rules | --skills)
			case " $PARTS " in
			*" ${_part_arg#--} "*) ;;
			*) PARTS="$PARTS ${_part_arg#--}" ;;
			esac
			;;
		--force)
			echo "error: --force is an uninstall-only flag" >&2
			exit 1
			;;
		*)
			REST+=("$_part_arg")
			;;
		esac
	done
	unset _part_arg
	if [ -n "${PARTS// /}" ]; then
		install_parts "$PARTS" -- ${REST[@]+"${REST[@]}"}
	else
		set -- ${REST[@]+"${REST[@]}"}
		MODE="${1:-}"
		case "$MODE" in
		--global)
			resolve_harnesses "${@:2}" || exit 1
			install_global
			;;
		--repo)
			TARGET="${2:-}"
			MANIFEST=""
			if [ "${3:-}" = "--aliases" ]; then
				if [ $# -ne 4 ] || [ -z "${4:-}" ]; then
					echo "usage: ./install.sh --repo /path/to/repo [--aliases manifest.tsv]" >&2
					exit 1
				fi
				MANIFEST="$4"
			elif [ $# -ne 2 ]; then
				echo "usage: ./install.sh --repo /path/to/repo [--aliases manifest.tsv]" >&2
				exit 1
			fi
			[ -n "$TARGET" ] || {
				echo "usage: ./install.sh --repo /path/to/repo [--aliases manifest.tsv]" >&2
				exit 1
			}
			mkdir -p "$TARGET/.agents/skills"
			if [ -n "$MANIFEST" ]; then
				ROWS="$(parse_alias_manifest "$MANIFEST")" || exit 1
				[ -n "$ROWS" ] || {
					echo "alias manifest is empty: $MANIFEST" >&2
					exit 1
				}
				link_skills_except "$TARGET/.agents/skills" "$ROWS"
				install_aliases_repo "$TARGET" "$MANIFEST" || exit 1
			else
				link_dir "$KIT_DIR/skills/core" "$TARGET/.agents/skills"
				link_dir "$KIT_DIR/skills/eshu" "$TARGET/.agents/skills"
			fi
			prune_dir "$TARGET/.agents/skills" "$KIT_DIR/skills/core/*" "$KIT_DIR/skills/eshu/*"
			stamp_version_pin "$TARGET"
			echo "installed kit skills into $TARGET/.agents/skills"
			;;
		*)
			echo "usage: ./install.sh [--version TAG] [--global [harness...|--all] | --repo /path/to/repo [--aliases manifest.tsv] | --agents|--hooks|--rules|--skills ... | --doctor [--repo DIR] | --uninstall ...]" >&2
			echo "run ./install.sh --help for the full reference" >&2
			exit 1
			;;
		esac
	fi
	;;
esac
