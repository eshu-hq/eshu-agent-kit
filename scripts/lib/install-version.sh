# Versioned runtime staging for install.sh. Sourced by install.sh; extracted
# to keep the entrypoint under the 500-line cap.
# shellcheck shell=bash
#
# Stages immutable per-version kit trees under:
#   ${ESHU_AGENT_KIT_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/eshu-agent-kit}/versions/<tag>/
# so harnesses link into a pinned version instead of a mutable dev checkout.
# Supports release tarballs with SHA256SUMS verification, shallow git tag
# fallback, --version pin (reads <repo>/.agent-kit-version), and --stage
# (stages the current local checkout).

kit_data_dir() {
	if [ -n "${ESHU_AGENT_KIT_DATA_DIR:-}" ]; then
		printf '%s\n' "$ESHU_AGENT_KIT_DATA_DIR"
	else
		printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/eshu-agent-kit"
	fi
}

kit_versions_dir() {
	printf '%s/versions\n' "$(kit_data_dir)"
}

kit_sha256_file() {
	local file="$1"
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$file" | awk '{print $1}'
	elif command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$file" | awk '{print $1}'
	else
		python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$file"
	fi
}

kit_normalize_version() {
	local raw="$1"
	case "$raw" in
	latest | pin | main) printf '%s\n' "$raw" ;;
	v[0-9]*)
		printf '%s\n' "$raw"
		;;
	[0-9]*.[0-9]*)
		printf 'v%s\n' "$raw"
		;;
	*)
		echo "error: invalid --version value: $raw (expected vX.Y.Z, latest, pin, or main)" >&2
		return 1
		;;
	esac
}

kit_resolve_latest_tag() {
	local api="${ESHU_AGENT_KIT_RELEASES_API:-https://api.github.com/repos/eshu-hq/eshu-agent-kit/releases/latest}"
	local repo="${ESHU_AGENT_KIT_REPO_URL:-https://github.com/eshu-hq/eshu-agent-kit.git}"
	local tag=""
	if command -v curl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
		tag="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$api" 2>/dev/null |
			python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("tag_name",""))' 2>/dev/null || true)"
	fi
	if [ -z "$tag" ] && command -v git >/dev/null 2>&1; then
		tag="$(git ls-remote --tags --refs "$repo" 'v*' 2>/dev/null |
			awk -F/ '{print $NF}' | sort -V | tail -n 1 || true)"
	fi
	if [ -z "$tag" ]; then
		echo "error: could not resolve latest release tag from $api or $repo" >&2
		return 1
	fi
	printf '%s\n' "$tag"
}

kit_stage_from_tarball() { # <tag> <tmp_dir>
	local tag="$1" tmp="$2"
	local base="${ESHU_AGENT_KIT_RELEASE_BASE:-https://github.com/eshu-hq/eshu-agent-kit/releases/download}"
	local tgz_name="eshu-agent-kit-${tag}.tar.gz"
	local tgz_url="${base%/}/${tag}/${tgz_name}"
	local sums_url="${base%/}/${tag}/SHA256SUMS"
	local dl="$tmp/.dl"
	command -v curl >/dev/null 2>&1 || return 1
	mkdir -p "$dl"
	curl -fsSL "$tgz_url" -o "$dl/$tgz_name" 2>/dev/null || return 1
	if curl -fsSL "$sums_url" -o "$dl/SHA256SUMS" 2>/dev/null; then
		local want got
		want="$(awk -v f="$tgz_name" '$2 == f || $2 == "*"f {print $1; exit}' "$dl/SHA256SUMS")"
		if [ -z "$want" ]; then
			echo "error: SHA256SUMS for $tag does not list $tgz_name" >&2
			return 2
		fi
		got="$(kit_sha256_file "$dl/$tgz_name")"
		if [ "$got" != "$want" ]; then
			echo "error: checksum mismatch for $tgz_name (want $want, got $got)" >&2
			return 2
		fi
	elif [ "${ESHU_AGENT_KIT_ALLOW_UNVERIFIED_TARBALL:-0}" != "1" ]; then
		echo "error: missing SHA256SUMS for release tarball $tgz_url" >&2
		return 2
	fi
	mkdir -p "$tmp/unpack"
	tar -xzf "$dl/$tgz_name" -C "$tmp/unpack" || return 2
	if [ -f "$tmp/unpack/eshu-agent-kit-${tag}/install.sh" ]; then
		mv "$tmp/unpack/eshu-agent-kit-${tag}" "$tmp/tree"
	elif [ -f "$tmp/unpack/package/install.sh" ]; then
		mv "$tmp/unpack/package" "$tmp/tree"
	elif [ -f "$tmp/unpack/install.sh" ]; then
		mv "$tmp/unpack" "$tmp/tree"
	else
		echo "error: release tarball $tgz_name is missing install.sh" >&2
		return 2
	fi
	rm -rf "$dl" "$tmp/unpack"
	return 0
}

kit_stage_from_git() { # <tag> <tmp_dir>
	local tag="$1" tmp="$2"
	local repo="${ESHU_AGENT_KIT_REPO_URL:-https://github.com/eshu-hq/eshu-agent-kit.git}"
	command -v git >/dev/null 2>&1 || return 1
	git clone --depth 1 --branch "$tag" --quiet "$repo" "$tmp/tree" 2>/dev/null || return 1
	rm -rf "$tmp/tree/.git"
	return 0
}

# kit_stage_version <tag> [refresh] -- ensure an immutable copy of <tag> is
# staged under $(kit_versions_dir)/<tag> and print its absolute path.
kit_stage_version() {
	local tag="$1" refresh="${2:-0}" vdir dest tmp rc
	vdir="$(kit_versions_dir)"
	dest="$vdir/$tag"
	if [ "$refresh" != "1" ] && [ -f "$dest/install.sh" ] && [ -s "$dest/VERSION" ]; then
		printf '%s\n' "$dest"
		return 0
	fi
	mkdir -p "$vdir"
	tmp="$(mktemp -d "$vdir/.stage-${tag}-XXXXXX")" || return 1
	rc=0
	kit_stage_from_tarball "$tag" "$tmp" || rc=$?
	if [ "$rc" -eq 2 ]; then
		rm -rf "$tmp"
		return 1
	fi
	if [ "$rc" -ne 0 ]; then
		if ! kit_stage_from_git "$tag" "$tmp"; then
			rm -rf "$tmp"
			echo "error: could not fetch eshu-agent-kit $tag from release tarball or git" >&2
			return 1
		fi
	fi
	if [ ! -f "$tmp/tree/install.sh" ] || [ ! -s "$tmp/tree/VERSION" ]; then
		rm -rf "$tmp"
		echo "error: staged tree for $tag is incomplete (missing install.sh or VERSION)" >&2
		return 1
	fi
	chmod +x "$tmp/tree/install.sh"
	if [ -d "$dest" ]; then
		rm -rf "${dest}.old.$$"
		mv "$dest" "${dest}.old.$$"
	fi
	if ! mv "$tmp/tree" "$dest"; then
		[ -d "${dest}.old.$$" ] && mv "${dest}.old.$$" "$dest"
		rm -rf "$tmp"
		return 1
	fi
	rm -rf "${dest}.old.$$" "$tmp"
	printf '%s\n' "$dest"
}

# kit_stage_local_checkout <src_dir> -- stage a local checkout (without .git)
# into $(kit_versions_dir)/<VERSION> and print the staged directory path.
kit_stage_local_checkout() {
	local src="$1" ver vdir dest tmp
	if [ ! -s "$src/VERSION" ] || [ ! -f "$src/install.sh" ]; then
		echo "error: cannot stage local checkout without VERSION and install.sh: $src" >&2
		return 1
	fi
	ver="$(tr -d '[:space:]' <"$src/VERSION")"
	vdir="$(kit_versions_dir)"
	dest="$vdir/$ver"
	mkdir -p "$vdir"
	tmp="$(mktemp -d "$vdir/.stage-local-XXXXXX")" || return 1
	mkdir -p "$tmp/tree"
	local item
	for item in .agy .claude .claude-plugin .codex .cursor .opencode agents bin docs hooks plugins rules scripts skills templates install.sh VERSION README.md CHANGELOG.md CONTRIBUTING.md LICENSE NOTICE SECURITY.md package.json; do
		if [ -e "$src/$item" ]; then
			cp -Rp "$src/$item" "$tmp/tree/$item" || {
				rm -rf "$tmp"
				return 1
			}
		fi
	done
	rm -rf "$tmp/tree/.git"
	chmod +x "$tmp/tree/install.sh"
	if [ -d "$dest" ]; then
		rm -rf "${dest}.old.$$"
		mv "$dest" "${dest}.old.$$"
	fi
	if ! mv "$tmp/tree" "$dest"; then
		[ -d "${dest}.old.$$" ] && mv "${dest}.old.$$" "$dest"
		rm -rf "$tmp"
		return 1
	fi
	rm -rf "${dest}.old.$$" "$tmp"
	printf '%s\n' "$dest"
}

kit_update_current_link() {
	local staged="$1" ddir
	[ "${ESHU_AGENT_KIT_STAGED:-0}" = "1" ] || return 0
	ddir="$(kit_data_dir)"
	mkdir -p "$ddir"
	ln -sfn "$staged" "$ddir/current"
}

# kit_find_repo_arg "$@" -- print the path following --repo if present.
kit_find_repo_arg() {
	while [ $# -gt 0 ]; do
		if [ "$1" = "--repo" ] && [ $# -ge 2 ]; then
			printf '%s\n' "$2"
			return 0
		fi
		shift
	done
}

# kit_maybe_reexec_staged "$@" -- inspect --version / --stage / --refresh.
# If versioned staging is requested, stage the target tree and exec its
# install.sh with the version flags stripped; otherwise populate
# KIT_PASSTHROUGH_ARGS for normal execution.
kit_maybe_reexec_staged() {
	local ver="" stage_local=0 refresh=0 next_ver=0 a repo_dir staged
	KIT_PASSTHROUGH_ARGS=()
	for a in "$@"; do
		if [ "$next_ver" = 1 ]; then
			ver="$a"
			next_ver=0
			continue
		fi
		case "$a" in
		--version) next_ver=1 ;;
		--version=*) ver="${a#--version=}" ;;
		--stage) stage_local=1 ;;
		--refresh) refresh=1 ;;
		*) KIT_PASSTHROUGH_ARGS+=("$a") ;;
		esac
	done
	if [ "$next_ver" = 1 ]; then
		echo "error: --version requires a value (vX.Y.Z, latest, pin, or main)" >&2
		exit 1
	fi
	if [ -z "$ver" ] && [ "$stage_local" = 0 ]; then
		return 0
	fi
	if [ -n "$ver" ]; then
		ver="$(kit_normalize_version "$ver")" || exit 1
		if [ "$ver" = "latest" ]; then
			ver="$(kit_resolve_latest_tag)" || exit 1
		elif [ "$ver" = "pin" ]; then
			repo_dir="$(kit_find_repo_arg ${KIT_PASSTHROUGH_ARGS[@]+"${KIT_PASSTHROUGH_ARGS[@]}"})"
			if [ -z "$repo_dir" ] || [ ! -s "$repo_dir/.agent-kit-version" ]; then
				echo "error: --version pin requires --repo DIR with a non-empty .agent-kit-version" >&2
				exit 1
			fi
			ver="$(tr -d '[:space:]' <"$repo_dir/.agent-kit-version")"
			ver="$(kit_normalize_version "$ver")" || exit 1
		fi
		staged="$(kit_stage_version "$ver" "$refresh")" || exit 1
	else
		staged="$(kit_stage_local_checkout "$KIT_DIR")" || exit 1
	fi
	ESHU_AGENT_KIT_STAGED=1 exec bash "$staged/install.sh" ${KIT_PASSTHROUGH_ARGS[@]+"${KIT_PASSTHROUGH_ARGS[@]}"}
}
