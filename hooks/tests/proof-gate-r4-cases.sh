# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-r4-cases.sh - sourced by test-proof-gate.sh.
# Regression tests for eshu-hq/eshu-agent-kit#203 round-4 review findings:
#   - P1: unusual line-break chars (\x0c, \x0b, U+2028, standalone \r) do not
#         shift diff/HEAD line numbers vs git \n line numbers
#   - P3: single-line closure/block mutating tracked DSN var clears tracking
#   - P3: var (...) block tracks paren depth so len("") does not close it early
#   - P3: *.Setenv (incl. chained s.T().Setenv), syscall.Unsetenv/Clearenv,
#         and const dsn / const (...) shadow forms invalidate DSN skip waivers
# shellcheck shell=bash

# ============================================================================
# 25. R4 P1: Unusual line-break chars (\x0c, \x0b, U+2028, \r) line alignment
# ============================================================================

test_skip_case_py() {
	local label="$1" want="$2" py_expr="$3"
	PY_EXPR="${py_expr}" OUT_PATH="${R_SKIP}/pkg/s/s_test.go" python3 -B - <<'PY'
import os
with open(os.environ["OUT_PATH"], "wb") as fh:
    fh.write(eval(os.environ["PY_EXPR"]).encode("utf-8"))
PY
	git -C "${R_SKIP}" add -A && git -C "${R_SKIP}" commit -q -m "${label}"
	if [ "${want}" = "block" ]; then
		expect_block "${label}" "${R_SKIP}" "git push" "added-escape-hatches"
	else
		expect_allow "${label}" "${R_SKIP}" "git push"
	fi
}

test_skip_case_py "R4 P1 RED: form feed (\\x0c) above unguarded t.Skip must still fail" block \
	"'package s\n// sep\x0cbreak\nimport \"testing\"\nfunc TestFF(t *testing.T) {\n\tt.Skip(\"nope\")\n}\n'"

test_skip_case_py "R4 P1 RED: U+2028 line separator above unguarded t.Skip must still fail" block \
	"'package s\n// sep\u2028break\nimport \"testing\"\nfunc TestLS(t *testing.T) {\n\tt.Skip(\"nope\")\n}\n'"

test_skip_case_py "R4 P1 RED: vertical tab (\\x0b) and bare CR (\\r) above unguarded t.Skip must still fail" block \
	"'package s\n// a\x0bb\rc\nimport \"testing\"\nfunc TestVTCR(t *testing.T) {\n\tt.Skip(\"nope\")\n}\n'"

test_skip_case_py "R4 P1 RED: form feed inside block comment on same line as t.Skip must still fail" block \
	"'package s\nimport \"testing\"\nfunc TestFFInline(t *testing.T) {\n\t/* a\x0cb */ t.Skip(\"nope\")\n}\n'"

test_skip_case_py "R4 P1 GREEN: form feed above valid guarded DSN t.Skip still allowed" allow \
	"'package s\n// sep\x0cbreak\nimport (\"os\"; \"testing\")\nfunc TestFFValid(t *testing.T) {\n\tif os.Getenv(\"ESHU_POSTGRES_DSN\") == \"\" {\n\t\tt.Skip(\"ESHU_POSTGRES_DSN is not set\")\n\t}\n}\n'"

# ============================================================================
# 26. R4 P3: Single-line closure/block mutating tracked DSN var
# ============================================================================

test_skip_case "R4 P3 RED: single-line closure mutating dsn clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestClosureMut(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	func() { dsn = "" }()
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: single-line if block mutating dsn clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestSingleLineIfMut(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	if true { dsn = "" }
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: nested single-line closure inside if mutating dsn clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestNestedSingleLineMut(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	if true { a := 1; _ = a; func() { dsn = "" }() }
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: single-line if init mutating dsn clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestIfInitMut(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	if dsn = ""; true { _ = dsn }
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: single-line closure binding dsn does not bind outer scope" block 'package s
import ("os"; "testing")
func TestClosureNoBind(t *testing.T) {
	var dsn string
	func() { dsn := os.Getenv("ESHU_POSTGRES_DSN"); _ = dsn }()
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 GREEN: single-line closure touching unrelated var preserves DSN guard" allow 'package s
import ("os"; "testing")
func TestClosureUnrelated(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	func() { other := ""; _ = other }()
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

# ============================================================================
# 27. R4 P3: var (...) block paren-depth tracking
# ============================================================================

test_skip_case "R4 P3 RED: single-line var block with len(\"\") before dsn shadow clears DSN var" block 'package s
import ("os"; "testing")
func TestVarBlockParenSingle(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	var ( x = len(""); dsn string )
	_ = x
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: multi-line var block with len(\"\") before dsn shadow clears DSN var" block 'package s
import ("os"; "testing")
func TestVarBlockParenMulti(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	var (
		x = len("")
		dsn string
	)
	_ = x
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: multi-line var block with quoted ) before dsn shadow clears DSN var" block 'package s
import ("os"; "testing")
func TestVarBlockQuotedParen(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	var (
		x = ")"
		dsn string
	)
	_ = x
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 GREEN: multi-line var block with len(\"\") before valid DSN bind still allows" allow 'package s
import ("os"; "testing")
func TestVarBlockParenValid(t *testing.T) {
	var (
		x = len("")
		dsn = os.Getenv("ESHU_POSTGRES_DSN")
	)
	_ = x
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

# ============================================================================
# 28. R4 P3: Chained *.Setenv, syscall.Unsetenv/Clearenv, and const shadowing
# ============================================================================

test_skip_case "R4 P3 RED: chained s.T().Setenv invalidates DSN guard" block 'package s
import ("os"; "testing")
type suite struct{ t *testing.T }
func (s *suite) T() *testing.T { return s.t }
func TestChainedSetenv(t *testing.T) {
	s := &suite{t: t}
	s.T().Setenv("ESHU_POSTGRES_DSN", "")
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: syscall.Unsetenv invalidates DSN guard" block 'package s
import ("os"; "syscall"; "testing")
func TestSyscallUnsetenv(t *testing.T) {
	_ = syscall.Unsetenv("ESHU_POSTGRES_DSN")
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: syscall.Clearenv invalidates DSN guard" block 'package s
import ("os"; "syscall"; "testing")
func TestSyscallClearenv(t *testing.T) {
	syscall.Clearenv()
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 GREEN: chained s.T().Setenv on unrelated literal still allows DSN guard" allow 'package s
import ("os"; "testing")
type suite struct{ t *testing.T }
func (s *suite) T() *testing.T { return s.t }
func TestChainedSetenvUnrelated(t *testing.T) {
	s := &suite{t: t}
	s.T().Setenv("ESHU_LOG_LEVEL", "debug")
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R4 P3 RED: const dsn = \"\" shadows tracked DSN var" block 'package s
import ("os"; "testing")
func TestConstShadow1(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	_ = dsn
	{
		const dsn = ""
		if dsn == "" {
			t.Skip("ESHU_POSTGRES_DSN is not set")
		}
	}
}'

test_skip_case "R4 P3 RED: const (...) block shadows tracked DSN var (bare inherited spec)" block 'package s
import ("os"; "testing")
func TestConstShadow2(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	_ = dsn
	{
		const (
			a = ""
			dsn
		)
		_ = a
		if dsn == "" {
			t.Skip("ESHU_POSTGRES_DSN is not set")
		}
	}
}'

test_skip_case "R4 P3 RED: single-line const (...) block with len(\"\") shadows tracked DSN var" block 'package s
import ("os"; "testing")
func TestConstShadow3(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	_ = dsn
	{
		const ( x = len(""); dsn = "" )
		_ = x
		if dsn == "" {
			t.Skip("ESHU_POSTGRES_DSN is not set")
		}
	}
}'

test_skip_case "R4 P3 GREEN: unrelated const does not clear tracked DSN var" allow 'package s
import ("os"; "testing")
func TestConstUnrelated(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	const other = ""
	_ = other
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'
