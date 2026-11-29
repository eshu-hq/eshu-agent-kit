#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Hermetic tests for scripts/watch-pr.sh using a stubbed `gh` binary.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WATCH="${KIT_DIR}/scripts/watch-pr.sh"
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

# Build a stub `gh` that pops sequential JSON fixtures per subcommand.
mkdir -p "${work}/bin"
cat >"${work}/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
sub="${1:-}"
case "${sub}" in
repo)
	printf 'acme/widget\n'
	exit 0
	;;
auth)
	printf 'stub-token\n'
	exit 0
	;;
pr)
	printf 'Working...\n' >&2
	idx_file="${STUB_DIR}/pr.idx"
	n=1
	[ -f "${idx_file}" ] && n=$(( $(cat "${idx_file}") + 1 ))
	printf '%s' "${n}" >"${idx_file}"
	f="${STUB_DIR}/pr.${n}.json"
	[ -f "${f}" ] || f="${STUB_DIR}/pr.last.json"
	cat "${f}"
	exit 0
	;;
api)
	idx_file="${STUB_DIR}/api.idx"
	n=1
	[ -f "${idx_file}" ] && n=$(( $(cat "${idx_file}") + 1 ))
	printf '%s' "${n}" >"${idx_file}"
	f="${STUB_DIR}/api.${n}.txt"
	[ -f "${f}" ] || f="${STUB_DIR}/api.last.txt"
	cat "${f}"
	exit 0
	;;
esac
exit 1
EOF
chmod +x "${work}/bin/gh" "${WATCH}"

# 1. Usage / bad PR / missing flag values / invalid numeric flags exit 2 without hanging, and --help shows <pr>.
help_out="$(bash "${WATCH}" --help 2>&1)"
if ! bash "${WATCH}" >/dev/null 2>&1 &&
	! bash "${WATCH}" abc >/dev/null 2>&1 &&
	! bash "${WATCH}" --repo >/dev/null 2>&1 &&
	! bash "${WATCH}" --interval >/dev/null 2>&1 &&
	! bash "${WATCH}" --interval abc 455 >/dev/null 2>&1 &&
	! bash "${WATCH}" --stable-reads 0 455 >/dev/null 2>&1 &&
	! bash "${WATCH}" --max-polls nope 455 >/dev/null 2>&1 &&
	grep -q '<pr>' <<<"${help_out}" &&
	grep -q -- '--max-polls' <<<"${help_out}"; then
	ok "rejects bad PRs, missing flag values, and invalid numbers, and --help prints full usage"
else
	no "rejects bad PRs, missing flag values, and invalid numbers, and --help prints full usage"
fi

# 2. GREEN requires 2 stable reads + required context (negative leg pins threshold=2); unchanged poll stays silent; MERGED exits with WATCH state=done.
c2="${work}/c2"
mkdir -p "${c2}"
cat >"${c2}/pr.1.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"aaaa111122223333","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SUCCESS"}]}
EOF
cp "${c2}/pr.1.json" "${c2}/pr.2.json"
cat >"${c2}/pr.3.json" <<'EOF'
{"state":"MERGED","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"aaaa111122223333","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SUCCESS"}]}
EOF
printf '0\n' >"${c2}/api.last.txt"

c2_neg="${work}/c2_neg"
mkdir -p "${c2_neg}"
cp "${c2}/pr.1.json" "${c2_neg}/pr.last.json"
printf '0\n' >"${c2_neg}/api.last.txt"
out2_neg="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c2_neg}" bash "${WATCH}" --interval 0 --stable-reads 2 --required ci-complete --max-polls 1 455)"

out2="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c2}" bash "${WATCH}" --interval 0 --stable-reads 2 --required ci-complete 455)"
if ! grep -q 'GREEN ' <<<"${out2_neg}" &&
	grep -q 'WATCH state=start repo=acme/widget prs=455' <<<"${out2}" &&
	[ "$(grep -c 'GREEN pr=455 head=aaaa111122 checks=1' <<<"${out2}")" -eq 1 ] &&
	grep -q 'MERGED pr=455 head=aaaa111122' <<<"${out2}" &&
	grep -q 'WATCH state=done repo=acme/widget' <<<"${out2}"; then
	ok "pins 2-stable-read GREEN threshold (no GREEN on poll 1) and exits done on MERGED"
else
	printf 'neg:\n%s\nfull:\n%s\n' "${out2_neg}" "${out2}" >&2
	no "pins 2-stable-read GREEN threshold (no GREEN on poll 1) and exits done on MERGED"
fi

# 3. Detects CONFLICT, CANCELLED CI-FAIL, NEW-THREAD, NEW-REVIEW, NEW-COMMENT, and HEAD-MOVED.
c3="${work}/c3"
mkdir -p "${c3}"
cat >"${c3}/pr.1.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"DIRTY","mergeable":"CONFLICTING","headRefOid":"1111aaaa0000","comments":[],"reviews":[],"statusCheckRollup":[{"name":"lint","status":"COMPLETED","conclusion":"CANCELLED"}]}
EOF
cat >"${c3}/pr.2.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"2222bbbb0000","comments":[{"author":{"login":"teammate"}}],"reviews":[{"author":{"login":"reviewer"},"state":"CHANGES_REQUESTED"}],"statusCheckRollup":[{"name":"lint","status":"IN_PROGRESS","conclusion":""}]}
EOF
printf '0\n' >"${c3}/api.1.txt"
printf '2\n' >"${c3}/api.2.txt"

out3="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c3}" bash "${WATCH}" --repo org/app --interval 0 --max-polls 2 99)"
if grep -q 'CONFLICT pr=99 state=CONFLICTING head=1111aaaa00' <<<"${out3}" &&
	grep -q 'CI-FAIL pr=99 head=1111aaaa00 jobs="lint"' <<<"${out3}" &&
	grep -q 'HEAD-MOVED pr=99 from=1111aaaa00 to=2222bbbb00' <<<"${out3}" &&
	grep -q 'NEW-THREAD pr=99 unresolved=2' <<<"${out3}" &&
	grep -q 'NEW-REVIEW pr=99 count=1 latest=reviewer:CHANGES_REQUESTED' <<<"${out3}" &&
	grep -q 'NEW-COMMENT pr=99 count=1' <<<"${out3}" &&
	! grep -q 'GREEN ' <<<"${out3}"; then
	ok "detects CONFLICT, CANCELLED CI-FAIL, HEAD-MOVED, NEW-THREAD, NEW-REVIEW, and NEW-COMMENT"
else
	printf '%s\n' "${out3}" >&2
	no "detects CONFLICT, CANCELLED CI-FAIL, HEAD-MOVED, NEW-THREAD, NEW-REVIEW, and NEW-COMMENT"
fi

# 4. --exit-on-event stops immediately on first actionable event.
c4="${work}/c4"
mkdir -p "${c4}"
cp "${c3}/pr.1.json" "${c4}/pr.last.json"
printf '0\n' >"${c4}/api.last.txt"
out4="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c4}" bash "${WATCH}" --repo org/app --interval 0 --exit-on-event 99)"
if grep -q 'WATCH state=stopped reason=event' <<<"${out4}" &&
	[ "$(cat "${c4}/pr.idx")" -eq 1 ]; then
	ok "--exit-on-event stops after first actionable event"
else
	printf '%s\n' "${out4}" >&2
	no "--exit-on-event stops after first actionable event"
fi

# 5. CI-FAIL recurrence after an interim clean poll on the same head emits a second CI-FAIL.
c5="${work}/c5"
mkdir -p "${c5}"
cat >"${c5}/pr.1.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"cccc33334444","comments":[],"reviews":[],"statusCheckRollup":[{"name":"lint","status":"COMPLETED","conclusion":"FAILURE"}]}
EOF
cat >"${c5}/pr.2.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"cccc33334444","comments":[],"reviews":[],"statusCheckRollup":[{"name":"lint","status":"IN_PROGRESS","conclusion":""}]}
EOF
cp "${c5}/pr.1.json" "${c5}/pr.3.json"
printf '0\n' >"${c5}/api.last.txt"
out5="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c5}" bash "${WATCH}" --repo org/app --interval 0 --max-polls 3 77)"
if [ "$(grep -c 'CI-FAIL pr=77 head=cccc333344 jobs="lint"' <<<"${out5}")" -eq 2 ]; then
	ok "re-emits CI-FAIL on fail -> clean -> fail recurrence on the same head"
else
	printf '%s\n' "${out5}" >&2
	no "re-emits CI-FAIL on fail -> clean -> fail recurrence on the same head"
fi

# 6. Required context SKIPPED or NEUTRAL never emits GREEN; non-required SKIPPED/NEUTRAL still allows GREEN.
c6_skip="${work}/c6_skip"
c6_neut="${work}/c6_neut"
c6_opt="${work}/c6_opt"
mkdir -p "${c6_skip}" "${c6_neut}" "${c6_opt}"
cat >"${c6_skip}/pr.last.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"dddd11112222","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SKIPPED"}]}
EOF
cat >"${c6_neut}/pr.last.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"dddd11112222","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"NEUTRAL"}]}
EOF
cat >"${c6_opt}/pr.last.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"dddd11112222","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"optional-lane","status":"COMPLETED","conclusion":"SKIPPED"},{"name":"advisory-lane","status":"COMPLETED","conclusion":"NEUTRAL"}]}
EOF
printf '0\n' >"${c6_skip}/api.last.txt"
printf '0\n' >"${c6_neut}/api.last.txt"
printf '0\n' >"${c6_opt}/api.last.txt"
out6_skip="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c6_skip}" bash "${WATCH}" --repo org/app --interval 0 --stable-reads 2 --required ci-complete --max-polls 2 88)"
out6_neut="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c6_neut}" bash "${WATCH}" --repo org/app --interval 0 --stable-reads 2 --required ci-complete --max-polls 2 88)"
out6_opt="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c6_opt}" bash "${WATCH}" --repo org/app --interval 0 --stable-reads 2 --required ci-complete --max-polls 2 88)"
if ! grep -q 'GREEN ' <<<"${out6_skip}" &&
	! grep -q 'GREEN ' <<<"${out6_neut}" &&
	grep -q 'GREEN pr=88 head=dddd111122 checks=3' <<<"${out6_opt}"; then
	ok "required context SKIPPED/NEUTRAL blocks GREEN while non-required SKIPPED/NEUTRAL allows GREEN"
else
	printf 'skip:\n%s\nneut:\n%s\nopt:\n%s\n' "${out6_skip}" "${out6_neut}" "${out6_opt}" >&2
	no "required context SKIPPED/NEUTRAL blocks GREEN while non-required SKIPPED/NEUTRAL allows GREEN"
fi

# 7. reviewd StatusContext transitions: PENDING blocks GREEN, SUCCESS emits GREEN after 2 stable reads, FAILURE emits CI-FAIL.
c7_ok="${work}/c7_ok"
c7_fail="${work}/c7_fail"
mkdir -p "${c7_ok}" "${c7_fail}"
cat >"${c7_ok}/pr.1.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"eeee55556666","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SUCCESS"},{"context":"reviewd","state":"PENDING"}]}
EOF
cat >"${c7_ok}/pr.2.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"eeee55556666","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SUCCESS"},{"context":"reviewd","state":"SUCCESS"}]}
EOF
cp "${c7_ok}/pr.2.json" "${c7_ok}/pr.3.json"
printf '0\n' >"${c7_ok}/api.last.txt"
cat >"${c7_fail}/pr.1.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"eeee55556666","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SUCCESS"},{"context":"reviewd","state":"PENDING"}]}
EOF
cat >"${c7_fail}/pr.2.json" <<'EOF'
{"state":"OPEN","mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","headRefOid":"eeee55556666","comments":[],"reviews":[],"statusCheckRollup":[{"name":"ci-complete","status":"COMPLETED","conclusion":"SUCCESS"},{"context":"reviewd","state":"FAILURE"}]}
EOF
printf '0\n' >"${c7_fail}/api.last.txt"
out7_pend="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c7_ok}" bash "${WATCH}" --repo org/app --interval 0 --stable-reads 2 --required ci-complete,reviewd --max-polls 2 91)"
rm -f "${c7_ok}/pr.idx" "${c7_ok}/api.idx"
out7_ok="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c7_ok}" bash "${WATCH}" --repo org/app --interval 0 --stable-reads 2 --required ci-complete,reviewd --max-polls 3 91)"
out7_fail="$(PATH="${work}/bin:${PATH}" STUB_DIR="${c7_fail}" bash "${WATCH}" --repo org/app --interval 0 --stable-reads 2 --required ci-complete,reviewd --max-polls 2 91)"
if ! grep -q 'GREEN ' <<<"${out7_pend}" &&
	grep -q 'GREEN pr=91 head=eeee555566 checks=2' <<<"${out7_ok}" &&
	grep -q 'CI-FAIL pr=91 head=eeee555566 jobs="reviewd"' <<<"${out7_fail}" &&
	! grep -q 'GREEN ' <<<"${out7_fail}"; then
	ok "reviewd StatusContext PENDING blocks GREEN, transitions to GREEN on 2 SUCCESS reads, and emits CI-FAIL on FAILURE"
else
	printf 'pend:\n%s\nok:\n%s\nfail:\n%s\n' "${out7_pend}" "${out7_ok}" "${out7_fail}" >&2
	no "reviewd StatusContext PENDING blocks GREEN, transitions to GREEN on 2 SUCCESS reads, and emits CI-FAIL on FAILURE"
fi

if [ "${failed}" -gt 0 ]; then
	printf 'FAIL watch-pr: %d of %d checks failed\n' "${failed}" "$((passed + failed))" >&2
	exit 1
fi
printf 'PASS watch-pr: %d checks green\n' "${passed}"
