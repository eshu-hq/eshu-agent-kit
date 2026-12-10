# Model discovery and interactive/scripted selection for global agent installs.
# Sourced by install.sh; extracted to keep the entrypoint under the 500-line cap.
# Bash 3.2 compatible (no associative arrays or mapfile).
# shellcheck shell=bash

KIT_MODEL_ALL_IDS=()
KIT_MODEL_ALL_HINTS=()
KIT_MODEL_LIVE_IDS=()
KIT_MODEL_VIEW_IDS=()
KIT_MODEL_VIEW_HINTS=()
KIT_MODEL_DISCOVERY_LIVE=0
KIT_MODEL_DISCOVERY_SOURCE=""
KIT_PICKED_MODEL=""
KIT_PICKED_EXPLICIT=0

kit_is_interactive() {
	[ -t 0 ] || [ "${ESHU_INSTALL_INTERACTIVE:-0}" = "1" ]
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

# Legacy single-prompt wrapper kept for callers outside configure_harness_models.
ask_model() {
	local label="$1" def="$2" ans=""
	printf '%s [%s]: ' "$label" "$def" >&2
	read -r ans || true
	printf '%s\n' "${ans:-$def}"
}

load_harness_models() {
	local harness="$1" installed_dir kind col1 col2 col3
	installed_dir="$(agents_dir_for "$harness")"
	KIT_MODEL_ALL_IDS=()
	KIT_MODEL_ALL_HINTS=()
	KIT_MODEL_LIVE_IDS=()
	KIT_MODEL_VIEW_IDS=()
	KIT_MODEL_VIEW_HINTS=()
	KIT_MODEL_DISCOVERY_LIVE=0
	KIT_MODEL_DISCOVERY_SOURCE="kit defaults"

	while IFS=$'\t' read -r kind col1 col2 col3; do
		case "$kind" in
		META)
			KIT_MODEL_DISCOVERY_LIVE="${col1:-0}"
			KIT_MODEL_DISCOVERY_SOURCE="${col2:-kit defaults}"
			;;
		MODEL)
			KIT_MODEL_ALL_IDS+=("$col1")
			KIT_MODEL_ALL_HINTS+=("${col3:-}")
			if [ "${col2:-0}" = "1" ]; then
				KIT_MODEL_LIVE_IDS+=("$col1")
			fi
			;;
		esac
	done < <(python3 "$KIT_DIR/scripts/lib/install_models_discover.py" discover "$harness" "$KIT_DIR/agents/roles.json" "$installed_dir")

	if [ "${#KIT_MODEL_ALL_IDS[@]}" -gt 0 ] && [ "${#KIT_MODEL_ALL_IDS[@]}" -le 25 ]; then
		KIT_MODEL_VIEW_IDS=("${KIT_MODEL_ALL_IDS[@]}")
		KIT_MODEL_VIEW_HINTS=("${KIT_MODEL_ALL_HINTS[@]}")
	fi
}

model_is_available() { # <harness> <model>
	local harness="$1" model="$2" base item
	[ "$KIT_MODEL_DISCOVERY_LIVE" = "1" ] || return 0
	[ -n "$model" ] || return 0
	base="$model"
	[ "$harness" = "opencode" ] && base="${model%%#*}"
	for item in "${KIT_MODEL_LIVE_IDS[@]}"; do
		[ "$item" = "$base" ] && return 0
	done
	return 1
}

print_model_view() { # <heading> [detail]
	local heading="$1" detail="${2:-}" i hint
	if [ -n "$detail" ]; then
		printf '%s (%d, %s):\n' "$heading" "${#KIT_MODEL_VIEW_IDS[@]}" "$detail" >&2
	else
		printf '%s (%d):\n' "$heading" "${#KIT_MODEL_VIEW_IDS[@]}" >&2
	fi
	i=0
	while [ "$i" -lt "${#KIT_MODEL_VIEW_IDS[@]}" ]; do
		hint="${KIT_MODEL_VIEW_HINTS[$i]}"
		if [ -n "$hint" ]; then
			printf '  %2d) %s  [%s]\n' "$((i + 1))" "${KIT_MODEL_VIEW_IDS[$i]}" "$hint" >&2
		else
			printf '  %2d) %s\n' "$((i + 1))" "${KIT_MODEL_VIEW_IDS[$i]}" >&2
		fi
		i=$((i + 1))
	done
}

print_provider_summary() { # <harness>
	local harness="$1"
	printf '%s\n' "${KIT_MODEL_ALL_IDS[@]}" |
		python3 "$KIT_DIR/scripts/lib/install_models_discover.py" provider-summary "$harness" "$KIT_MODEL_DISCOVERY_SOURCE" >&2
}

filter_models_view() { # <query>
	local raw_q="$1" q_lc i id id_lc
	local -a next_ids=() next_hints=()
	q_lc="$(printf '%s' "$raw_q" | tr '[:upper:]' '[:lower:]')"
	if [ "$q_lc" = "all" ] || [ "$q_lc" = "*" ] || [ -z "$q_lc" ]; then
		if [ "${#KIT_MODEL_ALL_IDS[@]}" -eq 0 ]; then
			printf 'no discovered models to list\n' >&2
			return 1
		fi
		KIT_MODEL_VIEW_IDS=("${KIT_MODEL_ALL_IDS[@]}")
		KIT_MODEL_VIEW_HINTS=("${KIT_MODEL_ALL_HINTS[@]}")
		print_model_view "All models"
		return 0
	fi
	i=0
	while [ "$i" -lt "${#KIT_MODEL_ALL_IDS[@]}" ]; do
		id="${KIT_MODEL_ALL_IDS[$i]}"
		id_lc="$(printf '%s' "$id" | tr '[:upper:]' '[:lower:]')"
		case "$id_lc" in
		*"$q_lc"*)
			next_ids+=("$id")
			next_hints+=("${KIT_MODEL_ALL_HINTS[$i]}")
			;;
		esac
		i=$((i + 1))
	done
	if [ "${#next_ids[@]}" -eq 0 ]; then
		printf 'no models matching "%s" (try /all or another /query)\n' "$raw_q" >&2
		return 1
	fi
	KIT_MODEL_VIEW_IDS=("${next_ids[@]}")
	KIT_MODEL_VIEW_HINTS=("${next_hints[@]}")
	print_model_view "Matches for \"$raw_q\""
	return 0
}

# Prompt for one model without running in a subshell, so /query filters persist
# across subsequent prompts. Sets KIT_PICKED_MODEL and KIT_PICKED_EXPLICIT.
prompt_model() { # <label> <default> <harness>
	local label="$1" def="$2" harness="$3" ans trimmed q num variant chosen confirm confirm_lc
	KIT_PICKED_MODEL="$def"
	KIT_PICKED_EXPLICIT=0
	while true; do
		if [ -n "$def" ] && ! model_is_available "$harness" "$def"; then
			printf '%s [%s (not in %s)]: ' "$label" "$def" "$KIT_MODEL_DISCOVERY_SOURCE" >&2
		else
			printf '%s [%s]: ' "$label" "$def" >&2
		fi
		if ! IFS= read -r ans; then
			KIT_PICKED_MODEL="$def"
			KIT_PICKED_EXPLICIT=0
			return 0
		fi
		trimmed="$(printf '%s' "$ans" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
		if [ -z "$trimmed" ]; then
			KIT_PICKED_MODEL="$def"
			KIT_PICKED_EXPLICIT=0
			return 0
		fi
		case "$trimmed" in
		'?')
			if [ "${#KIT_MODEL_VIEW_IDS[@]}" -gt 0 ]; then
				print_model_view "Available models"
			elif [ "${#KIT_MODEL_ALL_IDS[@]}" -gt 0 ]; then
				print_provider_summary "$harness"
			else
				printf 'no discovered models; enter a model ID or press Enter for default\n' >&2
			fi
			continue
			;;
		/* | \?*)
			q="${trimmed#?}"
			filter_models_view "$q" || true
			continue
			;;
		esac
		if printf '%s\n' "$trimmed" | grep -Eq '^[0-9]+(#[^[:space:]]+)?$'; then
			num="${trimmed%%#*}"
			if [ "${#KIT_MODEL_VIEW_IDS[@]}" -eq 0 ]; then
				printf 'no numbered list active yet; enter /query (e.g. /copilot or /all) to list models first\n' >&2
				continue
			fi
			if [ "${#num}" -gt 6 ]; then
				printf 'invalid selection: %s (choose 1-%d, /query, a model ID, or Enter for default)\n' "$num" "${#KIT_MODEL_VIEW_IDS[@]}" >&2
				continue
			fi
			num="$((10#$num))"
			variant=""
			case "$trimmed" in
			*#*) variant="${trimmed#*#}" ;;
			esac
			if [ "$num" -lt 1 ] || [ "$num" -gt "${#KIT_MODEL_VIEW_IDS[@]}" ]; then
				printf 'invalid selection: %s (choose 1-%d, /query, a model ID, or Enter for default)\n' "$num" "${#KIT_MODEL_VIEW_IDS[@]}" >&2
				continue
			fi
			chosen="${KIT_MODEL_VIEW_IDS[$((num - 1))]}"
			if [ -n "$variant" ]; then
				chosen="${chosen%%#*}#$variant"
			fi
			printf '  -> %s\n' "$chosen" >&2
			KIT_PICKED_MODEL="$chosen"
			KIT_PICKED_EXPLICIT=1
			return 0
		fi
		if kit_is_interactive && [ "$KIT_MODEL_DISCOVERY_LIVE" = "1" ] && ! model_is_available "$harness" "$trimmed"; then
			printf "warning: '%s' is not in %s. Use anyway? [y/N]: " "$trimmed" "$KIT_MODEL_DISCOVERY_SOURCE" >&2
			if ! IFS= read -r confirm; then
				KIT_PICKED_MODEL="$def"
				KIT_PICKED_EXPLICIT=0
				return 0
			fi
			confirm_lc="$(printf '%s' "$confirm" | tr '[:upper:]' '[:lower:]')"
			case "$confirm_lc" in
			y | yes) ;;
			*) continue ;;
			esac
		fi
		KIT_PICKED_MODEL="$trimmed"
		KIT_PICKED_EXPLICIT=1
		return 0
	done
}

# Unified model configuration and agent file writer for one global harness.
configure_harness_models() { # <harness>
	local harness="$1" config="" current_main="" main=""
	local -a role_files=() role_names=() role_tiers=() role_defs=() role_chosen=()
	local f role tier def cfg r_name r_tier i missing_count=0 first_missing=""
	local mode="r" def_mode="k" ans ans_lc filt tier_table

	if [ "$harness" = "opencode" ]; then
		config="$HOME/.config/opencode/opencode.jsonc"
		current_main="$(opencode_config_value "$config" model)"
		main="$current_main"
	fi

	load_harness_models "$harness"
	tier_table="$(python3 "$KIT_DIR/scripts/lib/install_models_discover.py" role-tiers "$KIT_DIR/agents/roles.json")"

	for f in $(agents_src_for "$harness"); do
		[ -f "$f" ] || continue
		role="$(basename "$f")"
		role="${role%.*}"
		tier="$(printf '%s\n' "$tier_table" | awk -F'\t' -v r="$role" '$1==r {print $2; exit}')"
		if [ "$harness" = "opencode" ]; then
			def="$(agent_model_default opencode "$role")"
			cfg="$(opencode_config_value "$config" get "$role")"
			[ -n "$cfg" ] && def="$cfg"
		else
			def="$(agent_installed_model "$harness" "$role")"
			[ -n "$def" ] || def="$(agent_model_default "$harness" "$role")"
		fi
		role_files+=("$f")
		role_names+=("$role")
		role_tiers+=("$tier")
		role_defs+=("$def")
		role_chosen+=("$def")
	done

	printf '\n=== Agent models for %s ===\n' "$harness" >&2
	if [ "${#KIT_MODEL_ALL_IDS[@]}" -eq 0 ]; then
		printf 'No model list discovered; enter model IDs directly or press Enter to keep defaults.\n' >&2
	elif [ "${#KIT_MODEL_VIEW_IDS[@]}" -gt 0 ]; then
		print_model_view "Available models for $harness" "from $KIT_MODEL_DISCOVERY_SOURCE"
	else
		print_provider_summary "$harness"
	fi
	if [ "$harness" = "opencode" ]; then
		printf 'Tip: enter a number (or N#variant, e.g. 2#high), /query to search (/all for all), a model ID, or Enter for default.\n' >&2
	else
		printf 'Tip: enter a number, /query to search, a model ID, or Enter for default.\n' >&2
	fi

	if [ "$KIT_MODEL_DISCOVERY_LIVE" = "1" ]; then
		if [ "$harness" = "opencode" ] && [ -n "$current_main" ] && ! model_is_available "$harness" "$current_main"; then
			missing_count=$((missing_count + 1))
			first_missing="$current_main"
		fi
		i=0
		while [ "$i" -lt "${#role_defs[@]}" ]; do
			if ! model_is_available "$harness" "${role_defs[$i]}"; then
				missing_count=$((missing_count + 1))
				[ -n "$first_missing" ] || first_missing="${role_defs[$i]}"
			fi
			i=$((i + 1))
		done
		if [ "$missing_count" -gt 0 ]; then
			printf 'warning: %d default model(s) for %s are not in %s (e.g. %s)\n' \
				"$missing_count" "$harness" "$KIT_MODEL_DISCOVERY_SOURCE" "$first_missing" >&2
		fi
	fi

	if kit_is_interactive; then
		[ "$missing_count" -gt 0 ] && def_mode="t" || def_mode="k"
		while true; do
			printf 'Configure %s models: (t)ier [fast/workhorse/deep/arbiter], per-(r)ole [%d roles], or (k)eep defaults? [%s]: ' \
				"$harness" "${#role_names[@]}" "$def_mode" >&2
			if ! IFS= read -r ans; then
				mode="k"
				break
			fi
			ans_lc="$(printf '%s' "$ans" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')"
			[ -n "$ans_lc" ] || ans_lc="$def_mode"
			case "$ans_lc" in
			t | tier)
				mode="t"
				break
				;;
			r | role | roles)
				mode="r"
				break
				;;
			k | keep)
				mode="k"
				break
				;;
			*)
				printf 'enter t (tier), r (per-role), or k (keep defaults)\n' >&2
				;;
			esac
		done

		if [ "$mode" != "k" ] && [ "${#KIT_MODEL_ALL_IDS[@]}" -gt 25 ]; then
			printf 'Filter %s models by provider or keyword (e.g. github-copilot, claude, or Enter to skip): ' "$harness" >&2
			if IFS= read -r filt; then
				filt="$(printf '%s' "$filt" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
				[ -n "$filt" ] && { filter_models_view "${filt#/}" || true; }
			fi
		fi
	fi

	case "$mode" in
	k) : ;;
	t)
		if [ "$harness" = "opencode" ]; then
			prompt_model "the main model" "$current_main" opencode
			main="$KIT_PICKED_MODEL"
		fi
		local tier_list="fast workhorse deep arbiter" t_name t_roles t_def t_mixed label
		i=0
		while [ "$i" -lt "${#role_tiers[@]}" ]; do
			r_tier="${role_tiers[$i]}"
			if [ -n "$r_tier" ]; then
				case " $tier_list " in
				*" $r_tier "*) ;;
				*) tier_list="$tier_list $r_tier" ;;
				esac
			fi
			i=$((i + 1))
		done
		for t_name in $tier_list; do
			t_roles=""
			t_def=""
			t_mixed=0
			i=0
			while [ "$i" -lt "${#role_names[@]}" ]; do
				if [ "${role_tiers[$i]}" = "$t_name" ]; then
					r_name="${role_names[$i]}"
					t_roles="${t_roles:+$t_roles, }$r_name"
					if [ -z "$t_def" ]; then
						t_def="${role_defs[$i]}"
					elif [ "${role_defs[$i]}" != "$t_def" ]; then
						t_mixed=1
					fi
				fi
				i=$((i + 1))
			done
			[ -n "$t_roles" ] || continue
			if [ "$t_mixed" = "1" ]; then
				label="$t_name tier ($t_roles; mixed - Enter keeps each)"
			else
				label="$t_name tier ($t_roles)"
			fi
			prompt_model "$label" "$t_def" "$harness"
			if [ "$KIT_PICKED_EXPLICIT" = "1" ]; then
				i=0
				while [ "$i" -lt "${#role_names[@]}" ]; do
					[ "${role_tiers[$i]}" = "$t_name" ] && role_chosen[$i]="$KIT_PICKED_MODEL"
					i=$((i + 1))
				done
			fi
		done
		i=0
		while [ "$i" -lt "${#role_names[@]}" ]; do
			if [ -z "${role_tiers[$i]}" ]; then
				prompt_model "${role_names[$i]}" "${role_defs[$i]}" "$harness"
				role_chosen[$i]="$KIT_PICKED_MODEL"
			fi
			i=$((i + 1))
		done
		;;
	r)
		if [ "$harness" = "opencode" ]; then
			prompt_model "the main model" "$current_main" opencode
			main="$KIT_PICKED_MODEL"
		fi
		i=0
		while [ "$i" -lt "${#role_names[@]}" ]; do
			r_name="${role_names[$i]}"
			r_tier="${role_tiers[$i]}"
			if [ -n "$r_tier" ]; then
				prompt_model "$r_name ($r_tier)" "${role_defs[$i]}" "$harness"
			else
				prompt_model "$r_name" "${role_defs[$i]}" "$harness"
			fi
			role_chosen[$i]="$KIT_PICKED_MODEL"
			i=$((i + 1))
		done
		;;
	esac

	local -a pairs=()
	i=0
	while [ "$i" -lt "${#role_files[@]}" ]; do
		write_agent_file "${role_files[$i]}" "$(agents_dir_for "$harness")" "${role_chosen[$i]}"
		pairs+=("${role_names[$i]}" "${role_chosen[$i]}")
		i=$((i + 1))
	done

	if [ "$harness" = "opencode" ]; then
		merge_opencode_config "$main" "${pairs[@]}"
		prune_dir "$HOME/.config/opencode/agents" "$KIT_DIR/.opencode/agent/*.md"
		echo "installed kit agents for opencode (model choices recorded in $config)"
	else
		prune_dir "$(agents_dir_for "$harness")" "$(agents_src_for "$harness")"
		echo "installed kit agents for $harness"
	fi
}
