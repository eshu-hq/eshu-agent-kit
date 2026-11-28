# Diagnostic check (--doctor) for eshu-agent-kit installs. Sourced by
# install.sh; extracted to keep the entrypoint under the 500-line cap.
# shellcheck shell=bash

doctor_is_placeholder_author() { # <name> <email> -> 0 if bad/placeholder, 1 if ok
	local name="$1" email="$2" domain
	[ -n "$name" ] && [ "${#name}" -ge 2 ] || return 0
	case "$email" in
	*@*) domain="${email#*@}" ;;
	*) return 0 ;;
	esac
	case "$domain" in
	*.*) ;;
	*) return 0 ;;
	esac
	case "$domain" in
	localhost | example.com | example.org | example.net | *.local | *.internal | *.localdomain | *.lan | *.invalid | *.test | *.example)
		return 0
		;;
	esac
	return 1
}

doctor_check_skills_dir() { # <label> <dir>
	local label="$1" dir="$2" e broken=0 empty=0 count=0
	if [ ! -d "$dir" ]; then
		printf '  %-24s absent (%s)\n' "$label" "$dir"
		return 0
	fi
	for e in "$dir"/*; do
		[ -e "$e" ] || [ -L "$e" ] || continue
		count=$((count + 1))
		if [ -L "$e" ] && [ ! -e "$e" ]; then
			printf '  FAIL %-19s dangling symlink: %s -> %s\n' "$label" "$e" "$(readlink "$e")"
			broken=$((broken + 1))
			DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		elif [ -f "$e/SKILL.md" ] && [ ! -s "$e/SKILL.md" ]; then
			printf '  FAIL %-19s 0-byte SKILL.md: %s/SKILL.md\n' "$label" "$e"
			empty=$((empty + 1))
			DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		fi
	done
	if [ "$broken" -eq 0 ] && [ "$empty" -eq 0 ]; then
		printf '  OK   %-19s %d skill(s) (%s)\n' "$label" "$count" "$dir"
	fi
}

doctor_check_agents_dir() { # <label> <dir> <allow_symlink>
	local label="$1" dir="$2" allow_symlink="${3:-0}" f count=0 bad=0
	if [ ! -d "$dir" ]; then
		printf '  %-24s absent (%s)\n' "$label" "$dir"
		return 0
	fi
	for f in "$dir"/*; do
		[ -e "$f" ] || [ -L "$f" ] || continue
		count=$((count + 1))
		if [ -L "$f" ] && [ ! -e "$f" ]; then
			printf '  FAIL %-19s dangling symlink: %s -> %s\n' "$label" "$f" "$(readlink "$f")"
			bad=$((bad + 1))
			DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		elif [ -L "$f" ] && [ "$allow_symlink" = 0 ] && prune_owns_entry "$f"; then
			printf '  FAIL %-19s legacy agent symlink (re-run install.sh to replace): %s -> %s\n' "$label" "$f" "$(readlink "$f")"
			bad=$((bad + 1))
			DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		elif [ -f "$f" ] && [ ! -s "$f" ]; then
			printf '  FAIL %-19s 0-byte agent file: %s\n' "$label" "$f"
			bad=$((bad + 1))
			DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		fi
	done
	if [ "$bad" -eq 0 ]; then
		printf '  OK   %-19s %d agent(s) (%s)\n' "$label" "$count" "$dir"
	fi
}

doctor_check_tree_health() { # <label> <dir>
	local label="$1" dir="$2" f bad=0 count=0
	[ -d "$dir" ] || return 0
	while IFS= read -r f; do
		[ -n "$f" ] || continue
		count=$((count + 1))
		if [ -L "$f" ] && [ ! -e "$f" ]; then
			printf '  FAIL %-19s dangling symlink: %s -> %s\n' "$label" "$f" "$(readlink "$f")"
			bad=$((bad + 1))
			DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		elif [ -f "$f" ] && [ ! -s "$f" ]; then
			printf '  FAIL %-19s 0-byte file: %s\n' "$label" "$f"
			bad=$((bad + 1))
			DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		fi
	done < <(find "$dir" -maxdepth 3 \( -type f -o -type l \) 2>/dev/null | LC_ALL=C sort)
	if [ "$bad" -eq 0 ] && [ "$count" -gt 0 ]; then
		printf '  OK   %-19s %d file(s) (%s)\n' "$label" "$count" "$dir"
	fi
}

doctor_check_repo() { # <repo_dir>
	local repo="$1" kit_ver pin_ver
	printf '\nRepo checks (%s):\n' "$repo"
	if [ ! -d "$repo" ]; then
		printf '  FAIL repo                directory not found: %s\n' "$repo"
		DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
		return 0
	fi
	kit_ver="$(tr -d '[:space:]' <"$KIT_DIR/VERSION")"
	if [ -s "$repo/.agent-kit-version" ]; then
		pin_ver="$(tr -d '[:space:]' <"$repo/.agent-kit-version")"
		if [ "$pin_ver" = "$kit_ver" ]; then
			printf '  OK   version-pin         %s (matches kit %s)\n' "$pin_ver" "$kit_ver"
		else
			printf '  WARN version-pin         repo pins %s, running kit %s\n' "$pin_ver" "$kit_ver"
		fi
	else
		printf '  WARN version-pin         missing %s/.agent-kit-version\n' "$repo"
	fi
	doctor_check_skills_dir "repo:skills" "$repo/.agents/skills"
	doctor_check_agents_dir "repo:muse-agents" "$repo/.agents/agents" 0
	doctor_check_agents_dir "repo:claude-agents" "$repo/.claude/agents" 1
	doctor_check_agents_dir "repo:codex-agents" "$repo/.codex/agents" 1
	doctor_check_agents_dir "repo:opencode-agents" "$repo/.opencode/agent" 1
	doctor_check_agents_dir "repo:cursor-agents" "$repo/.cursor/agents" 1
	doctor_check_agents_dir "repo:agy-agents" "$repo/.agy/agents" 1
	doctor_check_tree_health "repo:claude-hooks" "$repo/.claude/hooks"
	doctor_check_tree_health "repo:muse-hooks" "$repo/.muse/hooks"
	doctor_check_tree_health "repo:agy-hooks" "$repo/.agy/hooks"
	doctor_check_tree_health "repo:claude-rules" "$repo/.claude/rules"
}

doctor_check_git_identity() {
	local name="" email=""
	command -v git >/dev/null 2>&1 || return 0
	name="$(git config user.name 2>/dev/null || true)"
	email="$(git config user.email 2>/dev/null || true)"
	printf '\nGit identity:\n'
	if [ -z "$name" ] && [ -z "$email" ]; then
		printf '  WARN git-identity        user.name and user.email are unset\n'
		printf '       fix: git config --global user.name "Your Name" && git config --global user.email "you@domain.com"\n'
	elif doctor_is_placeholder_author "$name" "$email"; then
		printf '  FAIL git-identity        user.name=%s user.email=%s (placeholder or invalid)\n' "${name:-<unset>}" "${email:-<unset>}"
		printf '       fix: git config --global user.name "Your Name" && git config --global user.email "you@domain.com"\n'
		DOCTOR_ISSUES=$((DOCTOR_ISSUES + 1))
	else
		printf '  OK   git-identity        %s <%s>\n' "$name" "$email"
	fi
}

install_doctor() {
	local repo="" a
	while [ $# -gt 0 ]; do
		a="$1"
		case "$a" in
		--repo)
			shift
			repo="${1:-}"
			[ -n "$repo" ] || {
				echo "usage: ./install.sh --doctor [--repo /path/to/repo]" >&2
				return 1
			}
			;;
		*)
			echo "usage: ./install.sh --doctor [--repo /path/to/repo]" >&2
			return 1
			;;
		esac
		shift
	done

	DOCTOR_ISSUES=0
	local kit_ver ddir vdir staged_list="" v cur_target=""
	kit_ver="$(tr -d '[:space:]' <"$KIT_DIR/VERSION")"
	ddir="$(kit_data_dir)"
	vdir="$(kit_versions_dir)"
	if [ -d "$vdir" ]; then
		for v in "$vdir"/*; do
			[ -d "$v" ] || continue
			staged_list="${staged_list:+$staged_list }$(basename "$v")"
		done
	fi
	[ -L "$ddir/current" ] && cur_target="$(readlink "$ddir/current" 2>/dev/null || true)"

	printf 'eshu-agent-kit doctor (%s)\n' "$kit_ver"
	printf '  source:          %s\n' "$KIT_DIR"
	printf '  staged versions: %s\n' "${staged_list:-none}"
	[ -n "$cur_target" ] && printf '  current link:    %s -> %s\n' "$ddir/current" "$cur_target"

	local detected=()
	detect_harnesses
	detected=("${DETECTED_HARNESSES[@]}")
	printf '  detected:        %s\n' "${detected[*]:-none}"

	printf '\nGlobal harnesses:\n'
	local h
	for h in "${HARNESSES[@]}"; do
		doctor_check_skills_dir "${h}:skills" "$(skills_dir_for "$h")"
		doctor_check_agents_dir "${h}:agents" "$(agents_dir_for "$h")" 0
	done
	doctor_check_tree_health "claude:global-hooks" "$HOME/.claude/agent-kit-hooks"
	doctor_check_tree_health "muse:global-hooks" "$(muse_config_dir)/agent-kit-hooks"
	doctor_check_tree_health "agy:global-hooks" "$HOME/.gemini/config/agent-kit-hooks"

	[ -n "$repo" ] && doctor_check_repo "$repo"
	doctor_check_git_identity

	printf '\n'
	if [ "$DOCTOR_ISSUES" -eq 0 ]; then
		printf 'doctor: OK (0 issues)\n'
		return 0
	fi
	printf 'doctor: %d issue(s) found\n' "$DOCTOR_ISSUES" >&2
	return 1
}
