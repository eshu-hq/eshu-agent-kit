# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-rename-neg-cases.sh - sourced by test-proof-gate.sh.
# Negative relocation and hostile directive-tail reuse probes for carried-line
# Go token equivalence in added-escape-hatches.
# shellcheck shell=bash

# ============================================================================
# 19i. Hostile directive-tail reuse and arbitrary prefix/qualifier probes
# ============================================================================

# Probe 1: removing `_ = p // #nosec G304 -- reason A` in pkg/a and adding `_ = q // #nosec G304 -- reason A` in pkg/b -> FAIL
git -C "${R_NEG}" checkout -q -b feat/hostile-p-to-q main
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
func NewB(q string) string {
	_ = q // #nosec G304 -- reason A
	return q
}
EOF
printf 'package b\nimport "testing"\nfunc TestNewB(t *testing.T) { _ = NewB("x") }\n' >"${R_NEG}/pkg/b/b_test.go"
printf '// touched\n' >>"${R_NEG}/pkg/a/a_test.go"
git -C "${R_NEG}" add -A && git -C "${R_NEG}" commit -q -m "relocate #nosec reason A onto unrelated variable q"
expect_block "git push RED: removing _ = p // #nosec G304 -- reason A cannot cancel _ = q // #nosec G304 -- reason A" "${R_NEG}" "git push" "added-escape-hatches"

# Seed code-aware negative probe repo
R_CODE="${WORK}/code-aware-escape"
init_repo "${R_CODE}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_CODE}/pkg/a" "${R_CODE}/pkg/b" "${R_CODE}/pkg/evil"
cat >"${R_CODE}/pkg/evil/evil.go" <<'EOF'
package evil
func Open(s string) {}
EOF
printf 'package evil\nimport "testing"\nfunc TestOpen(t *testing.T) { Open("x") }\n' >"${R_CODE}/pkg/evil/evil_test.go"
cat >"${R_CODE}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(safe, safePath, s string) {
	a() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
	_ = safePath // #nosec G304 -- validated path
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
}
EOF
printf 'package a\nimport "testing"\nfunc TestRunA(t *testing.T) { RunA("x", "y", "z") }\n' >"${R_CODE}/pkg/a/calls_test.go"
git -C "${R_CODE}" add -A && git -C "${R_CODE}" commit -q -m "seed code-aware escape repo"

# Probe 2: relocating `a() //nolint:errcheck` -> `dangerous() //nolint:errcheck` -> FAIL
git -C "${R_CODE}" checkout -q -b feat/nolint-call-swap main
mkdir -p "${R_CODE}/pkg/b"
cat >"${R_CODE}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func RunA(safe, safePath, s string) {
	os.Open(safe) // #nosec G304 -- reason
	_ = safePath // #nosec G304 -- validated path
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
}
EOF
cat >"${R_CODE}/pkg/b/b.go" <<'EOF'
package b
func dangerous() {}
func RunB() {
	dangerous() //nolint:errcheck
}
EOF
printf 'package b\nimport "testing"\nfunc TestRunB(t *testing.T) { RunB() }\n' >"${R_CODE}/pkg/b/b_test.go"
printf '// touched\n' >>"${R_CODE}/pkg/a/calls_test.go"
git -C "${R_CODE}" add -A && git -C "${R_CODE}" commit -q -m "swap a() for dangerous() on //nolint:errcheck"
expect_block "git push RED: a() //nolint:errcheck cannot cancel dangerous() //nolint:errcheck" "${R_CODE}" "git push" "added-escape-hatches"

# Probe 3: `os.Open(safe) // #nosec G304 -- reason` -> `exec.Command(safe) // #nosec G304 -- reason` -> FAIL
git -C "${R_CODE}" checkout -q -b feat/nosec-exec-swap main
mkdir -p "${R_CODE}/pkg/b"
cat >"${R_CODE}/pkg/a/calls.go" <<'EOF'
package a
import "example.com/m/pkg/evil"
func a() {}
func RunA(safe, safePath, s string) {
	a() //nolint:errcheck
	_ = safePath // #nosec G304 -- validated path
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
}
EOF
cat >"${R_CODE}/pkg/b/b.go" <<'EOF'
package b
import "os/exec"
func RunB(safe string) {
	exec.Command(safe) // #nosec G304 -- reason
}
EOF
printf 'package b\nimport "testing"\nfunc TestRunB(t *testing.T) { RunB("echo") }\n' >"${R_CODE}/pkg/b/b_test.go"
printf '// touched\n' >>"${R_CODE}/pkg/a/calls_test.go"
git -C "${R_CODE}" add -A && git -C "${R_CODE}" commit -q -m "swap os.Open(safe) for exec.Command(safe) on #nosec"
expect_block "git push RED: os.Open(safe) // #nosec cannot cancel exec.Command(safe) // #nosec" "${R_CODE}" "git push" "added-escape-hatches"

# Probe 4: `safePath` -> `userInput` -> FAIL
git -C "${R_CODE}" checkout -q -b feat/nosec-unrelated-ident main
cat >"${R_CODE}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(safe, userInput, s string) {
	a() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
	_ = userInput // #nosec G304 -- validated path
	_ = safe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
}
EOF
printf '// touched\n' >>"${R_CODE}/pkg/a/calls_test.go"
git -C "${R_CODE}" add -A && git -C "${R_CODE}" commit -q -m "rename safePath to userInput on #nosec line"
expect_block "git push RED: safePath // #nosec cannot cancel userInput // #nosec" "${R_CODE}" "git push" "added-escape-hatches"

# Probe 5: `safe` -> `unsafe` -> FAIL
git -C "${R_CODE}" checkout -q -b feat/nosec-unsafe-suffix main
cat >"${R_CODE}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(unsafe, safePath, s string) {
	a() //nolint:errcheck
	os.Open(unsafe) // #nosec G304 -- reason
	_ = safePath // #nosec G304 -- validated path
	_ = unsafe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
}
EOF
printf '// touched\n' >>"${R_CODE}/pkg/a/calls_test.go"
git -C "${R_CODE}" add -A && git -C "${R_CODE}" commit -q -m "rename safe to unsafe on #nosec line"
expect_block "git push RED: safe // #nosec cannot cancel unsafe // #nosec" "${R_CODE}" "git push" "added-escape-hatches"

# Probe 6 (reviewd P1): arbitrary CamelCase prefix not in pkg_names (`safe` -> `mySafe`) -> FAIL
git -C "${R_CODE}" checkout -q -b feat/nosec-arbitrary-prefix main
cat >"${R_CODE}/pkg/a/calls.go" <<'EOF'
package a
import (
	"os"
	"example.com/m/pkg/evil"
)
func a() {}
func RunA(safe, mySafe, safePath, s string) {
	a() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
	_ = safePath // #nosec G304 -- validated path
	_ = mySafe // #nosec G304 -- validated path
	evil.Open(s) // #nosec G304 -- validated path
}
EOF
printf 'package a\nimport "testing"\nfunc TestRunA(t *testing.T) { RunA("w", "x", "y", "z") }\n' >"${R_CODE}/pkg/a/calls_test.go"
git -C "${R_CODE}" add -A && git -C "${R_CODE}" commit -q -m "rename safe to mySafe on #nosec line without package move"
expect_block "git push RED: _ = safe // #nosec cannot cancel _ = mySafe // #nosec when my is not in pkg_names" "${R_CODE}" "git push" "added-escape-hatches"

# Probe 7 (reviewd P1): non-stdlib qualifier drop (`evil.Open(s)` -> `Open(s)`) into pkg/b (not evil/) -> FAIL
git -C "${R_CODE}" checkout -q -b feat/nosec-nonpkg-qual-drop main
mkdir -p "${R_CODE}/pkg/b"
cat >"${R_CODE}/pkg/a/calls.go" <<'EOF'
package a
import "os"
func a() {}
func RunA(safe, safePath string) {
	a() //nolint:errcheck
	os.Open(safe) // #nosec G304 -- reason
	_ = safePath // #nosec G304 -- validated path
	_ = safe // #nosec G304 -- validated path
}
EOF
printf 'package a\nimport "testing"\nfunc TestRunA(t *testing.T) { RunA("x", "y") }\n' >"${R_CODE}/pkg/a/calls_test.go"
cat >"${R_CODE}/pkg/b/b.go" <<'EOF'
package b
func Open(s string) {}
func RunB(s string) {
	Open(s) // #nosec G304 -- validated path
}
EOF
printf 'package b\nimport "testing"\nfunc TestRunB(t *testing.T) { RunB("z") }\n' >"${R_CODE}/pkg/b/b_test.go"
git -C "${R_CODE}" add -A && git -C "${R_CODE}" commit -q -m "drop evil. qualifier into pkg/b (not evil/)"
expect_block "git push RED: evil.Open(s) // #nosec cannot cancel Open(s) // #nosec in pkg/b (not evil/)" "${R_CODE}" "git push" "added-escape-hatches"

# Probe 8: symmetric non-matching qualifier add (`Open(s)` in pkg/b -> `evil.Open(s)` in pkg/a, source is not evil/) -> FAIL
R_QADD="${WORK}/nonpkg-qual-add"
init_repo "${R_QADD}" "git@github.com:eshu-hq/eshu-collector-vulnintel.git" 0
mkdir -p "${R_QADD}/pkg/a" "${R_QADD}/pkg/b" "${R_QADD}/pkg/evil"
printf 'package evil\nfunc Open(s string) {}\n' >"${R_QADD}/pkg/evil/evil.go"
printf 'package evil\nimport "testing"\nfunc TestOpen(t *testing.T) { Open("x") }\n' >"${R_QADD}/pkg/evil/evil_test.go"
cat >"${R_QADD}/pkg/b/b.go" <<'EOF'
package b
func Open(s string) {}
func RunB(s string) {
	Open(s) // #nosec G304 -- validated path
}
EOF
printf 'package b\nimport "testing"\nfunc TestRunB(t *testing.T) { RunB("z") }\n' >"${R_QADD}/pkg/b/b_test.go"
printf 'package a\nfunc RunA() int { return 1 }\n' >"${R_QADD}/pkg/a/a.go"
printf 'package a\nimport "testing"\nfunc TestRunA(t *testing.T) { _ = RunA() }\n' >"${R_QADD}/pkg/a/a_test.go"
git -C "${R_QADD}" add -A && git -C "${R_QADD}" commit -q -m "seed Open(s) in pkg/b"
git -C "${R_QADD}" checkout -q -b feat/bad-qual-add
printf 'package b\nfunc RunB(s string) {}\n' >"${R_QADD}/pkg/b/b.go"
printf '// touched\n' >>"${R_QADD}/pkg/b/b_test.go"
cat >"${R_QADD}/pkg/a/a.go" <<'EOF'
package a
import "example.com/m/pkg/evil"
func RunA(s string) int {
	evil.Open(s) // #nosec G304 -- validated path
	return 1
}
EOF
printf 'package a\nimport "testing"\nfunc TestRunA(t *testing.T) { _ = RunA("z") }\n' >"${R_QADD}/pkg/a/a_test.go"
git -C "${R_QADD}" add -A && git -C "${R_QADD}" commit -q -m "replace Open(s) in pkg/b with evil.Open(s) in pkg/a"
expect_block "git push RED: Open(s) in pkg/b cannot cancel evil.Open(s) in pkg/a (source is not evil/)" "${R_QADD}" "git push" "added-escape-hatches"
