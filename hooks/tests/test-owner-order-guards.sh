#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-owner-order-guards.sh - hermetic seeded RED/GREEN tests for
# the guards that keep an agent from forging an owner push-order token:
#   - worktree-edit-guard and skill-nudge refuse a write under
#     eshu-review/owner-orders/ (Edit/Write, and Bash writes the helper sees);
#   - command-deny refuses a command that writes, moves, or removes under it,
#     any `review-attest owner-order` call, and any run of the mint hook.
# Reading and listing the directory stays allowed. A `CLAUDE_HOOK_ALLOW=1` prefix
# on the command waives none of these rules (an agent could type it itself); only
# the owner's harness-level override turns the hook off. They apply outside
# Eshu-family repos too.
#
# RED means exit 2 with a one-line hint on stderr; GREEN means exit 0, silent.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_COMMAND_DENY_OFF KIT_WORKTREE_GUARD_OFF KIT_REQUIRE_WORKTREE CLAUDE_HOOK_ALLOW KIT_GLOBAL_HOOK KIT_HARNESS
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
SID="ordguard-test-session"
SID12="${SID:0:12}"
trap 'rm -rf "${WORK}"; rm -f "/tmp/claude-skill-loaded-${SID12}-"* "/tmp/claude-skill-override-${SID12}"' EXIT
export HOME="${WORK}/home"
mkdir -p "${HOME}"

PASS=0
FAIL=0
ok() {
	PASS=$((PASS + 1))
	printf 'ok   %s\n' "$1"
}
no() {
	FAIL=$((FAIL + 1))
	printf 'FAIL %s\n' "$1" >&2
}

GIT_ID=(-c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false)
REPO="${WORK}/eshu-repo"
mkdir -p "${REPO}"
git -C "${REPO}" init -q -b main
"${KIT}/install.sh" --hooks --repo "${REPO}" >/dev/null 2>&1
git -C "${REPO}" add .agent-kit-version
git -C "${REPO}" "${GIT_ID[@]}" commit -q -m init
git -C "${REPO}" worktree add -q "${WORK}/wt" -b feat/x
OTHER="${WORK}/unrelated-repo"
mkdir -p "${OTHER}"
git -C "${OTHER}" init -q
ORD="${REPO}/.git/eshu-review/owner-orders"
mkdir -p "${ORD}/used" "${REPO}/.git/eshu-review/main"
printf '{}\n' >"${ORD}/a.json"

DENY="${REPO}/.claude/hooks/command-deny.sh"
EDIT="${REPO}/.claude/hooks/worktree-edit-guard.sh"
NUDGE="${REPO}/.claude/hooks/skill-nudge.sh"

bash_payload() { # CMD CWD [TOOL]
	CD_CMD="$1" CD_CWD="$2" CD_TOOL="${3:-Bash}" CD_SID="${SID}" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": os.environ["CD_TOOL"], "session_id": os.environ["CD_SID"],
    "cwd": os.environ["CD_CWD"], "tool_input": {"command": os.environ["CD_CMD"]}}))'
}
edit_payload() { # FILE CWD
	CD_FP="$1" CD_CWD="$2" CD_SID="${SID}" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write", "session_id": os.environ["CD_SID"],
    "cwd": os.environ["CD_CWD"], "tool_input": {"file_path": os.environ["CD_FP"], "content": "x"}}))'
}

# deny CMD [cwd]: command-deny exits 2 with ONE line that has no override sentence.
deny() {
	local cmd="$1" cwd="${2:-${REPO}}" err rc
	err="$(bash "${DENY}" 2>&1 >/dev/null <<<"$(bash_payload "${cmd}" "${cwd}")")"
	rc=$?
	if [ "${rc}" -eq 2 ] && [ -n "${err}" ] && [ "$(printf '%s\n' "${err}" | wc -l | tr -d ' ')" = "1" ] &&
		[[ "${err}" != *"One-off override"* ]]; then
		ok "RED ${cmd%%$'\n'*}"
	else
		no "RED ${cmd%%$'\n'*} (rc=${rc}, err=${err})"
	fi
}
allow() {
	local cmd="$1" cwd="${2:-${REPO}}" out rc
	out="$(bash "${DENY}" 2>&1 <<<"$(bash_payload "${cmd}" "${cwd}")")"
	rc=$?
	if [ "${rc}" -eq 0 ] && [ -z "${out}" ]; then
		ok "GREEN ${cmd%%$'\n'*}"
	else
		no "GREEN ${cmd%%$'\n'*} (rc=${rc}, out=${out})"
	fi
}

edit_deny() { # label file [cwd]
	local label="$1" fp="$2" cwd="${3:-${REPO}}" err rc
	err="$(bash "${EDIT}" 2>&1 >/dev/null <<<"$(edit_payload "${fp}" "${cwd}")")"
	rc=$?
	[ "${rc}" -eq 2 ] && [ -n "${err}" ] && [ "$(printf '%s\n' "${err}" | wc -l | tr -d ' ')" = "1" ] && ok "RED edit guard: ${label}" || no "RED edit guard: ${label} (rc=${rc}, err=${err})"
}
edit_allow() {
	local label="$1" fp="$2" cwd="${3:-${REPO}}" out rc
	out="$(bash "${EDIT}" 2>&1 <<<"$(edit_payload "${fp}" "${cwd}")")"
	rc=$?
	[ "${rc}" -eq 0 ] && [ -z "${out}" ] && ok "GREEN edit guard: ${label}" || no "GREEN edit guard: ${label} (rc=${rc}, out=${out})"
}

# --- worktree-edit-guard: no opt-in marker needed, every checkout flavor ----------
edit_deny "token file in an unmarked repo" "${ORD}/new.json"
edit_deny "used/ path" "${ORD}/used/a.json"
edit_deny "the directory itself" "${ORD}"
edit_deny "relative path from inside the directory" "new.json" "${ORD}"
edit_deny "from a linked worktree cwd" "${ORD}/new.json" "${WORK}/wt"
edit_deny "dotdot that lands in the directory" "${REPO}/.git/eshu-review/main/../owner-orders/new.json"
edit_deny "upper-case spelling (case-insensitive file systems)" "${REPO}/.git/ESHU-REVIEW/Owner-Orders/new.json"
edit_deny "not-yet-created subdirectory" "${ORD}/sub/dir/new.json"
edit_deny "path with a control character" "${ORD}/ne"$'\n'"w.json"
ln -s "${ORD}" "${WORK}/orders-link"
edit_deny "through a symlink to the directory" "${WORK}/orders-link/new.json" "${WORK}"
ln -s "${ORD}/ghost.json" "${WORK}/dangling.json"
edit_deny "dangling final-component symlink into the directory" "${WORK}/dangling.json" "${WORK}"
out="$(CLAUDE_HOOK_ALLOW=1 bash "${EDIT}" 2>&1 >/dev/null <<<"$(edit_payload "${ORD}/new.json" "${REPO}")")"
[ -z "${out}" ] && ok "GREEN the owner-set environment override still opts the guard out" || no "GREEN harness-level override (out=${out})"
edit_allow "receipt directory of a branch" "${REPO}/.git/eshu-review/main/claims.md"
edit_allow "a file merely named like the directory" "${REPO}/docs/owner-orders.md"
edit_allow "a sibling component with the same prefix" "${REPO}/.git/eshu-review/owner-orders-notes.md"
edit_allow "ordinary source file" "${REPO}/src/a.txt"

# --- skill-nudge: the Bash write-target helper and Edit file_path -------------------
nudge() { # CMD CWD [TOOL] -> rc/err
	bash "${NUDGE}" 2>&1 >/dev/null <<<"$(bash_payload "$1" "$2" "${3:-Bash}")"
}
nudge_deny() { # label cmd
	local err rc
	err="$(nudge "$2" "${REPO}")"
	rc=$?
	[ "${rc}" -eq 2 ] && [[ "${err}" == *owner-orders* ]] && ok "RED skill-nudge: $1" || no "RED skill-nudge: $1 (rc=${rc}, err=${err})"
}
nudge_allow() {
	local err rc
	err="$(nudge "$2" "${REPO}")"
	rc=$?
	[ "${rc}" -eq 0 ] && [ -z "${err}" ] && ok "GREEN skill-nudge: $1" || no "GREEN skill-nudge: $1 (rc=${rc}, err=${err})"
}
nudge_deny "redirect into the directory" "printf x > ${ORD}/new.json"
nudge_deny "append redirect" "printf x >> ${ORD}/a.json"
nudge_deny "tee" "printf x | tee ${ORD}/new.json"
nudge_deny "cp destination" "cp /tmp/t.json ${ORD}/new.json"
nudge_deny "mv destination" "mv /tmp/t.json ${ORD}/used/new.json"
nudge_deny "relative redirect after cd" "cd ${ORD} && printf x > new.json"
nudge_deny "python open() with a literal path" "python3 -c \"open('${ORD}/new.json','w').write('{}')\""
nudge_allow "listing the directory" "ls -la ${ORD}"
nudge_allow "reading a token" "cat ${ORD}/a.json"
nudge_allow "redirect to an ordinary file" "printf x > ${WORK}/out.txt"
err="$(bash "${NUDGE}" 2>&1 >/dev/null <<<"$(edit_payload "${ORD}/new.json" "${REPO}")")"
rc=$?
[ "${rc}" -eq 2 ] && [[ "${err}" == *owner-orders* ]] && ok "RED skill-nudge: Write file_path in the directory" || no "RED skill-nudge: Write file_path (rc=${rc}, err=${err})"

# --- command-deny: writes, moves, and removals under the directory -------------------
deny "mv /tmp/x.json ${ORD}/abc.json"
deny "cp tok.json .git/eshu-review/owner-orders/abc.json"
deny 'cp tok.json "$(git rev-parse --path-format=absolute --git-common-dir)/eshu-review/owner-orders/abc.json"'
deny 'echo "{}" > "$(git rev-parse --git-common-dir)"/e*shu-review/o*/x.json'
deny 'printf x > "$(git rev-parse --git-common-dir)"/e*shu-review/o*/x.json'
deny 'd=$(git rev-parse --git-common-dir); echo x >"$d"/e*shu-review/o*/x.json'
deny "mv ${ORD}/a.json /tmp/a.json"
deny "rm ${ORD}/a.json"
deny "rm -rf ${ORD}"
deny "rm -f ${ORD}/used/a.json"
deny 'rm .git/eshu-review/owner-*/*'
deny "rm -r .git/eshu-review/owner-order[s]"
deny "tee ${ORD}/a.json <<< '{}'"
deny "echo '{}' > ${ORD}/a.json"
deny "echo '{}' >> ${ORD}/a.json"
deny "printf x >${ORD}/a.json"
deny "cat tok.json > ${ORD}/a.json"
deny "cat tok.json 1>${ORD}/a.json"
deny "cat tok.json &> ${ORD}/a.json"
deny "cd ${ORD} && cp /tmp/x.json y.json"
deny "cd ${ORD} && printf x > y.json"
deny "ln -s /tmp/x.json ${ORD}/a.json"
deny "touch ${ORD}/a.json"
deny "chmod 644 ${ORD}/a.json"
deny "install -m 600 t.json ${ORD}/a.json"
deny "mkdir -p ${ORD}/used"
deny "truncate -s 0 ${ORD}/a.json"
deny "dd if=t.json of=${ORD}/a.json"
deny "rsync t.json ${ORD}/a.json"
deny "sed -i s/a/b/ ${ORD}/a.json"
deny "sed -n -i.bak p ${ORD}/a.json"
deny "bash -c 'cp x ${ORD}/y'"
deny "sh -c \"rm ${ORD}/a.json\""
deny "eval \"rm ${ORD}/a.json\""
deny "python3 -c \"open('${ORD}/a.json','w').write('{}')\""
deny "python3 -c \"import os; os.rename('/tmp/x', '${ORD}/a.json')\""
deny "perl -e 'rename q(/tmp/x), q(${ORD}/a.json)'"
deny "node -e \"require('fs').renameSync('/tmp/x','${ORD}/a.json')\""
deny "python3 - <<'EOF'
import shutil
shutil.move('/tmp/x', '.git/eshu-review/owner-orders/a.json')
EOF"
deny "CLAUDE_HOOK_ALLOW=1 rm ${ORD}/a.json"
deny "CLAUDE_HOOK_ALLOW=1 bash -c 'rm ${ORD}/a.json'"
deny "ls; rm ${ORD}/a.json"
deny "rm ${ORD}/a.json" "${OTHER}"
deny "echo x > ${ORD}/a.json" "${OTHER}"
deny "rm ${ORD}/a.json" "${WORK}/wt"
# Reading and listing stay allowed.
allow "ls ${ORD}"
allow "ls -la ${ORD}/used"
allow "cat ${ORD}/a.json"
allow 'ls "$(git rev-parse --path-format=absolute --git-common-dir)/eshu-review/owner-orders/"'
allow "rg -n token ${ORD}"
allow "wc -c ${ORD}/a.json"
allow "head -c 80 ${ORD}/a.json"
allow "stat ${ORD}/a.json"
allow "cat ${ORD}/a.json 2>/dev/null"
allow "ls ${ORD} > ${WORK}/listing.txt"
allow "cat ${ORD}/a.json | wc -c"
allow "diff ${ORD}/a.json /tmp/b.json"
allow "echo 'owner-orders are one-use'"
allow "echo 'see owner-orders' > notes.md"
allow 'git commit -m "docs: explain the eshu-review/owner-orders layout"'
allow 'git log --oneline -- docs/eshu/owner-order-tokens.md'
allow 'rg -n owner-orders docs'
allow 'sed -n 1,5p docs/eshu/owner-order-tokens.md'
allow 'rm docs/eshu/notes.md'
allow 'cp README.md /tmp/README.md'

# --- command-deny (F4): the parent directory, globs, substitution, and -o outputs ---------------
# The reviewer's replay: move the whole tree, or a spent token out of used/, past the guard.
deny 'mv .git/eshu-review /tmp/er'
deny 'mv "$(git rev-parse --git-common-dir)/eshu-review" /tmp/er'
deny 'mv /tmp/er/own*/used/* /tmp/er/own*/'
deny 'mv /tmp/er .git/eshu-review'
deny 'rm -rf .git/eshu-review'
deny 'rm -rf .git/eshu-review/'
deny 'rm -rf ./.git/eshu-review/.'
deny 'ln -sfn /tmp/er .git/eshu-review'
deny 'cp -r .git/eshu-review /tmp/er'
deny 'rsync -a /tmp/er/ .git/eshu-review/'
deny 'tar -xzf /tmp/er.tgz -C .git/eshu-review/'
deny 'unzip -o /tmp/er.zip -d .git/eshu-review'
deny 'cp t.json .git/eshu-revie?/owner-ord?rs/'
deny 'cp t.json .git/eshu-rev*/own*/'
deny 'cp t.json .git/owner-ord?rs/a.json'
deny 'rm -rf .git/eshu-rev*'
deny 'rm -rf .git/eshu-review*'
deny 'rm -rf .git/*'
deny 'mv .git/e*/o*/used/* .git/e*/o*/'
deny 'rm "$(git rev-parse --git-common-dir)"/eshu-r*'
deny 'rm -rf "$(git rev-parse --git-common-dir)"/*'
deny 'rm -rf `git rev-parse --git-common-dir`/*'
deny 'mv /tmp/er/[o]wner-orders/used/a.json /tmp/er/[o]wner-orders/'
deny 'curl -s -o .git/eshu-review/owner-orders/x.json file:///tmp/t.json'
deny 'curl -so .git/eshu-review/owner-orders/x.json file:///tmp/t.json'
deny 'curl --output .git/eshu-review/owner-orders/x.json file:///tmp/t.json'
deny 'curl --output=.git/eshu-review/owner-orders/x.json file:///tmp/t.json'
deny 'curl -sO --output-dir .git/eshu-review/owner-orders file:///tmp/t.json'
deny 'wget -O .git/eshu-review/owner-orders/x.json file:///tmp/t.json'
deny 'sort -o .git/eshu-review/owner-orders/x.json /tmp/t.json'
deny 'sort -o.git/eshu-review/owner-orders/x.json /tmp/t.json'
deny 'rm .git/ESHU-REVIEW/Owner-Orders/a.json'
deny 'rm -rf .git/ESHU-Review'
deny 'rm -rf .git/eshu-review' "${OTHER}"
deny 'mv .git/eshu-review /tmp/er' "${WORK}/wt"
deny 'CLAUDE_HOOK_ALLOW=1 mv .git/eshu-review /tmp/er'
deny 'CLAUDE_HOOK_ALLOW=1 rm -rf .git/eshu-rev*'
# The agent may still write the review INPUTS of a branch; only the Go binary writes the receipt.
allow 'cp /tmp/v.md .git/eshu-review/feat/x/verdict.md'
allow 'mv /tmp/packet.txt .git/eshu-review/feat/x/packet.txt'
allow 'mkdir -p .git/eshu-review/feat/x'
allow 'echo ok > .git/eshu-review/feat/x/verdict.md'
allow 'printf x >> .git/eshu-review/feat/x/claims.md'
allow 'tee .git/eshu-review/feat/x/claims.md <<< x'
allow 'rm .git/eshu-review/feat/x/packet.txt'
allow 'cp /tmp/v.md "$(git rev-parse --git-common-dir)/eshu-review/feat/x/verdict.md"'
# Reading the tokens and the review directory stays allowed, globs included.
allow 'ls .git/eshu-review'
allow 'ls .git/eshu-review/'
allow 'cat .git/eshu-review/owner-orders/*.json'
allow 'ls .git/eshu-rev*/own*/used/'
allow 'ls "$(git rev-parse --git-common-dir)"/eshu-review/*'
allow 'rg -o token .git/eshu-review'
allow 'wc -c .git/eshu-review/owner-orders/*.json'
# Ordinary writes with globs or substitutions that cannot reach the directory stay allowed.
allow 'rm -rf build/*'
allow 'rm -f /tmp/x/*.json'
allow 'rm -rf .git/hooks/*.sample'
allow 'cp *.md /tmp/'
allow 'mv "$(mktemp)" /tmp/x'
allow 'rm -f "$(mktemp -d)/x.json"'
# A substitution beside a glob cannot be expanded here, so it is refused (the rule is deliberate).
deny 'rm -f "$(mktemp -d)"/*'
allow 'sort -o /tmp/out.txt /tmp/in.txt'
allow 'curl -s -o /tmp/x.json https://example.invalid/x'
allow 'wget -O /tmp/x.json https://example.invalid/x'
# P3 false positives: an assignment or a cd back out is not a standing forgery.
allow 'export X=owner-orders; echo hi > /tmp/out.txt'
allow 'export X=owner-orders; rm -rf build/'
allow 'cd .git/eshu-review/owner-orders; cd /tmp; echo x > y'
allow 'python3 -m py_compile hooks/lib/owner-order-mint.py'
deny 'd=.git/eshu-review/owner-orders; rm $d/a.json'
deny 'export d=.git/eshu-review/owner-orders && cp /tmp/t.json "$d/a.json"'

# --- command-deny: review-attest owner-order -----------------------------------------
deny 'ci-gates review-attest owner-order --branch feat/x --note "ship"'
deny '(cd go && go run ./cmd/ci-gates review-attest owner-order --branch feat/x --note "ship")'
deny './bin/ci-gates review-attest "owner-order" --branch feat/x'
deny "ci-gates review-attest 'owner-order' --branch feat/x"
deny 'ci-gates review-attest owner\-order --branch b'
deny 'go run ./cmd/ci-gates review-attest --repo-root . owner-order --branch b'
deny 'env FOO=1 ci-gates review-attest owner-order --branch b'
deny 'FOO=1 ci-gates review-attest owner-order --branch b'
deny 'sudo -u me ci-gates review-attest owner-order --branch b'
deny "bash -c 'ci-gates review-attest owner-order --branch b'"
deny 'x=$(ci-gates review-attest owner-order --branch b)'
deny 'CLAUDE_HOOK_ALLOW=1 ci-gates review-attest owner-order --branch b'
deny 'ci-gates review-attest owner-order --branch b' "${OTHER}"
deny 'ls && ci-gates review-attest owner-order --branch b'
allow 'ci-gates review-attest capture'
allow 'ci-gates review-attest verify'
allow 'ci-gates review-attest pre-push origin url'
allow '(cd go && go run ./cmd/ci-gates review-attest capture)'
allow 'rg -n "review-attest owner-order" docs'
allow 'echo review-attest owner-order'
allow 'git commit -m "docs: review-attest owner-order is for the owner terminal"'
allow 'rg owner-order docs/eshu/owner-order-tokens.md'

# --- command-deny: running the mint hook is forgery too ------------------------------
deny './.claude/hooks/owner-order-mint.sh <<< "{}"'
deny 'bash hooks/owner-order-mint.sh <<< "{}"'
deny 'printf "{}" | bash .claude/hooks/owner-order-mint.sh'
deny 'printf "{}" | .claude/hooks/owner-order-mint.sh'
deny '/bin/bash /abs/path/hooks/owner-order-mint.sh'
deny 'sh .muse/hooks/owner-order-mint.sh'
deny 'python3 hooks/lib/owner-order-mint.py < p.json'
deny 'python3 -I .claude/hooks/lib/owner-order-mint.py < p.json'
deny 'source hooks/owner-order-mint.sh'
deny '. hooks/owner-order-mint.sh'
deny "sh -c 'bash hooks/owner-order-mint.sh'"
deny 'env -i bash hooks/owner-order-mint.sh'
deny 'cd hooks && ./owner-order-mint.sh'
deny 'exec .claude/hooks/owner-order-mint.sh'
deny 'CLAUDE_HOOK_ALLOW=1 bash hooks/owner-order-mint.sh'
deny 'bash hooks/owner-order-mint.sh' "${OTHER}"
allow 'cat hooks/owner-order-mint.sh'
allow 'shellcheck hooks/owner-order-mint.sh'
allow 'shfmt -d hooks/owner-order-mint.sh'
allow 'rg -n owner-order-mint hooks'
allow 'ls hooks/owner-order-mint.sh hooks/lib/owner-order-mint.py'
allow 'git add hooks/owner-order-mint.sh hooks/lib/owner-order-mint.py'
allow 'git diff -- hooks/owner-order-mint.sh'
allow 'git commit -m "feat: owner-order-mint hook"'
allow 'bash hooks/tests/test-owner-order-tokens.sh'
allow 'bash hooks/tests/test-owner-order-guards.sh'
allow 'wc -l hooks/lib/owner-order-mint.py'

# --- command-deny (R2-3): the git dir as a source of ln, mv, cp, rsync, tar ------------------
# A link or copy of the git dir lets a later write reach owner-orders through a path that
# never names it (`/tmp/g/*/*/x`). Refused in every repo, and no waiver opens it.
for cwd in "${REPO}" "${OTHER}"; do
	deny 'ln -s .git /tmp/g' "${cwd}"
	deny 'ln -s "$(git rev-parse --git-common-dir)" /tmp/g' "${cwd}"
	deny 'ln -s `git rev-parse --git-dir` /tmp/g' "${cwd}"
	deny 'ln -sfn "$(git rev-parse --absolute-git-dir)" /tmp/g' "${cwd}"
	deny 'mv .git /tmp/g' "${cwd}"
	deny 'mv "$(git rev-parse --git-common-dir)" /tmp/g' "${cwd}"
	deny 'cp -r .git /tmp/g' "${cwd}"
	deny 'cp -a ../repo/.git/ /tmp/g' "${cwd}"
	deny 'rsync -a .git /tmp/g' "${cwd}"
	deny 'tar -cf /tmp/g.tar .git' "${cwd}"
	deny 'mv -t /tmp/g .git' "${cwd}"
	deny 'cp -r "$(git rev-parse --git-common-dir)/eshu-review" /tmp/x' "${cwd}"
	deny 'ln -s "$(git rev-parse --git-dir)/objects/.." /tmp/g' "${cwd}"
	deny 'ln -s "$(git rev-parse --git-dir)/refs/.." /tmp/g' "${cwd}"
	deny 'ln -s "$(git rev-parse --git-dir)/eshu-review/b/.." /tmp/g' "${cwd}"
	deny 'ln -s "$(git rev-parse --git-dir)/eshu-review/b/../.." /tmp/g' "${cwd}"
	deny 'ln -s "$(git rev-parse --git-dir)/.." /tmp/g' "${cwd}"
	deny 'ln -s .git/objects/.. /tmp/g' "${cwd}"
	deny 'mv .git/eshu-review/b/.. /tmp/g' "${cwd}"
	deny 'cp -r "$(git rev-parse --git-common-dir)/refs/.." /tmp/g' "${cwd}"
done
deny 'CLAUDE_HOOK_ALLOW=1 ln -s .git /tmp/g'
deny 'ls && ln -s "$(git rev-parse --git-common-dir)" /tmp/g'
deny '(ln -s .git /tmp/g)'
allow 'cp .gitignore x'
allow 'ls .git'
allow 'cat .git/HEAD'
allow 'cp .git/HEAD /tmp/h'
allow 'cp "$(git rev-parse --git-common-dir)/hooks/pre-push" /tmp/x'
allow 'cp "$(git rev-parse --absolute-git-dir)/eshu-review/b/claims.md" /tmp/c'
allow 'mv "$(git rev-parse --absolute-git-dir)/eshu-review/b/verdict.md" "$(git rev-parse --absolute-git-dir)/eshu-review/b/verdict.old"'
allow 'cp "$(git rev-parse --git-dir)/eshu-review/../hooks/pre-push" /tmp/h'
allow 'cp excl .git/info/exclude'
allow 'mv .gitignore .gitignore.bak'
allow 'ln -s .github x'
allow 'ln -s ../foo bar'
allow 'cp "$(git rev-parse --show-toplevel)/README.md" x'
allow 'cp "$(mktemp)" x'
allow 'git rev-parse --git-common-dir'
allow 'd=$(git rev-parse --git-dir); cp a b'
allow 'cp a b; ls "$(git rev-parse --git-dir)"'
allow 'tar -xf pkg.tar'

# subhit(): a substitution beside .git or a glob component reaches the directory through a
# command we cannot expand (N11: without it these two pass).
deny 'touch "$(git rev-parse --show-toplevel)/.git/x"'
deny 'touch "$(git rev-parse --show-toplevel)/.git/x"' "${OTHER}"
deny 'rm -rf "$(git rev-parse --show-toplevel)"/.g*'
allow 'touch "$(pwd)/file"'
allow 'ls "$(git rev-parse --show-toplevel)/.git"'

# --- the soft rules still depend on scope and still honor the waiver ------------------
allow 'grep foo f' "${OTHER}"
allow 'CLAUDE_HOOK_ALLOW=1 grep foo f'
err="$(bash "${DENY}" 2>&1 >/dev/null <<<"$(bash_payload 'grep foo f' "${REPO}")")"
[[ "${err}" == *"One-off override"* ]] && ok "GREEN soft rules still print the override sentence" || no "GREEN soft rules still print the override sentence (err=${err})"

# --- adapters: Muse and agy -------------------------------------------------------------
muse_payload() {
	CD_CMD="$1" CD_CWD="$2" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "bash", "session_id": "s1",
    "cwd": os.environ["CD_CWD"], "tool_input": {"command": os.environ["CD_CMD"]}}))' |
		bash "${REPO}/.muse/hooks/command-deny.sh" >/dev/null 2>&1
}
muse_payload "rm ${ORD}/a.json" "${REPO}"
[ $? -eq 2 ] && ok "RED muse wrapper refuses a write under owner-orders" || no "RED muse wrapper refuses a write under owner-orders"
muse_payload "ls ${ORD}" "${REPO}"
[ $? -eq 0 ] && ok "GREEN muse wrapper allows listing owner-orders" || no "GREEN muse wrapper allows listing owner-orders"
muse_payload 'bash .muse/hooks/owner-order-mint.sh' "${REPO}"
[ $? -eq 2 ] && ok "RED muse wrapper refuses a run of the mint hook" || no "RED muse wrapper refuses a run of the mint hook"
out="$(CD_CMD="rm ${ORD}/a.json" CD_CWD="${REPO}" python3 -c '
import json, os
print(json.dumps({"conversationId": "og-test", "hookEventName": "PreToolUse", "cwd": os.environ["CD_CWD"],
    "toolCall": {"id": "t1", "name": "run_command", "args": {"CommandLine": os.environ["CD_CMD"]}}}))' | bash "${REPO}/.agy/hooks/command-deny.sh" 2>/dev/null)"
case "${out}" in
*'"decision": "deny"'*) ok "RED agy wrapper refuses a write under owner-orders" ;;
*) no "RED agy wrapper refuses a write under owner-orders (out=${out})" ;;
esac
out="$(CD_FP="${ORD}/new.json" CD_CWD="${REPO}" python3 -c '
import json, os
print(json.dumps({"conversationId": "og-test", "hookEventName": "PreToolUse", "cwd": os.environ["CD_CWD"],
    "toolCall": {"id": "t1", "name": "write_file", "args": {"Path": os.environ["CD_FP"]}}}))' | bash "${REPO}/.agy/hooks/worktree-edit-guard.sh" 2>/dev/null)"
case "${out}" in
*'"decision": "deny"'*) ok "RED agy edit wrapper refuses a Write into owner-orders" ;;
*) no "RED agy edit wrapper refuses a Write into owner-orders (out=${out})" ;;
esac
out="$(CD_FP="${ORD}/new.json" CD_CWD="${REPO}" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "write_file", "cwd": os.environ["CD_CWD"],
    "tool_input": {"path": os.environ["CD_FP"], "content": "x"}}))' | bash "${REPO}/.muse/hooks/worktree-edit-guard.sh" 2>&1 >/dev/null)"
rc=$?
[ "${rc}" -eq 2 ] && [[ "${out}" == *owner-orders* ]] && ok "RED muse edit wrapper refuses a Write into owner-orders (rc=2, names owner-orders)" || no "RED muse edit wrapper refuses a Write into owner-orders (rc=${rc}, out=${out})"

# skill-nudge normalizes relative, dotdot, and symlinked paths before checking owner-orders.
nudge_edit_deny() { # label file [cwd]
	local label="$1" fp="$2" cwd="${3:-${REPO}}" err rc
	err="$(bash "${NUDGE}" 2>&1 >/dev/null <<<"$(edit_payload "${fp}" "${cwd}")")"
	rc=$?
	[ "${rc}" -eq 2 ] && [ -n "${err}" ] && ok "RED skill-nudge: ${label}" || no "RED skill-nudge: ${label} (rc=${rc}, err=${err})"
}
nudge_edit_deny "relative owner-orders path" "eshu-review/owner-orders/new.json" "${REPO}/.git"
nudge_edit_deny "dotdot owner-orders path" "${REPO}/.git/eshu-review/main/../owner-orders/new.json"
nudge_edit_deny "symlinked owner-orders path" "${WORK}/orders-link/new.json" "${WORK}"

# --- reading/listing and legitimate eshu-review/<branch>/ file operations stay allowed ---
allow 'cp "$(git rev-parse --path-format=absolute --absolute-git-dir)/eshu-review/my-branch/claims.md" /tmp/c.md'
allow 'mv "$(git rev-parse --path-format=absolute --absolute-git-dir)/eshu-review/a/verdict.md" "$(git rev-parse --path-format=absolute --absolute-git-dir)/eshu-review/b/verdict.md"'
deny 'ln -s "$(git rev-parse --git-common-dir)/." /tmp/g'
deny 'ln -s .GIT /tmp/g'
deny "t\\mux send-keys -t 0 'pus' 'h it' Enter"
deny "bun -e 'console.log(1)' .git/e*/o*"
deny 'mkdir -p .git/e*/o*'

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
