# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-rename-cases.sh - sourced by test-proof-gate.sh.
# Covers rename-blindness (-M) and carried-line multiset consumption for
# added-escape-hatches, plus deleted-file removed-sql-refs preservation.
# shellcheck shell=bash

# ============================================================================
# 19. Rename-aware and carried-line-aware added-escape-hatches
# ============================================================================

# 19a. Pure git mv of .go files containing #nosec, t.Skip(, time.Sleep(, //nolint -> PASS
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

# 19b. Moved file with package-move prefix-strip and export-case renames on #nosec and //nolint lines -> PASS
git -C "${R_REN}" checkout -q -b feat/mv-rename-ident main
mkdir -p "${R_REN}/pkg/nvd"
git -C "${R_REN}" mv pkg/old/worker.go pkg/nvd/worker.go
git -C "${R_REN}" mv pkg/old/worker_test.go pkg/nvd/worker_test.go
cat >"${R_REN}/pkg/nvd/worker.go" <<'EOF'
package nvd
import "time"
const SeedOpenNoFollow = 0
func Open(SeedPath string) string {
	time.Sleep(10 * time.Millisecond)
	_ = SeedOpenNoFollow // #nosec G304 -- operator-configured seed path
	return SeedPath //nolint:gosec // fixed local fixture path
}
EOF
cat >"${R_REN}/pkg/nvd/worker_test.go" <<'EOF'
package nvd
import "testing"
func TestOpen(t *testing.T) {
	if testing.Short() {
		t.Skip("short mode")
	}
	_ = Open("x")
}
EOF
git -C "${R_REN}" add -A && git -C "${R_REN}" commit -q -m "move package and rename identifiers on carried #nosec and //nolint lines"
expect_allow "git push GREEN: moved file with renamed identifier on carried #nosec and //nolint lines" "${R_REN}" "git push"

# 19c. Cross-file split moving a #nosec constant with renamed identifier -> PASS
R_SPLIT="${WORK}/split-escape"
init_repo "${R_SPLIT}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
cat >"${R_SPLIT}/source_completeness.go" <<'EOF'
package main
const (
	warningKeep             = "keep"
	warningOSVNextPageToken = "osv_next_page_token" // #nosec G101 -- a warning_code value, not a credential
)
EOF
cat >"${R_SPLIT}/source_completeness_test.go" <<'EOF'
package main
import "testing"
func TestKeep(t *testing.T) { _ = warningKeep }
EOF
git -C "${R_SPLIT}" add -A && git -C "${R_SPLIT}" commit -q -m "seed source_completeness"
git -C "${R_SPLIT}" checkout -q -b feat/split
cat >"${R_SPLIT}/source_completeness.go" <<'EOF'
package main
const (
	warningKeep = "keep"
)
EOF
printf '// touched\n' >>"${R_SPLIT}/source_completeness_test.go"
mkdir -p "${R_SPLIT}/internal/osv"
cat >"${R_SPLIT}/internal/osv/completeness.go" <<'EOF'
package osv
const WarningNextPageToken = "osv_next_page_token" // #nosec G101 -- a warning_code value, not a credential
EOF
cat >"${R_SPLIT}/internal/osv/completeness_test.go" <<'EOF'
package osv
import "testing"
func TestToken(t *testing.T) { _ = WarningNextPageToken }
EOF
git -C "${R_SPLIT}" add -A && git -C "${R_SPLIT}" commit -q -m "split #nosec constant across files with renamed identifier"
expect_allow "git push GREEN: cross-file split of #nosec constant with identical justification" "${R_SPLIT}" "git push"

# 19d. Negative: removing #nosec with reason A cannot cancel adding #nosec with reason B -> FAIL
R_NEG="${WORK}/neg-escape"
init_repo "${R_NEG}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_NEG}/pkg/a" "${R_NEG}/pkg/b"
cat >"${R_NEG}/pkg/a/a.go" <<'EOF'
package a
import "time"
func OldA(p string) string {
	time.Sleep(time.Second)
	_ = p // #nosec G304 -- reason A
	_ = p // #nosec
	return p //nolint:gosec // old nolint reason
}
EOF
cat >"${R_NEG}/pkg/a/a_test.go" <<'EOF'
package a
import "testing"
func TestOldA(t *testing.T) {
	t.Skip("old skip reason")
	_ = OldA("x")
}
EOF
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "seed neg escape repo"

# Case 1: different #nosec reason -> FAIL
git -C "${R_NEG}" checkout -q -b feat/diff-nosec-reason main
mkdir -p "${R_NEG}/pkg/b"
cat >"${R_NEG}/pkg/a/a.go" <<'EOF'
package a
import "time"
func OldA(p string) string {
	time.Sleep(time.Second)
	_ = p // #nosec
	return p //nolint:gosec // old nolint reason
}
EOF
cat >"${R_NEG}/pkg/b/b.go" <<'EOF'
package b
func NewB(p string) string {
	_ = p // #nosec G304 -- completely different reason B
	return p
}
EOF
cat >"${R_NEG}/pkg/b/b_test.go" <<'EOF'
package b
import "testing"
func TestNewB(t *testing.T) { _ = NewB("x") }
EOF
printf '// touched\n' >>"${R_NEG}/pkg/a/a_test.go"
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "replace #nosec with different reason"
expect_block "git push RED: removed #nosec reason A cannot cancel added #nosec reason B" "${R_NEG}" "git push" "added-escape-hatches"

# Case 2: 1 removed #nosec cannot cancel 2 added #nosec with identical justification -> FAIL
git -C "${R_NEG}" checkout -q -b feat/dup-nosec main
mkdir -p "${R_NEG}/pkg/b"
cat >"${R_NEG}/pkg/a/a.go" <<'EOF'
package a
import "time"
func OldA(p string) string {
	time.Sleep(time.Second)
	_ = p // #nosec
	return p //nolint:gosec // old nolint reason
}
EOF
cat >"${R_NEG}/pkg/b/b.go" <<'EOF'
package b
func NewB(p string) string {
	_ = p // #nosec G304 -- reason A
	_ = p // #nosec G304 -- reason A
	return p
}
EOF
cat >"${R_NEG}/pkg/b/b_test.go" <<'EOF'
package b
import "testing"
func TestNewB(t *testing.T) { _ = NewB("x") }
EOF
printf '// touched\n' >>"${R_NEG}/pkg/a/a_test.go"
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "add 2 #nosec while removing 1"
expect_block "git push RED: 1 removed #nosec cannot cancel 2 added #nosec" "${R_NEG}" "git push" "added-escape-hatches"

# Case 3: bare // #nosec on removed line cannot cancel bare // #nosec on different line -> FAIL
git -C "${R_NEG}" checkout -q -b feat/bare-nosec main
mkdir -p "${R_NEG}/pkg/b"
cat >"${R_NEG}/pkg/a/a.go" <<'EOF'
package a
import "time"
func OldA(p string) string {
	time.Sleep(time.Second)
	_ = p // #nosec G304 -- reason A
	return p //nolint:gosec // old nolint reason
}
EOF
cat >"${R_NEG}/pkg/b/b.go" <<'EOF'
package b
func NewB(q string) string {
	_ = q // #nosec
	return q
}
EOF
cat >"${R_NEG}/pkg/b/b_test.go" <<'EOF'
package b
import "testing"
func TestNewB(t *testing.T) { _ = NewB("x") }
EOF
printf '// touched\n' >>"${R_NEG}/pkg/a/a_test.go"
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "bare #nosec on different line"
expect_block "git push RED: bare // #nosec cannot cancel bare // #nosec on a different statement" "${R_NEG}" "git push" "added-escape-hatches"

# Case 4: different //nolint, t.Skip(, time.Sleep( -> FAIL each
git -C "${R_NEG}" checkout -q -b feat/diff-nolint main
cat >"${R_NEG}/pkg/a/a.go" <<'EOF'
package a
import "time"
func OldA(p string) string {
	time.Sleep(time.Second)
	_ = p // #nosec G304 -- reason A
	_ = p // #nosec
	return p //nolint:gosec // new unrelated nolint reason
}
EOF
printf '// touched\n' >>"${R_NEG}/pkg/a/a_test.go"
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "different nolint reason"
expect_block "git push RED: different //nolint reason is not carried" "${R_NEG}" "git push" "added-escape-hatches"

git -C "${R_NEG}" checkout -q -b feat/diff-skip main
cat >"${R_NEG}/pkg/a/a_test.go" <<'EOF'
package a
import "testing"
func TestOldA(t *testing.T) {
	t.Skip("brand new skip reason")
	_ = OldA("x")
}
EOF
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "different t.Skip call"
expect_block "git push RED: different t.Skip( call is not carried" "${R_NEG}" "git push" "added-escape-hatches"

git -C "${R_NEG}" checkout -q -b feat/diff-sleep main
cat >"${R_NEG}/pkg/a/a.go" <<'EOF'
package a
import "time"
func OldA(p string) string {
	time.Sleep(2 * time.Second)
	_ = p // #nosec G304 -- reason A
	_ = p // #nosec
	return p //nolint:gosec // old nolint reason
}
EOF
printf '// touched\n' >>"${R_NEG}/pkg/a/a_test.go"
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "different time.Sleep call"
expect_block "git push RED: different time.Sleep( call is not carried" "${R_NEG}" "git push" "added-escape-hatches"

# 19e. Deleted .go file with SQL CTE still triggers removed-sql-refs -> FAIL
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
expect_block "git push RED: deleted .go file CTE still caught by removed-sql-refs" "${R_DELSQL}" "git push" "removed-sql-refs"

# 19f. Waiver laundering: removed waived/commented t.Skip("x") cannot cancel added unwaived t.Skip("x") -> FAIL
R_LAUND="${WORK}/waiver-launder"
init_repo "${R_LAUND}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_LAUND}/pkg/w"
cat >"${R_LAUND}/pkg/w/w.go" <<'EOF'
package w
func Work() int { return 1 }
EOF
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

# 19g. Space-containing Go file path (git appends trailing tab to +++ b/... header) + mnemonicPrefix -> FAIL
R_SPACE="${WORK}/space-path-escape"
init_repo "${R_SPACE}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
git -C "${R_SPACE}" config diff.mnemonicPrefix true
mkdir -p "${R_SPACE}/sp ace"
cat >"${R_SPACE}/sp ace/a b.go" <<'EOF'
package spacepkg
func Run() int { return 1 }
EOF
cat >"${R_SPACE}/sp ace/a b_test.go" <<'EOF'
package spacepkg
import "testing"
func TestRun(t *testing.T) { _ = Run() }
EOF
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
expect_block "git push RED: #nosec G104 in space-containing path sp ace/a b.go is caught" "${R_SPACE}" "git push" "added-escape-hatches"

# 19h. Legitimate pkg.Ident <-> ident qualifier drop/add when moving into/out of package directory -> PASS
R_QUAL="${WORK}/qual-drop-escape"
init_repo "${R_QUAL}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_QUAL}/internal/nvd"
cat >"${R_QUAL}/caller.go" <<'EOF'
package main
import "example.com/m/internal/nvd"
func OpenCaller() int {
	return nvd.SeedOpenNoFollow // #nosec G304 -- operator-configured seed flag
}
EOF
printf 'package main\nimport "testing"\nfunc TestOpenCaller(t *testing.T) { _ = OpenCaller() }\n' >"${R_QUAL}/caller_test.go"
printf 'package nvd\nconst SeedOpenNoFollow = 1\n' >"${R_QUAL}/internal/nvd/seed.go"
printf 'package nvd\nimport "testing"\nfunc TestSeed(t *testing.T) { _ = SeedOpenNoFollow }\n' >"${R_QUAL}/internal/nvd/seed_test.go"
git -C "${R_QUAL}" add -A && git -C "${R_QUAL}" commit -q -m "seed pkg.Ident caller"
git -C "${R_QUAL}" checkout -q -b feat/move-into-nvd
printf 'package main\nfunc OpenCaller() int { return 1 }\n' >"${R_QUAL}/caller.go"
printf '// touched\n' >>"${R_QUAL}/caller_test.go"
cat >"${R_QUAL}/internal/nvd/seed.go" <<'EOF'
package nvd
const SeedOpenNoFollow = 1
func OpenSeed() int {
	return SeedOpenNoFollow // #nosec G304 -- operator-configured seed flag
}
EOF
printf '// touched\n' >>"${R_QUAL}/internal/nvd/seed_test.go"
git -C "${R_QUAL}" add -A && git -C "${R_QUAL}" commit -q -m "move nvd.SeedOpenNoFollow call into internal/nvd"
expect_allow "git push GREEN: moving nvd.SeedOpenNoFollow into internal/nvd drops qualifier on carried #nosec" "${R_QUAL}" "git push"

# Symmetric reverse: moving SeedOpenNoFollow out of internal/nvd into caller.go adds nvd. qualifier -> PASS
R_QUAL_REV="${WORK}/qual-add-escape"
init_repo "${R_QUAL_REV}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_QUAL_REV}/internal/nvd"
printf 'package main\nfunc OpenCaller() int { return 1 }\n' >"${R_QUAL_REV}/caller.go"
printf 'package main\nimport "testing"\nfunc TestOpenCaller(t *testing.T) { _ = OpenCaller() }\n' >"${R_QUAL_REV}/caller_test.go"
cat >"${R_QUAL_REV}/internal/nvd/seed.go" <<'EOF'
package nvd
const SeedOpenNoFollow = 1
func OpenSeed() int {
	return SeedOpenNoFollow // #nosec G304 -- operator-configured seed flag
}
EOF
printf 'package nvd\nimport "testing"\nfunc TestSeed(t *testing.T) { _ = OpenSeed() }\n' >"${R_QUAL_REV}/internal/nvd/seed_test.go"
git -C "${R_QUAL_REV}" add -A && git -C "${R_QUAL_REV}" commit -q -m "seed SeedOpenNoFollow inside internal/nvd"
git -C "${R_QUAL_REV}" checkout -q -b feat/move-out-of-nvd
cat >"${R_QUAL_REV}/caller.go" <<'EOF'
package main
import "example.com/m/internal/nvd"
func OpenCaller() int {
	return nvd.SeedOpenNoFollow // #nosec G304 -- operator-configured seed flag
}
EOF
printf '// touched\n' >>"${R_QUAL_REV}/caller_test.go"
printf 'package nvd\nconst SeedOpenNoFollow = 1\n' >"${R_QUAL_REV}/internal/nvd/seed.go"
printf 'package nvd\nimport "testing"\nfunc TestSeed(t *testing.T) { _ = SeedOpenNoFollow }\n' >"${R_QUAL_REV}/internal/nvd/seed_test.go"
git -C "${R_QUAL_REV}" add -A && git -C "${R_QUAL_REV}" commit -q -m "move SeedOpenNoFollow out of internal/nvd to nvd.SeedOpenNoFollow"
expect_allow "git push GREEN: moving SeedOpenNoFollow out of internal/nvd adds nvd. qualifier on carried #nosec" "${R_QUAL_REV}" "git push"
