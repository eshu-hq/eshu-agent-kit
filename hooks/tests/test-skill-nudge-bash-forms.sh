#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-skill-nudge-bash-forms.sh - hermetic seeded RED/GREEN tests
# for the expanded Bash write forms of hooks/skill-nudge.sh (#174): gofmt -w,
# goimports -w, git checkout --, git restore, git apply, patch, install,
# dd of=, and truncate.
#
# The hook runs through its own `#!/bin/bash` shebang (macOS bash 3.2), not
# through the PATH bash this script runs under.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_GLOBAL_HOOK KIT_GLOBAL_PEER KIT_HARNESS
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
SID="bashforms174-test-session"
SID12="${SID:0:12}"
cleanup() {
	rm -rf "${WORK}"
	rm -f "/tmp/claude-skill-loaded-${SID12}-"* "/tmp/claude-skill-override-${SID12}"
}
trap cleanup EXIT
cleanup_markers() { rm -f "/tmp/claude-skill-loaded-${SID12}-"* "/tmp/claude-skill-override-${SID12}"; }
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

REPO="${WORK}/consumer"
mkdir -p "${REPO}/pkg" "${REPO}/docs/public" "${REPO}/notesdir"
git -C "${REPO}" init -q
"${KIT}/install.sh" --hooks --repo "${REPO}" >/dev/null 2>&1
HOOK="${REPO}/.claude/hooks/skill-nudge.sh"
HELPER="${KIT}/hooks/lib/bash-write-targets.py"
GO="${REPO}/pkg/x.go"
printf 'package pkg\n' >"${GO}"
printf 'package pkg\n' >"${REPO}/a.go"
printf 'hello\n' >"${REPO}/notes.txt"
printf 'hello\n' >"${REPO}/notesdir/a.txt"
mkdir -p "${REPO}/symdir"
ln -s "${REPO}/pkg" "${REPO}/symdir/link-pkg"
ln -s "${REPO}/pkg/x.go" "${REPO}/symdir/link.go"
printf 'plain\n' >"${REPO}/symdir/plain.txt"

[ -e "${REPO}/.claude/hooks/lib/bash_write_extra.py" ] &&
	ok "installer links bash_write_extra.py" || no "installer links bash_write_extra.py"
[ -e "${REPO}/.claude/hooks/lib/bash_patch_parse.py" ] &&
	ok "installer links bash_patch_parse.py" || no "installer links bash_patch_parse.py"

# --- Patch fixtures ---
cat >"${REPO}/gov.diff" <<'EOF'
diff --git a/pkg/x.go b/pkg/x.go
--- a/pkg/x.go
+++ b/pkg/x.go
@@ -1 +1 @@
-package pkg
+package pkg // edit
EOF

cat >"${REPO}/gov-p0.diff" <<'EOF'
--- pkg/x.go	2026-01-01 00:00:00 +0000
+++ pkg/x.go	2026-01-01 00:00:00 +0000
@@ -1 +1 @@
-package pkg
+package pkg // edit
EOF

cat >"${REPO}/gov-sub.diff" <<'EOF'
diff --git a/x.go b/x.go
--- a/x.go
+++ b/x.go
@@ -1 +1 @@
-package pkg
+package pkg // edit
EOF

cat >"${REPO}/notes.diff" <<'EOF'
--- a/notes.txt
+++ b/notes.txt
@@ -1 +1,3 @@
-hello
+world
+-- a/pkg/x.go
+++ b/pkg/x.go
EOF

cat >"${REPO}/rename.diff" <<'EOF'
diff --git a/notes.txt b/pkg/x.go
similarity index 100%
rename from notes.txt
rename to pkg/x.go
EOF

cat >"${REPO}/bin.diff" <<'EOF'
diff --git a/pkg/x.go b/pkg/x.go
index 1111111..2222222 100644
GIT binary patch
literal 4
LcmZQzU|<0R00031
EOF

cat >"${REPO}/ctx.diff" <<'EOF'
*** pkg/x.go	2026-01-01 00:00:00 +0000
--- pkg/x.go	2026-01-01 00:00:00 +0000
***************
*** 1 ****
! package pkg
--- 1 ----
! package pkg // ctx
EOF

cat >"${REPO}/del.diff" <<'EOF'
--- a/pkg/x.go
+++ /dev/null
@@ -1 +0,0 @@
-package pkg
EOF

cat >"${REPO}/create-ungov.diff" <<'EOF'
--- /dev/null
+++ b/notes.txt
@@ -0,0 +1 @@
+new line
EOF

cat >"${REPO}/multi.diff" <<'EOF'
--- a/pkg/x.go
+++ b/pkg/x.go
@@ -1 +1 @@
-package pkg
+package pkg // edit
--- a/docs/public/g.md
+++ b/docs/public/g.md
@@ -0,0 +1 @@
+# Guide
EOF

python3 - "${REPO}/big.diff" <<'PY'
import sys
with open(sys.argv[1], "w") as f:
    f.write("--- a/pkg/x.go\n+++ b/pkg/x.go\n")
    f.write(" " * (1024 * 1024 + 64))
PY

mk_payload() { # <cwd> <command>
	CWD_ARG="$1" CMD_ARG="$2" SID_ARG="${SID}" python3 - <<'PY'
import json, os
print(json.dumps({
    "session_id": os.environ["SID_ARG"],
    "tool_name": "Bash",
    "cwd": os.environ["CWD_ARG"],
    "tool_input": {"command": os.environ["CMD_ARG"]},
}))
PY
}

LAST_ERR=""
NL="$(printf '\nx')"
NL="${NL%x}"
run_hook() { # <stdin-text>
	LAST_RC=0
	LAST_ERR="$(printf '%s' "$1" | "${HOOK}" 2>&1 >/dev/null)" || LAST_RC=$?
}
expect() { # <want-rc> <label> <cwd> <command>
	run_hook "$(mk_payload "$3" "$4")"
	if [ "${LAST_RC}" -eq "$1" ]; then ok "$2"; else no "$2 (want exit $1, got ${LAST_RC}: ${LAST_ERR})"; fi
}
targets_of() {
	mk_payload "${REPO}" "$1" | python3 "${HELPER}" | sed 1,2d
}
expect_no_targets() { # <label> <command>
	local out
	out="$(targets_of "$2")"
	[ -z "${out}" ] && ok "helper: ${1}" || no "helper: ${1} (got: ${out})"
}
expect_target() { # <label> <command> <want>
	local out
	out="$(targets_of "$2")"
	[ "${out}" = "$3" ] && ok "helper: ${1}" || no "helper: ${1} (want: $3, got: ${out:-none})"
}

# --- RED: every new write form refused without skill loaded ---
cleanup_markers
expect 2 "RED gofmt -w" "${REPO}" "gofmt -w pkg/x.go"
expect 2 "RED gofmt -s -w" "${REPO}" "gofmt -s -w pkg/x.go"
expect 2 "RED gofmt -sw" "${REPO}" "gofmt -sw pkg/x.go"
expect 2 "RED gofmt -w -- file" "${REPO}" "gofmt -w -- pkg/x.go"
expect 2 "RED gofmt -r PATTERN -w file" "${REPO}" "gofmt -r 'a -> b' -w pkg/x.go"
expect 2 "RED gofmt -w dir containing .go file" "${REPO}" "gofmt -w pkg"
expect 2 "RED goimports -w" "${REPO}" "goimports -w pkg/x.go"
expect 2 "RED goimports -w -local PREFIX file" "${REPO}" "goimports -w -local github.com/eshu-hq/eshu pkg/x.go"
expect 2 "RED git checkout -- file" "${REPO}" "git checkout -- pkg/x.go"
expect 2 "RED git checkout -- ." "${REPO}" "git checkout -- ."
expect 2 "RED git checkout -- pkg" "${REPO}" "git checkout -- pkg"
expect 2 "RED git checkout HEAD -- file" "${REPO}" "git checkout HEAD -- pkg/x.go"
expect 2 "RED git -C DIR checkout -- file" "${REPO}" "git -C pkg checkout -- x.go"
expect 2 "RED git -C DIR checkout -- ." "${REPO}" "git -C pkg checkout -- ."
expect 2 "RED git restore file" "${REPO}" "git restore pkg/x.go"
expect 2 "RED git restore ." "${REPO}" "git restore ."
expect 2 "RED git restore pkg" "${REPO}" "git restore pkg"
expect 2 "RED git restore --source=HEAD -- file" "${REPO}" "git restore --source=HEAD -- pkg/x.go"
expect 2 "RED git restore -s HEAD file" "${REPO}" "git restore -s HEAD pkg/x.go"
expect 2 "RED git restore -SW file" "${REPO}" "git restore -SW pkg/x.go"
expect 2 "RED git restore --staged --worktree file" "${REPO}" "git restore --staged --worktree pkg/x.go"
expect 2 "RED git -C DIR restore file" "${REPO}" "git -C pkg restore x.go"
expect 2 "RED git -C DIR restore ." "${REPO}" "git -C pkg restore ."
expect 2 "RED git global opts before restore" "${REPO}" "git -c core.autocrlf=false --git-dir=.git --work-tree=. restore pkg/x.go"
expect 2 "RED install -m 0644 src dst" "${REPO}" "install -m 0644 a.go pkg/x.go"
expect 2 "RED install -Dm0644 src dst" "${REPO}" "install -Dm0644 a.go pkg/x.go"
expect 2 "RED install with bool and value flags" "${REPO}" "install -D -p -C -o root -g wheel -S .bak a.go pkg/x.go"
expect 2 "RED install -t DIR src" "${REPO}" "install -t pkg a.go"
expect 2 "RED install --target-directory=DIR src" "${REPO}" "install --target-directory=pkg a.go"
expect 2 "RED install -tDIR src" "${REPO}" "install -tpkg a.go"
expect 2 "RED install into existing dir" "${REPO}" "install a.go pkg/"
expect 2 "RED dd of=file" "${REPO}" "dd if=/dev/zero of=pkg/x.go bs=1 count=0"
expect 2 "RED dd quoted of=\"file\"" "${REPO}" 'dd if=/dev/zero of="pkg/x.go" bs=1 count=0'
expect 2 "RED truncate -s 0 file" "${REPO}" "truncate -s 0 pkg/x.go"
expect 2 "RED truncate -s0 file" "${REPO}" "truncate -s0 pkg/x.go"
expect 2 "RED truncate --size=0 file" "${REPO}" "truncate --size=0 pkg/x.go"
expect 2 "RED truncate -s -10 file" "${REPO}" "truncate -s -10 pkg/x.go"
expect 2 "RED truncate -r ref file" "${REPO}" "truncate -r notes.txt pkg/x.go"
expect 2 "RED git apply file.diff" "${REPO}" "git apply gov.diff"
expect 2 "RED git apply < file.diff" "${REPO}" "git apply < gov.diff"
expect 2 "RED git apply -p0 file.diff" "${REPO}" "git apply -p0 gov-p0.diff"
expect 2 "RED git apply --directory=pkg file.diff" "${REPO}" "git apply --directory=pkg gov-sub.diff"
expect 2 "RED git -C pkg apply ../gov-sub.diff" "${REPO}" "git -C pkg apply ../gov-sub.diff"
expect 2 "RED git -C pkg apply < gov-sub.diff" "${REPO}" "git -C pkg apply < gov-sub.diff"
expect 2 "RED git apply rename to" "${REPO}" "git apply rename.diff"
expect 2 "RED git apply binary diff --git" "${REPO}" "git apply bin.diff"
expect 2 "RED git apply deletion diff" "${REPO}" "git apply del.diff"
expect 2 "RED git apply -R reverse" "${REPO}" "git apply -R gov.diff"
expect 2 "RED patch -i file.diff" "${REPO}" "patch -i gov-p0.diff"
expect 2 "RED patch -p1 < file.diff" "${REPO}" "patch -p1 < gov.diff"
expect 2 "RED patch -p1 --input=file.diff" "${REPO}" "patch -p1 --input=gov.diff"
expect 2 "RED patch -Np1 < file.diff" "${REPO}" "patch -Np1 < gov.diff"
expect 2 "RED patch target.go patch.diff" "${REPO}" "patch pkg/x.go notes.diff"
expect 2 "RED patch -d pkg -p1 < file.diff" "${REPO}" "patch -d pkg -p1 < gov-sub.diff"
expect 2 "RED patch -o target.go -i notes.diff" "${REPO}" "patch -o pkg/x.go -i notes.diff"
expect 2 "RED patch context diff" "${REPO}" "patch -i ctx.diff"

run_hook "$(mk_payload "${REPO}" "git apply multi.diff")"
case "${LAST_ERR}" in
*golang-engineering*eshu-publish* | *eshu-publish*golang-engineering*)
	ok "multi-file patch lists every missing skill once"
	;;
*) no "multi-file patch lists every missing skill once: ${LAST_ERR}" ;;
esac

# --- Loaded skill unlocks every new form ---
touch "/tmp/claude-skill-loaded-${SID12}-golang-engineering"
expect 0 "GREEN loaded: gofmt -w" "${REPO}" "gofmt -w pkg/x.go"
expect 0 "GREEN loaded: goimports -w" "${REPO}" "goimports -w pkg/x.go"
expect 0 "GREEN loaded: git checkout --" "${REPO}" "git checkout -- pkg/x.go"
expect 0 "GREEN loaded: git checkout -- ." "${REPO}" "git checkout -- ."
expect 0 "GREEN loaded: git checkout -- pkg" "${REPO}" "git checkout -- pkg"
expect 0 "GREEN loaded: git restore" "${REPO}" "git restore pkg/x.go"
expect 0 "GREEN loaded: git restore ." "${REPO}" "git restore ."
expect 0 "GREEN loaded: git restore pkg" "${REPO}" "git restore pkg"
expect 0 "GREEN loaded: install" "${REPO}" "install -m 0644 a.go pkg/x.go"
expect 0 "GREEN loaded: dd of=" "${REPO}" "dd if=/dev/zero of=pkg/x.go bs=1 count=0"
expect 0 "GREEN loaded: truncate" "${REPO}" "truncate -s 0 pkg/x.go"
expect 0 "GREEN loaded: git apply" "${REPO}" "git apply gov.diff"
expect 0 "GREEN loaded: patch" "${REPO}" "patch -p1 < gov.diff"
expect 2 "RED loaded: multi-file patch still blocks ungoverned second surface" "${REPO}" "git apply multi.diff"
cleanup_markers

# --- GREEN: ungoverned paths and non-writing/read-only variants ---
expect 0 "GREEN ungoverned gofmt -w" "${REPO}" "gofmt -w notes.txt"
expect 0 "GREEN ungoverned goimports -w" "${REPO}" "goimports -w notes.txt"
expect 0 "GREEN ungoverned git checkout --" "${REPO}" "git checkout -- notes.txt"
expect 0 "GREEN ungoverned dir: git checkout -- ." "${REPO}/notesdir" "git checkout -- ."
expect 0 "GREEN ungoverned dir: git checkout -- notesdir" "${REPO}" "git checkout -- notesdir"
expect 0 "GREEN ungoverned git restore" "${REPO}" "git restore notes.txt"
expect 0 "GREEN ungoverned dir: git restore ." "${REPO}/notesdir" "git restore ."
expect 0 "GREEN ungoverned dir: git restore notesdir" "${REPO}" "git restore notesdir"
expect 0 "GREEN git restore dir skips symlinks" "${REPO}" "git restore symdir"
expect 0 "GREEN git checkout -- dir skips symlinks" "${REPO}" "git checkout -- symdir"
expect_target "git restore symdir skips symlinks" "git restore symdir" "${REPO}/symdir/plain.txt"
expect_target "git checkout -- symdir skips symlinks" "git checkout -- symdir" "${REPO}/symdir/plain.txt"
expect 0 "GREEN ungoverned install" "${REPO}" "install -m 0644 notes.txt notesdir/b.txt"
expect 0 "GREEN ungoverned dd of=" "${REPO}" "dd if=/dev/zero of=notes.txt bs=1 count=0"
expect 0 "GREEN ungoverned truncate" "${REPO}" "truncate -s 0 notes.txt"
expect 0 "GREEN ungoverned git apply" "${REPO}" "git apply notes.diff"
expect 0 "GREEN ungoverned patch" "${REPO}" "patch -p1 < notes.diff"
expect 0 "GREEN create ungoverned ignores /dev/null" "${REPO}" "git apply create-ungov.diff"

expect_target "notes.diff hunk fake headers are ignored" "git apply notes.diff" "${REPO}/notes.txt"
expect_target "create-ungov.diff ignores /dev/null" "git apply create-ungov.diff" "${REPO}/notes.txt"
expect_target "truncate -r ref.go notes.txt reports only notes.txt" "truncate -r pkg/x.go notes.txt" "${REPO}/notes.txt"
expect_target "truncate --reference=ref.go notes.txt reports only notes.txt" "truncate --reference=pkg/x.go notes.txt" "${REPO}/notes.txt"
expect_target "gofmt -r VALUE -w notes.txt skips -r value" "gofmt -r pkg/x.go -w notes.txt" "${REPO}/notes.txt"
expect_target "goimports -local VALUE -w notes.txt skips -local value" "goimports -local pkg/x.go -w notes.txt" "${REPO}/notes.txt"
expect_target "install -t pkg a.go resolves pkg/a.go" "install -t pkg a.go" "${REPO}/pkg/a.go"

expect 0 "GREEN truncate -r governed ref into ungoverned file" "${REPO}" "truncate -r pkg/x.go notes.txt"
expect 0 "GREEN gofmt without -w" "${REPO}" "gofmt pkg/x.go"
expect 0 "GREEN gofmt -d (diff only)" "${REPO}" "gofmt -d pkg/x.go"
expect 0 "GREEN gofmt -w=false" "${REPO}" "gofmt -w=false pkg/x.go"
expect 0 "GREEN goimports without -w" "${REPO}" "goimports pkg/x.go"
expect 0 "GREEN git checkout branch" "${REPO}" "git checkout main"
expect 0 "GREEN git checkout -b branch" "${REPO}" "git checkout -b feat/new"
expect 0 "GREEN git checkout path without -- (ambiguous)" "${REPO}" "git checkout pkg/x.go"
expect 0 "GREEN git restore --staged only" "${REPO}" "git restore --staged pkg/x.go"
expect 0 "GREEN git restore --staged dir only" "${REPO}" "git restore --staged ."
expect 0 "GREEN git restore -S only" "${REPO}" "git restore -S pkg/x.go"
expect 0 "GREEN git apply --check" "${REPO}" "git apply --check gov.diff"
expect 0 "GREEN git apply --stat" "${REPO}" "git apply --stat gov.diff"
expect 0 "GREEN git apply --numstat" "${REPO}" "git apply --numstat gov.diff"
expect 0 "GREEN git apply --summary" "${REPO}" "git apply --summary gov.diff"
expect 0 "GREEN git apply --cached" "${REPO}" "git apply --cached gov.diff"
expect 0 "GREEN patch --dry-run" "${REPO}" "patch --dry-run -i gov-p0.diff"
expect 0 "GREEN patch -C (BSD check)" "${REPO}" "patch -C -p1 < gov.diff"
expect 0 "GREEN install -d dir" "${REPO}" "install -d pkg/sub"
expect 0 "GREEN install --directory dir" "${REPO}" "install --directory pkg/sub"
expect 0 "GREEN dd of=/dev/null" "${REPO}" "dd if=pkg/x.go of=/dev/null"
expect 0 "GREEN dd without of=" "${REPO}" "dd if=pkg/x.go"

for ro in \
	"gofmt pkg/x.go" "gofmt -d pkg/x.go" "gofmt -w=false pkg/x.go" \
	"goimports pkg/x.go" "git checkout main" "git checkout -b feat" \
	"git restore --staged pkg/x.go" "git restore -S pkg/x.go" \
	"git apply --check gov.diff" "git apply --stat gov.diff" "git apply --cached gov.diff" \
	"patch --dry-run -i gov-p0.diff" "patch -C -p1 < gov.diff" \
	"install -d pkg/sub" "install --directory pkg/sub" \
	"dd if=pkg/x.go of=/dev/null" "dd if=pkg/x.go"; do
	expect_no_targets "read-only/non-write: ${ro}" "${ro}"
done

# --- Fail-open: dynamic paths, globs, xargs, missing/big patches, piped stdin ---
for dyn_cmd in \
	'gofmt -w "$TARGET"' 'gofmt -w pkg/*.go' 'goimports -w $(echo pkg/x.go)' \
	'git checkout -- "$TARGET"' 'git restore "$TARGET"' 'git -C "$DIR" restore x.go' \
	'install -m 0644 a.go "$DST"' 'dd if=/dev/zero of="$OUT"' 'truncate -s 0 "$TARGET"' \
	'git apply "$PATCH"' 'git apply missing.diff' 'git apply pkg' 'git apply big.diff' \
	'patch -i "$PATCH"' 'patch -i missing.diff' 'patch -p1 < missing.diff' \
	'cat gov.diff | git apply' 'cat gov.diff | patch -p1' \
	'printf "pkg/x.go\n" | xargs gofmt -w'; do
	expect 0 "GREEN fail-open: ${dyn_cmd}" "${REPO}" "${dyn_cmd}"
	expect_no_targets "fail-open: ${dyn_cmd}" "${dyn_cmd}"
done

# --- Pure-bash screen superset, quote/backslash/continuation splits, python starts ---
REAL_PY="$(command -v python3)"
SHIM="${WORK}/shim"
mkdir -p "${SHIM}"
printf '#!/bin/bash\necho x >>"%s/pycount"\nexec "%s" "$@"\n' "${WORK}" "${REAL_PY}" >"${SHIM}/python3"
chmod +x "${SHIM}/python3"
python_starts() { # <payload>
	rm -f "${WORK}/pycount"
	printf '%s' "$1" | PATH="${SHIM}:${PATH}" "${HOOK}" >/dev/null 2>&1
	if [ -f "${WORK}/pycount" ]; then wc -l <"${WORK}/pycount" | tr -d ' '; else echo 0; fi
}

superset_row() { # <command>
	local out n label="${1//${NL}/<newline>}"
	out="$(targets_of "$1")"
	n="$(python_starts "$(mk_payload "${REPO}" "$1")")"
	if [ -n "${out}" ] && [ "${n}" -eq 1 ]; then
		ok "screen covers and costs 1 python start: ${label}"
	else
		no "screen covers and costs 1 python start: ${label} (targets=${out:-none}, starts=${n})"
	fi
}

cleanup_markers
for c in \
	"gofmt -w pkg/x.go" "goimports -w pkg/x.go" "git checkout -- pkg/x.go" \
	"git restore pkg/x.go" "git apply gov.diff" "git apply < gov.diff" \
	"patch -i gov-p0.diff" "patch -p1 < gov.diff" "patch pkg/x.go notes.diff" \
	"install -m 0644 a.go pkg/x.go" "dd if=/dev/zero of=pkg/x.go" "truncate -s 0 pkg/x.go" \
	"g'ofmt' -w pkg/x.go" 'go\imports -w pkg/x.go' "git check\\${NL}out -- pkg/x.go" \
	"git r'estore' pkg/x.go" 'git a"pply" gov.diff' "p'atch' -i gov-p0.diff" \
	"in'stall' -m 0644 a.go pkg/x.go" "dd o'f'=pkg/x.go" "trun'cate' -s 0 pkg/x.go"; do
	superset_row "${c}"
done

# Common read-only git/go commands still incur 0 python starts.
for ro in "git status" "git add pkg/x.go" "git diff" "git log -5" "go test ./..."; do
	n="$(python_starts "$(mk_payload "${REPO}" "${ro}")")"
	[ "${n}" = 0 ] && ok "0 python starts for: ${ro}" || no "0 python starts for: ${ro} (${n} starts)"
done

printf '%s passed, %s failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
