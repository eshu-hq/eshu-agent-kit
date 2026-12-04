#!/usr/bin/env bash
# Sourced by hooks/tests/test-goal-targets.sh -- not run on its own.
# shellcheck disable=SC2154,SC2034 # KIT_DIR/repo/work/sid arrive from parent, which reads the *_loaded sentinel
#
# Sidecar security hardening and preservation tests (permissions, symlink
# attacks, group/world-writable rejection, 0-byte truncation, and preservation
# across gi_done_gate refusal before final deletion).

# shellcheck source=hooks/lib/goal-targets.sh
. "${KIT_DIR}/hooks/lib/goal-targets.sh"

# (a) Recorded sidecar has strict 0600 permissions.
sid_s="${sid}-sec-sc"
g_s="${repo}/.claude/active-goal.${sid_s}"
printf 'SESSION: %s\nTARGETS: git:clean\nKeep clean.\n' "${sid_s}" >"${g_s}"
run_stop "${sid_s}" s1 "${repo}" >/dev/null
sc_s="$(gt_sidecar_path "${g_s}")"
if [ -f "${sc_s}" ] && SC="${sc_s}" python3 -c 'import os, stat; assert stat.S_IMODE(os.stat(os.environ["SC"]).st_mode) == 0o600' 2>/dev/null; then
	ok "sidecar: recorded with strict 0600 permissions"
else
	no "sidecar: recorded with strict 0600 permissions"
fi

# (c) Group-writable (0664) and world-writable (0666) sidecars fail closed on DONE.
printf 'DONE\nSESSION: %s\nTARGETS: git:clean\nKeep clean.\n' "${sid_s}" >"${g_s}"
chmod 0664 "${sc_s}"
assert_one_block "sidecar: group-writable (0664) sidecar fails closed on DONE" \
	"$(run_stop "${sid_s}" s2 "${repo}")" "group/world-writable"
chmod 0666 "${sc_s}"
assert_one_block "sidecar: world-writable (0666) sidecar fails closed on DONE" \
	"$(run_stop "${sid_s}" s3 "${repo}")" "group/world-writable"
chmod 0600 "${sc_s}"

# (d) Truncated 0-byte sidecar is not reset by gt_record_targets and fails closed on DONE.
: >"${sc_s}"
printf 'SESSION: %s\nTARGETS: git:clean\nKeep clean.\n' "${sid_s}" >"${g_s}"
run_stop "${sid_s}" s4 "${repo}" >/dev/null
printf 'DONE\nSESSION: %s\nKeep clean.\n' "${sid_s}" >"${g_s}"
assert_one_block "sidecar: 0-byte truncated sidecar fails closed on DONE" \
	"$(run_stop "${sid_s}" s5 "${repo}")" "empty"
rm -f "${sc_s}" "${g_s}"

# (b) Symlink-planted sidecar (to /dev/null and to a sentinel file) is never
# followed or overwritten by gt_record_targets, and fails closed on DONE.
sid_sym="${sid}-sym"
g_sym="${repo}/.claude/active-goal.${sid_sym}"
sc_sym="$(gt_sidecar_path "${g_sym}")"
ln -s /dev/null "${sc_sym}"
printf 'SESSION: %s\nTARGETS: git:clean\nSymlink null.\n' "${sid_sym}" >"${g_sym}"
run_stop "${sid_sym}" sym1 "${repo}" >/dev/null
if [ -L "${sc_sym}" ]; then
	ok "sidecar: gt_record_targets does not overwrite planted /dev/null symlink"
else
	no "sidecar: gt_record_targets does not overwrite planted /dev/null symlink"
fi
printf 'DONE\nSESSION: %s\nSymlink null.\n' "${sid_sym}" >"${g_sym}"
assert_one_block "sidecar: planted /dev/null symlink fails closed on DONE" \
	"$(run_stop "${sid_sym}" sym2 "${repo}")" "cannot open recorded targets sidecar"
rm -f "${sc_sym}"

sentinel="${work}/symlink-victim.txt"
printf 'UNTOUCHED\n' >"${sentinel}"
ln -s "${sentinel}" "${sc_sym}"
printf 'SESSION: %s\nTARGETS: git:clean\nSymlink victim.\n' "${sid_sym}" >"${g_sym}"
run_stop "${sid_sym}" sym3 "${repo}" >/dev/null
if [ "$(cat "${sentinel}")" = "UNTOUCHED" ] && [ -L "${sc_sym}" ]; then
	ok "sidecar: gt_record_targets does not follow or overwrite symlink target"
else
	no "sidecar: gt_record_targets does not follow or overwrite symlink target"
fi
printf 'DONE\nSESSION: %s\nTARGETS: git:clean\nSymlink victim.\n' "${sid_sym}" >"${g_sym}"
assert_one_block "sidecar: planted file symlink fails closed on DONE" \
	"$(run_stop "${sid_sym}" sym4 "${repo}")" "cannot open recorded targets sidecar"
rm -f "${sc_sym}" "${g_sym}" "${sentinel}"

# (e) & (f) Sidecar preserved while gi_done_gate blocks, then deleted once BOTH pass.
sid_pr="${sid}-pres"
g_pr="${repo}/.claude/active-goal.${sid_pr}"
l_pr="${g_pr}.issues"
printf 'SESSION: %s\nTARGETS: git:clean\nHold until issue closes.\n' "${sid_pr}" >"${g_pr}"
run_stop "${sid_pr}" pr1 "${repo}" >/dev/null
sc_pr="$(gt_sidecar_path "${g_pr}")"
printf 'org/app#88 2026-12-01T00:00:00Z open\n' >"${l_pr}"
printf 'DONE\nSESSION: %s\nTARGETS: git:clean\nHold until issue closes.\n' "${sid_pr}" >"${g_pr}"
out="$(GH_ISSUE_STATE=OPEN run_stop "${sid_pr}" pr2 "${repo}")"
assert_one_block "sidecar: passing TARGETS + open issue blocks via gi_done_gate" "${out}" "org/app#88"
if [ -s "${sc_pr}" ]; then
	ok "sidecar: preserved when gt_done_gate passes but gi_done_gate blocks"
else
	no "sidecar: preserved when gt_done_gate passes but gi_done_gate blocks"
fi
printf 'DONE\nSESSION: %s\nHold until issue closes.\n' "${sid_pr}" >"${g_pr}"
assert_one_block "sidecar: stripping TARGETS: while issue open still blocks via gt_done_gate" \
	"$(GH_ISSUE_STATE=OPEN run_stop "${sid_pr}" pr3 "${repo}")" "removed or weakened"

printf 'DONE\nSESSION: %s\nTARGETS: git:clean\nHold until issue closes.\n' "${sid_pr}" >"${g_pr}"
assert_allow "sidecar: closing issue with intact TARGETS: allows DONE" \
	"$(GH_ISSUE_STATE=CLOSED run_stop "${sid_pr}" pr4 "${repo}")"
if [ ! -e "${sc_pr}" ] && [ ! -L "${sc_pr}" ]; then
	ok "sidecar: deleted from TMPDIR after DONE passes both gates"
else
	no "sidecar: deleted from TMPDIR after DONE passes both gates"
fi
rm -f "${g_pr}" "${l_pr}" "${l_pr}.lock"

goal_targets_sidecar_cases_loaded=1
