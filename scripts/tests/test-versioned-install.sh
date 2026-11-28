#!/usr/bin/env bash
# Behavioural mirror for versioned runtime staging, curl|bash bootstrap,
# thin npx shim, cross-version pruning, model preservation, and --doctor.
set -euo pipefail

kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
unset XDG_CONFIG_HOME XDG_DATA_HOME ESHU_AGENT_KIT_DATA_DIR ESHU_AGENT_KIT_STAGED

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

sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | awk '{print $1}'
	else
		shasum -a 256 "$1" | awk '{print $1}'
	fi
}

build_release_tarball() { # <tag> <out_rel_root> [extra_skill_name]
	local tag="$1" root="$2" extra="${3:-}"
	local stg="${work}/build-${tag}"
	rm -rf "${stg}"
	mkdir -p "${stg}/eshu-agent-kit-${tag}" "${root}/${tag}"
	local item
	for item in .agy .claude .claude-plugin .codex .cursor .opencode agents bin hooks plugins rules scripts skills templates install.sh VERSION README.md package.json; do
		[ -e "${kit}/${item}" ] && cp -Rp "${kit}/${item}" "${stg}/eshu-agent-kit-${tag}/${item}"
	done
	rm -rf "${stg}/eshu-agent-kit-${tag}/scripts/tests" "${stg}/eshu-agent-kit-${tag}/hooks/tests"
	printf '%s\n' "${tag}" >"${stg}/eshu-agent-kit-${tag}/VERSION"
	if [ -n "${extra}" ]; then
		mkdir -p "${stg}/eshu-agent-kit-${tag}/skills/core/${extra}"
		printf -- '---\nname: %s\ndescription: synthetic\n---\nbody\n' "${extra}" \
			>"${stg}/eshu-agent-kit-${tag}/skills/core/${extra}/SKILL.md"
	fi
	local tgz="eshu-agent-kit-${tag}.tar.gz"
	tar -czf "${root}/${tag}/${tgz}" -C "${stg}" "eshu-agent-kit-${tag}"
	printf '%s  %s\n' "$(sha256_of "${root}/${tag}/${tgz}")" "${tgz}" >"${root}/${tag}/SHA256SUMS"
}

rel_root="${work}/releases"
build_release_tarball "v0.2.0" "${rel_root}" "old-version-skill"
build_release_tarball "v0.3.0" "${rel_root}"

# 1. --version stages tarball with SHA256SUMS verification, updates current link, and links skills into staged version.
h1="${work}/h1"
d1="${work}/data1"
mkdir -p "${h1}/.claude"
HOME="${h1}" ESHU_AGENT_KIT_DATA_DIR="${d1}" ESHU_AGENT_KIT_RELEASE_BASE="file://${rel_root}" \
	bash "${kit}/install.sh" --version v0.2.0 --global </dev/null >/dev/null 2>&1
if [ -d "${d1}/versions/v0.2.0" ] &&
	[ "$(readlink "${d1}/current")" = "${d1}/versions/v0.2.0" ] &&
	[ -L "${h1}/.claude/skills/old-version-skill" ] &&
	[ "$(readlink "${h1}/.claude/skills/old-version-skill")" = "${d1}/versions/v0.2.0/skills/core/old-version-skill/" ] &&
	[ ! -e "${h1}/.codex/skills" ]; then
	ok "--version v0.2.0 stages verified tarball, auto-detects claude, and links into staged dir"
else
	no "--version v0.2.0 stages verified tarball, auto-detects claude, and links into staged dir"
fi

# 2. Customize a Claude agent model, then upgrade to v0.3.0:
#    model choice survives AND stale skill from v0.2.0 is pruned.
sed -i.bak 's/^model: haiku$/model: custom-claude-model/' "${h1}/.claude/agents/scan-eshu.md"
rm -f "${h1}/.claude/agents/scan-eshu.md.bak"
HOME="${h1}" ESHU_AGENT_KIT_DATA_DIR="${d1}" ESHU_AGENT_KIT_RELEASE_BASE="file://${rel_root}" \
	bash "${kit}/install.sh" --version v0.3.0 --global </dev/null >/dev/null 2>&1
if [ "$(readlink "${d1}/current")" = "${d1}/versions/v0.3.0" ] &&
	[ ! -L "${h1}/.claude/skills/old-version-skill" ] &&
	grep -q '^model: custom-claude-model$' "${h1}/.claude/agents/scan-eshu.md"; then
	ok "upgrade v0.2.0 -> v0.3.0 prunes old staged skill and preserves custom agent model"
else
	no "upgrade v0.2.0 -> v0.3.0 prunes old staged skill and preserves custom agent model"
fi

# 3. Tampered SHA256SUMS fails closed (does not fall back or stage).
bad_rel="${work}/bad-releases"
build_release_tarball "v0.9.9" "${bad_rel}"
printf '0000000000000000000000000000000000000000000000000000000000000000  eshu-agent-kit-v0.9.9.tar.gz\n' \
	>"${bad_rel}/v0.9.9/SHA256SUMS"
if HOME="${h1}" ESHU_AGENT_KIT_DATA_DIR="${d1}" ESHU_AGENT_KIT_RELEASE_BASE="file://${bad_rel}" \
	bash "${kit}/install.sh" --version v0.9.9 --global claude </dev/null >/dev/null 2>&1; then
	no "tampered SHA256SUMS fails closed"
else
	[ ! -d "${d1}/versions/v0.9.9" ] &&
		ok "tampered SHA256SUMS fails closed" || no "tampered SHA256SUMS fails closed"
fi

# 4. --version pin --repo DIR reads DIR/.agent-kit-version and stages that tag.
rpin="${work}/repo-pin"
mkdir -p "${rpin}"
printf 'v0.2.0\n' >"${rpin}/.agent-kit-version"
dpin="${work}/data-pin"
HOME="${h1}" ESHU_AGENT_KIT_DATA_DIR="${dpin}" ESHU_AGENT_KIT_RELEASE_BASE="file://${rel_root}" \
	bash "${kit}/install.sh" --version pin --repo "${rpin}" >/dev/null 2>&1
if [ "$(readlink "${rpin}/.agents/skills/old-version-skill")" = "${dpin}/versions/v0.2.0/skills/core/old-version-skill/" ] &&
	[ "$(cat "${rpin}/.agent-kit-version")" = "v0.2.0" ]; then
	ok "--version pin --repo installs the exact pinned version"
else
	no "--version pin --repo installs the exact pinned version"
fi

# 5. Piped curl|bash simulation (stdin = install.sh) verifies checksum and stages cleanly.
hpipe="${work}/hpipe"
dpipe="${work}/data-pipe"
mkdir -p "${hpipe}/.claude"
HOME="${hpipe}" ESHU_AGENT_KIT_DATA_DIR="${dpipe}" ESHU_AGENT_KIT_RELEASE_BASE="file://${rel_root}" \
	bash -s -- --version v0.3.0 --global claude <"${kit}/install.sh" >/dev/null 2>&1
if [ -d "${dpipe}/versions/v0.3.0" ] &&
	[ "$(readlink "${hpipe}/.claude/skills/code-review")" = "${dpipe}/versions/v0.3.0/skills/eshu/code-review/" ] &&
	[ -s "${hpipe}/.claude/agents/scan-eshu.md" ]; then
	ok "piped curl|bash bootstrap verifies tarball and stages versioned runtime"
else
	no "piped curl|bash bootstrap verifies tarball and stages versioned runtime"
fi

# 6. --stage stages the local checkout without .git.
hstg="${work}/hstg"
dstg="${work}/data-stg"
kit_ver="$(tr -d '[:space:]' <"${kit}/VERSION")"
HOME="${hstg}" ESHU_AGENT_KIT_DATA_DIR="${dstg}" \
	bash "${kit}/install.sh" --stage --global claude </dev/null >/dev/null 2>&1
if [ -d "${dstg}/versions/${kit_ver}" ] && [ ! -e "${dstg}/versions/${kit_ver}/.git" ] &&
	[ "$(readlink "${hstg}/.claude/skills/code-review")" = "${dstg}/versions/${kit_ver}/skills/eshu/code-review/" ]; then
	ok "--stage installs from an immutable staged copy without .git"
else
	no "--stage installs from an immutable staged copy without .git"
fi

# 7. Thin npx shim stages into versions/<ver> so links survive deleting the unpacked npm dir.
if command -v node >/dev/null 2>&1; then
	ephemeral="${work}/ephemeral-npx"
	mkdir -p "${ephemeral}"
	for item in .agy .claude .claude-plugin .codex .cursor .opencode agents bin hooks plugins rules scripts skills templates install.sh VERSION README.md package.json; do
		[ -e "${kit}/${item}" ] && cp -Rp "${kit}/${item}" "${ephemeral}/${item}"
	done
	hnpx="${work}/hnpx"
	dnpx="${work}/data-npx"
	ver_out="$(node "${ephemeral}/bin/eshu-agent-kit.mjs" --version)"
	HOME="${hnpx}" ESHU_AGENT_KIT_DATA_DIR="${dnpx}" \
		node "${ephemeral}/bin/eshu-agent-kit.mjs" install --global claude </dev/null >/dev/null 2>&1
	rm -rf "${ephemeral}"
	if [ "${ver_out}" = "${kit_ver}" ] &&
		[ -s "${hnpx}/.claude/skills/code-review/SKILL.md" ] &&
		[ -s "${hnpx}/.claude/agents/scan-eshu.md" ] &&
		HOME="${hnpx}" ESHU_AGENT_KIT_DATA_DIR="${dnpx}" \
			bash "${dnpx}/current/install.sh" --doctor >/dev/null 2>&1; then
		ok "thin npx shim stages runtime that survives ephemeral cache deletion and passes doctor"
	else
		no "thin npx shim stages runtime that survives ephemeral cache deletion and passes doctor"
	fi
fi

# 8. --doctor passes on a healthy install and catches 0-byte agents, legacy symlinks, dangling skills, and placeholder git identity.
hdoc="${work}/hdoc"
ddoc="${work}/data-doc"
mkdir -p "${hdoc}/.claude"
HOME="${hdoc}" ESHU_AGENT_KIT_DATA_DIR="${ddoc}" \
	bash "${kit}/install.sh" --stage --global claude </dev/null >/dev/null 2>&1
if HOME="${hdoc}" ESHU_AGENT_KIT_DATA_DIR="${ddoc}" bash "${ddoc}/current/install.sh" --doctor >/dev/null 2>&1; then
	ok "--doctor exits 0 on a healthy staged install"
else
	no "--doctor exits 0 on a healthy staged install"
fi

# Inject 0-byte agent, legacy agent symlink, dangling skill symlink, and r <r@x> git identity.
: >"${hdoc}/.claude/agents/scan-eshu.md"
ln -sfn "${ddoc}/versions/${kit_ver}/.claude/agents/review-eshu.md" "${hdoc}/.claude/agents/review-eshu.md"
ln -sfn "/nonexistent/eshu-agent-kit/skills/gone" "${hdoc}/.claude/skills/dangling-skill"
printf '[user]\n\tname = r\n\temail = r@x\n' >"${hdoc}/.gitconfig"
set +e
doc_out="$(HOME="${hdoc}" ESHU_AGENT_KIT_DATA_DIR="${ddoc}" bash "${ddoc}/current/install.sh" --doctor 2>&1)"
doc_rc=$?
set -e
if [ "${doc_rc}" -ne 0 ] &&
	grep -q '0-byte agent file' <<<"${doc_out}" &&
	grep -q 'legacy agent symlink' <<<"${doc_out}" &&
	grep -q 'dangling symlink' <<<"${doc_out}" &&
	grep -q 'placeholder or invalid' <<<"${doc_out}"; then
	ok "--doctor flags 0-byte agent, legacy symlink, dangling skill, and placeholder git identity"
else
	no "--doctor flags 0-byte agent, legacy symlink, dangling skill, and placeholder git identity (rc=${doc_rc})"
fi

printf '\nversioned-install mirror: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
