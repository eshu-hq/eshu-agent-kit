# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-rename-cases.sh - sourced by test-proof-gate.sh.
# Covers git diff -M rename detection, exact-only 1-to-1 multiset carried-line
# consumption for added-escape-hatches, deleted-file removed-sql-refs under -M,
# space-bearing diff paths, waiver laundering, and identifier-change rejections.
# shellcheck shell=bash

# ============================================================================
# 19. Rename-aware (-M) and exact-only carried-line added-escape-hatches
# ============================================================================

# 19a. Positive: pure git mv of .go files containing #nosec, //nolint, t.Skip(, time.Sleep( -> PASS
R_REN="${WORK}/rename-escape"
init_repo "${R_REN}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_REN}/pkg/old" "${R_REN}/pkg/moved"
cat >"${R_REN}/pkg/old/worker.go" <<'EOF'
package old
import "time"
const nvdSeedOpenNoFollow = 0
func Open(seedPath string) string {
	time.Sleep(10 * time.Millisecond)
	_ = nvdSeedOpenNoFollow // #nosec G304 -- operator-configured seed path
	return seedPath //nolint:gosec // fixed local fixture path
}
EOF
cat >"${R_REN}/pkg/old/worker_test.go" <<'EOF'
package old
import "testing"
func TestOpen(t *testing.T) {
	if testing.Short() {
		t.Skip("short mode")
	}
	_ = Open("x")
}
EOF
git -C "${R_REN}" add -A && git -C "${R_REN}" commit -q -m "seed pre-existing escape hatches"
git -C "${R_REN}" checkout -q -b feat/pure-mv
git -C "${R_REN}" mv pkg/old/worker.go pkg/moved/worker.go
git -C "${R_REN}" mv pkg/old/worker_test.go pkg/moved/worker_test.go
git -C "${R_REN}" commit -q -m "pure git mv of go files with pre-existing escape hatches"
expect_allow "git push GREEN: pure git mv of .go files with #nosec, //nolint, t.Skip(, time.Sleep(" "${R_REN}" "git push"

# 19b. Positive: cross-file verbatim move of exact stripped #nosec, //nolint, t.Skip(, time.Sleep( lines -> PASS
R_XFILE="${WORK}/xfile-verbatim-escape"
init_repo "${R_XFILE}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_XFILE}/pkg/src" "${R_XFILE}/pkg/dst"
cat >"${R_XFILE}/pkg/src/a.go" <<'EOF'
package src
import "time"
const (
	warningToken = "osv_next_page_token" // #nosec G101 -- warning_code value, not a credential
)
func Helper(p string) string {
	time.Sleep(10 * time.Millisecond)
	return p //nolint:gosec // fixed fixture path
}
func Keep() int { return 1 }
EOF
cat >"${R_XFILE}/pkg/src/a_test.go" <<'EOF'
package src
import "testing"
func TestKeep(t *testing.T) { _ = Keep() }
func TestMovedSkip(t *testing.T) {
	if testing.Short() {
		t.Skip("verbatim cross-file skip")
	}
}
EOF
git -C "${R_XFILE}" add -A && git -C "${R_XFILE}" commit -q -m "seed cross-file verbatim lines"
git -C "${R_XFILE}" checkout -q -b feat/xfile-verbatim
cat >"${R_XFILE}/pkg/src/a.go" <<'EOF'
package src
func Keep() int { return 1 }
EOF
cat >"${R_XFILE}/pkg/src/a_test.go" <<'EOF'
package src
import "testing"
func TestKeep(t *testing.T) { _ = Keep() }
EOF
cat >"${R_XFILE}/pkg/dst/b.go" <<'EOF'
package dst
import "time"
const (
	warningToken = "osv_next_page_token" // #nosec G101 -- warning_code value, not a credential
)
func MovedHelper(p string) string {
	if p != "" {
		time.Sleep(10 * time.Millisecond)
	}
	return p //nolint:gosec // fixed fixture path
}
EOF
cat >"${R_XFILE}/pkg/dst/b_test.go" <<'EOF'
package dst
import "testing"
func TestMovedHelper(t *testing.T) {
	if testing.Short() {
		t.Skip("verbatim cross-file skip")
	}
	_ = MovedHelper("x")
}
EOF
git -C "${R_XFILE}" add -A && git -C "${R_XFILE}" commit -q -m "move exact stripped escape-hatch lines across files"
expect_allow "git push GREEN: cross-file verbatim move of exact stripped #nosec, //nolint, t.Skip(, time.Sleep(" "${R_XFILE}" "git push"

# 19c. Deleted .go file with SQL CTE still triggers removed-sql-refs under -M -> FAIL
R_DELSQL="${WORK}/del-sql-cte"
init_repo "${R_DELSQL}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_DELSQL}/pkg/q"
cat >"${R_DELSQL}/pkg/q/old_query.go" <<'EOF'
package q
const deletedSQL = `
WITH deleted_file_cte AS (SELECT 1)
SELECT * FROM deleted_file_cte
`
EOF
cat >"${R_DELSQL}/pkg/q/consumer_test.go" <<'EOF'
package q
import "strings"
func checkDeletedSQL(s string) bool { return strings.Contains(s, "deleted_file_cte") }
EOF
git -C "${R_DELSQL}" add -A && git -C "${R_DELSQL}" commit -q -m "seed deleted-file sql cte"
git -C "${R_DELSQL}" checkout -q -b feat/del-sql
git -C "${R_DELSQL}" rm -q pkg/q/old_query.go
git -C "${R_DELSQL}" commit -q -m "delete go file containing CTE"
expect_block "git push RED: deleted .go file CTE still caught by removed-sql-refs under -M" "${R_DELSQL}" "git push" "removed-sql-refs"

# 19d. Negative: adding net-new #nosec, //nolint, t.Skip(, time.Sleep( -> FAIL each
R_NETNEW="${WORK}/netnew-escape"
init_repo "${R_NETNEW}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_NETNEW}/pkg/n"
printf 'package n\nfunc F(p string) string { return p }\n' >"${R_NETNEW}/pkg/n/n.go"
printf 'package n\nimport "testing"\nfunc TestF(t *testing.T) { _ = F("x") }\n' >"${R_NETNEW}/pkg/n/n_test.go"
git -C "${R_NETNEW}" add -A && git -C "${R_NETNEW}" commit -q -m "seed clean pkg/n"

git -C "${R_NETNEW}" checkout -q -b feat/new-nosec main
printf 'package n\nfunc F(p string) string { _ = p; return p } // #nosec G304 -- net new\n' >"${R_NETNEW}/pkg/n/n.go"
printf '// touched\n' >>"${R_NETNEW}/pkg/n/n_test.go"
git -C "${R_NETNEW}" add -A && git -C "${R_NETNEW}" commit -q -m "add net-new #nosec"
expect_block "git push RED: net-new #nosec fails" "${R_NETNEW}" "git push" "added-escape-hatches"

git -C "${R_NETNEW}" checkout -q -b feat/new-nolint main
printf 'package n\nfunc F(p string) string { return p } //nolint:gosec\n' >"${R_NETNEW}/pkg/n/n.go"
printf '// touched\n' >>"${R_NETNEW}/pkg/n/n_test.go"
git -C "${R_NETNEW}" add -A && git -C "${R_NETNEW}" commit -q -m "add net-new //nolint"
expect_block "git push RED: net-new //nolint fails" "${R_NETNEW}" "git push" "added-escape-hatches"

git -C "${R_NETNEW}" checkout -q -b feat/new-skip main
cat >"${R_NETNEW}/pkg/n/n_test.go" <<'EOF'
package n
import "testing"
func TestF(t *testing.T) {
	t.Skip("net-new skip")
	_ = F("x")
}
EOF
git -C "${R_NETNEW}" add -A && git -C "${R_NETNEW}" commit -q -m "add net-new t.Skip("
expect_block "git push RED: net-new t.Skip( fails" "${R_NETNEW}" "git push" "added-escape-hatches"

git -C "${R_NETNEW}" checkout -q -b feat/new-sleep main
cat >"${R_NETNEW}/pkg/n/n.go" <<'EOF'
package n
import "time"
func F(p string) string {
	time.Sleep(time.Millisecond)
	return p
}
EOF
printf '// touched\n' >>"${R_NETNEW}/pkg/n/n_test.go"
git -C "${R_NETNEW}" add -A && git -C "${R_NETNEW}" commit -q -m "add net-new time.Sleep("
expect_block "git push RED: net-new time.Sleep( fails" "${R_NETNEW}" "git push" "added-escape-hatches"

# 19e. Negative: duplicating a removed line (1 removed, 2 added) -> FAIL
R_DUP="${WORK}/dup-escape"
init_repo "${R_DUP}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_DUP}/pkg/a" "${R_DUP}/pkg/b"
cat >"${R_DUP}/pkg/a/a.go" <<'EOF'
package a
func OldA(p string) string {
	_ = p // #nosec G304 -- reason A
	return p
}
EOF
printf 'package a\nimport "testing"\nfunc TestOldA(t *testing.T) { _ = OldA("x") }\n' >"${R_DUP}/pkg/a/a_test.go"
git -C "${R_DUP}" add -A && git -C "${R_DUP}" commit -q -m "seed single #nosec"
git -C "${R_DUP}" checkout -q -b feat/dup-nosec
printf 'package a\nfunc OldA(p string) string { return p }\n' >"${R_DUP}/pkg/a/a.go"
printf '// touched\n' >>"${R_DUP}/pkg/a/a_test.go"
cat >"${R_DUP}/pkg/b/b.go" <<'EOF'
package b
func NewB(p string) string {
	_ = p // #nosec G304 -- reason A
	_ = p // #nosec G304 -- reason A
	return p
}
EOF
printf 'package b\nimport "testing"\nfunc TestNewB(t *testing.T) { _ = NewB("x") }\n' >"${R_DUP}/pkg/b/b_test.go"
git -C "${R_DUP}" add -A && git -C "${R_DUP}" commit -q -m "duplicate 1 removed #nosec into 2 added"
expect_block "git push RED: 1 removed line cannot cancel 2 identical added lines" "${R_DUP}" "git push" "added-escape-hatches"

# 19f. Negative: waiver laundering (removing waived t.Skip("x") // waiver: ... and adding unwaived t.Skip("x")) -> FAIL
R_LAUND="${WORK}/waiver-launder"
init_repo "${R_LAUND}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_LAUND}/pkg/w"
printf 'package w\nfunc Work() int { return 1 }\n' >"${R_LAUND}/pkg/w/w.go"
cat >"${R_LAUND}/pkg/w/w_test.go" <<'EOF'
package w
import "testing"
func TestWork(t *testing.T) {
	t.Skip("x") // waiver: legacy integration harness
	_ = Work()
}
EOF
git -C "${R_LAUND}" add -A && git -C "${R_LAUND}" commit -q -m "seed waived t.Skip line"
git -C "${R_LAUND}" checkout -q -b feat/launder-skip
cat >"${R_LAUND}/pkg/w/w_test.go" <<'EOF'
package w
import "testing"
func TestWork(t *testing.T) {
	t.Skip("x")
	_ = Work()
}
EOF
git -C "${R_LAUND}" add -A && git -C "${R_LAUND}" commit -q -m "strip waiver comment from t.Skip"
expect_block "git push RED: removed t.Skip(\"x\") // waiver: ... cannot launder added unwaived t.Skip(\"x\")" "${R_LAUND}" "git push" "added-escape-hatches"

# 19g. Negative: space-bearing path sp ace/a b.go with diff.mnemonicPrefix=true -> FAIL
R_SPACE="${WORK}/space-path-escape"
init_repo "${R_SPACE}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
git -C "${R_SPACE}" config diff.mnemonicPrefix true
mkdir -p "${R_SPACE}/sp ace"
printf 'package spacepkg\nfunc Run() int { return 1 }\n' >"${R_SPACE}/sp ace/a b.go"
printf 'package spacepkg\nimport "testing"\nfunc TestRun(t *testing.T) { _ = Run() }\n' >"${R_SPACE}/sp ace/a b_test.go"
git -C "${R_SPACE}" add -A && git -C "${R_SPACE}" commit -q -m "seed space path go files"
git -C "${R_SPACE}" checkout -q -b feat/space-nosec
cat >"${R_SPACE}/sp ace/a b.go" <<'EOF'
package spacepkg
func Run() int {
	x := 1 // #nosec G104
	return x
}
EOF
printf '// touched\n' >>"${R_SPACE}/sp ace/a b_test.go"
git -C "${R_SPACE}" add -A && git -C "${R_SPACE}" commit -q -m "add #nosec G104 in path with spaces"
expect_block "git push RED: #nosec G104 in space-bearing path sp ace/a b.go with diff.mnemonicPrefix=true fails" "${R_SPACE}" "git push" "added-escape-hatches"

# 19h. Negative: ANY identifier change on a same-tail escape-hatch line MUST FAIL
R_IDCHG="${WORK}/ident-change-escape"
init_repo "${R_IDCHG}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_IDCHG}/pkg/a" "${R_IDCHG}/pkg/b" "${R_IDCHG}/pkg/evil"
printf 'package evil\nfunc Open(s string) {}\n' >"${R_IDCHG}/pkg/evil/evil.go"
printf 'package evil\nimport "testing"\nfunc TestOpen(t *testing.T) { Open("x") }\n' >"${R_IDCHG}/pkg/evil/evil_test.go"
cat >"${R_IDCHG}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(p, safe, s string) {
	_ = p // #nosec G304 -- reason A
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
	a() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
}
EOF
printf 'package a\nimport "testing"\nfunc TestRunA(t *testing.T) { RunA("x", "y", "z") }\n' >"${R_IDCHG}/pkg/a/calls_test.go"
git -C "${R_IDCHG}" add -A && git -C "${R_IDCHG}" commit -q -m "seed ident-change baseline"

# _ = p -> _ = q -> FAIL
git -C "${R_IDCHG}" checkout -q -b feat/id-p-to-q main
cat >"${R_IDCHG}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(q, safe, s string) {
	_ = q // #nosec G304 -- reason A
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
	a() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
}
EOF
printf '// touched\n' >>"${R_IDCHG}/pkg/a/calls_test.go"
git -C "${R_IDCHG}" add -A && git -C "${R_IDCHG}" commit -q -m "_ = p -> _ = q"
expect_block "git push RED: _ = p -> _ = q on same-tail #nosec fails" "${R_IDCHG}" "git push" "added-escape-hatches"

# _ = safe -> _ = Safe (case-only change) -> FAIL
git -C "${R_IDCHG}" checkout -q -b feat/id-safe-to-Safe main
cat >"${R_IDCHG}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(p, Safe, s string) {
	_ = p // #nosec G304 -- reason A
	_ = Safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
	a() //nolint:errcheck
	os.Open(Safe)
}
EOF
printf '// touched\n' >>"${R_IDCHG}/pkg/a/calls_test.go"
git -C "${R_IDCHG}" add -A && git -C "${R_IDCHG}" commit -q -m "_ = safe -> _ = Safe"
expect_block "git push RED: _ = safe -> _ = Safe on same-tail #nosec fails" "${R_IDCHG}" "git push" "added-escape-hatches"

# _ = safe -> _ = mySafe (CamelCase prefix) -> FAIL
git -C "${R_IDCHG}" checkout -q -b feat/id-safe-to-mySafe main
cat >"${R_IDCHG}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(p, mySafe, s string) {
	_ = p // #nosec G304 -- reason A
	_ = mySafe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
	a() //nolint:errcheck
	os.Open(mySafe)
}
EOF
printf '// touched\n' >>"${R_IDCHG}/pkg/a/calls_test.go"
git -C "${R_IDCHG}" add -A && git -C "${R_IDCHG}" commit -q -m "_ = safe -> _ = mySafe"
expect_block "git push RED: _ = safe -> _ = mySafe on same-tail #nosec fails" "${R_IDCHG}" "git push" "added-escape-hatches"

# evil.Open(s) -> Open(s) (qualifier drop, even into pkg/evil) -> FAIL
git -C "${R_IDCHG}" checkout -q -b feat/id-qual-drop main
cat >"${R_IDCHG}/pkg/a/calls.go" <<'EOF'
package a
import "os"
func a() {}
func RunA(p, safe, s string) {
	_ = p // #nosec G304 -- reason A
	_ = safe // #nosec G304 -- validated path
	a() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
}
EOF
printf '// touched\n' >>"${R_IDCHG}/pkg/a/calls_test.go"
cat >"${R_IDCHG}/pkg/evil/evil.go" <<'EOF'
package evil
func Open(s string) {}
func RunEvil(s string) {
	Open(s) // #nosec G304 -- validated path
}
EOF
printf '// touched\n' >>"${R_IDCHG}/pkg/evil/evil_test.go"
git -C "${R_IDCHG}" add -A && git -C "${R_IDCHG}" commit -q -m "evil.Open(s) -> Open(s)"
expect_block "git push RED: evil.Open(s) -> Open(s) qualifier drop on same-tail #nosec fails" "${R_IDCHG}" "git push" "added-escape-hatches"

# a() -> dangerous() -> FAIL
git -C "${R_IDCHG}" checkout -q -b feat/id-a-to-dangerous main
cat >"${R_IDCHG}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func dangerous() {}
func RunA(p, safe, s string) {
	_ = p // #nosec G304 -- reason A
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
	dangerous() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
}
EOF
printf '// touched\n' >>"${R_IDCHG}/pkg/a/calls_test.go"
git -C "${R_IDCHG}" add -A && git -C "${R_IDCHG}" commit -q -m "a() -> dangerous()"
expect_block "git push RED: a() -> dangerous() on same-tail //nolint fails" "${R_IDCHG}" "git push" "added-escape-hatches"

# os.Open(safe) -> exec.Command(safe) -> FAIL
git -C "${R_IDCHG}" checkout -q -b feat/id-os-to-exec main
cat >"${R_IDCHG}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os/exec"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(p, safe, s string) {
	_ = p // #nosec G304 -- reason A
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
	a() //nolint:errcheck
	exec.Command(safe) // #nosec G304 -- reason
}
EOF
printf '// touched\n' >>"${R_IDCHG}/pkg/a/calls_test.go"
git -C "${R_IDCHG}" add -A && git -C "${R_IDCHG}" commit -q -m "os.Open(safe) -> exec.Command(safe)"
expect_block "git push RED: os.Open(safe) -> exec.Command(safe) on same-tail #nosec fails" "${R_IDCHG}" "git push" "added-escape-hatches"
