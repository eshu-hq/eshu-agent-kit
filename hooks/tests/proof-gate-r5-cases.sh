# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-r5-cases.sh - sourced by test-proof-gate.sh.
# Regression tests for eshu-hq/eshu-agent-kit#203 round-5 review findings:
#   - P3: preflight_reviewd_parity.py raw-bytes git decoding and LF-only
#         splitting for check_removed_sql_refs (\u2028, \x0c, bare \r)
#   - P3: gofmt-valid DSN mutations: `} else if dsn = ""; true {` and
#         `case dsn = <-ch:` in multi-line select
#   - P3: quote/bracket-aware case clause colon scan (`case ":":`, `case y[1:2]:`),
#         multi-line switch inline `case true: dsn = ""`, and Go labels `L: dsn = ""`
# shellcheck shell=bash

# ============================================================================
# 29. R5 P3-1: preflight_reviewd_parity.py LF-only split & raw-bytes git decode
# ============================================================================

R_R5_SQL="${WORK}/r5-sql-lf"
init_repo "${R_R5_SQL}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_R5_SQL}/pkg/q"
cat >"${R_R5_SQL}/pkg/q/q.go" <<'EOF'
package q
const q = `WITH old_cte AS (SELECT 1) SELECT * FROM old_cte`
EOF
R5_DIR="${R_R5_SQL}" python3 -B - <<'PY'
import os
d = os.path.join(os.environ["R5_DIR"], "pkg", "q")
cases = {
    "u2028_test.go": 'package q\nfunc f1() string { return "a\u2028 old_cte" }\n',
    "ff_test.go": 'package q\nfunc f2() string { return "b\x0c old_cte" }\n',
    "cr_test.go": 'package q\nfunc f3() string { return "c\r old_cte" }\n',
}
for name, body in cases.items():
    with open(os.path.join(d, name), "wb") as fh:
        fh.write(body.encode("utf-8"))
PY
git -C "${R_R5_SQL}" add -A && git -C "${R_R5_SQL}" commit -q -m "seed r5 sql cte"
git -C "${R_R5_SQL}" checkout -q -b feat/r5-sql
cat >"${R_R5_SQL}/pkg/q/q.go" <<'EOF'
package q
const q = `WITH new_cte AS (SELECT 1) SELECT * FROM new_cte`
EOF
git -C "${R_R5_SQL}" add -A && git -C "${R_R5_SQL}" commit -q -m "remove old_cte"

for r5_target in u2028_test.go ff_test.go cr_test.go; do
	if KIT_DIR="${KIT}" R5_DIR="${R_R5_SQL}" R5_TARGET="${r5_target}" python3 -B - <<'PY'; then
import os, sys
sys.path.insert(0, os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts"))
import preflight_reviewd_parity as parity
name, status, detail, full = parity.check_removed_sql_refs(os.environ["R5_DIR"], "main")
assert status == "FAIL", (status, detail, full)
assert os.environ["R5_TARGET"] in full, (os.environ["R5_TARGET"], full)
PY
		ok "R5 P3-1 RED: check_removed_sql_refs catches removed CTE after unusual break in ${r5_target}"
	else
		no "R5 P3-1 RED: check_removed_sql_refs missed ${r5_target}"
	fi
done

R_R5_SQL_OK="${WORK}/r5-sql-lf-ok"
init_repo "${R_R5_SQL_OK}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_R5_SQL_OK}/pkg/q"
cat >"${R_R5_SQL_OK}/pkg/q/q.go" <<'EOF'
package q
const q = `WITH old_cte AS (SELECT 1) SELECT * FROM old_cte`
EOF
R5_DIR="${R_R5_SQL_OK}" python3 -B - <<'PY'
import os
p = os.path.join(os.environ["R5_DIR"], "pkg", "q", "clean_test.go")
with open(p, "wb") as fh:
    fh.write('package q\nfunc ok() string { return "a\u2028 b\x0c c\r new_cte" }\n'.encode("utf-8"))
PY
git -C "${R_R5_SQL_OK}" add -A && git -C "${R_R5_SQL_OK}" commit -q -m "seed clean r5 sql"
git -C "${R_R5_SQL_OK}" checkout -q -b feat/r5-sql-ok
cat >"${R_R5_SQL_OK}/pkg/q/q.go" <<'EOF'
package q
const q = `WITH new_cte AS (SELECT 1) SELECT * FROM new_cte`
EOF
git -C "${R_R5_SQL_OK}" add -A && git -C "${R_R5_SQL_OK}" commit -q -m "remove old_cte cleanly"

if KIT_DIR="${KIT}" R5_DIR="${R_R5_SQL_OK}" python3 -B - <<'PY'; then
import os, sys
sys.path.insert(0, os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts"))
import preflight_reviewd_parity as parity
name, status, detail, full = parity.check_removed_sql_refs(os.environ["R5_DIR"], "main")
assert status == "PASS", (status, detail, full)
PY
	ok "R5 P3-1 GREEN: check_removed_sql_refs passes when unusual-break test references only new_cte"
else
	no "R5 P3-1 GREEN: check_removed_sql_refs false positive on clean test"
fi

# ============================================================================
# 30. R5 P3-2: gofmt-valid DSN mutations (} else if and select case recv)
# ============================================================================

test_skip_case "R5 P3-2 RED: '} else if dsn = \"\"; true {' clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestElseIfInitMut(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	if false {
		_ = dsn
	} else if dsn = ""; true {
		_ = dsn
	}
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R5 P3-2 RED: 'case dsn = <-ch:' in multi-line select clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestSelectCaseRecvMut(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	ch := make(chan string, 1)
	ch <- ""
	select {
	case dsn = <-ch:
		_ = dsn
	default:
	}
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R5 P3-2 RED: 'case dsn := <-ch:' inside select clears shadowed DSN var" block 'package s
import ("os"; "testing")
func TestSelectCaseShortDecl(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	_ = dsn
	ch := make(chan string, 1)
	ch <- ""
	select {
	case dsn := <-ch:
		if dsn == "" {
			t.Skip("ESHU_POSTGRES_DSN is not set")
		}
	}
}'

test_skip_case "R5 P3-2 GREEN: '} else if' and select case touching unrelated var preserve DSN guard" allow 'package s
import ("os"; "testing")
func TestElseIfAndSelectUnrelated(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	other := "ok"
	ch := make(chan string, 1)
	if false {
		_ = other
	} else if other = ""; true {
		_ = other
	}
	select {
	case other = <-ch:
		_ = other
	default:
	}
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

# ============================================================================
# 31. R5 P3-3: one-line case colons, multi-line switch inline case, and labels
# ============================================================================

test_skip_case "R5 P3-3 RED: one-line switch case with quoted colon clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestSwitchQuotedColon(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	x := ":"
	switch x { case ":": dsn = "" }
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R5 P3-3 RED: one-line switch case with slice colon clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestSwitchSliceColon(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	y := "abc"
	switch y[1:2] { case y[1:2]: dsn = "" }
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R5 P3-3 RED: multi-line switch inline 'case true: dsn = \"\"' clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestMultiLineSwitchInlineCase(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	switch {
	case true: dsn = ""
	}
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R5 P3-3 RED: Go statement label 'L: dsn = \"\"' clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestLabelAssignMut(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
L: dsn = ""
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R5 P3-3 GREEN: struct field literal, ':=' bind, quoted case, and label on unrelated var preserve DSN guard" allow 'package s
import ("os"; "testing")
func TestLabelCaseStructGreen(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	other := "a"
	cfg := struct{ dsn string }{
		dsn: "literal-field",
	}
	_ = cfg
	switch ":" { case ":": other = "" }
L: other = ""
	_ = other
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

# PR #216: multiline wrapped Contains, split FROM list, leading /* */, ONLY/LATERAL/USING,
# quoted CTE extraction, comment-mention retention, SQL/Go comments, and case-sensitive pin.
repo_ml="${WORK}/repo-short-cte-multiline"
init_repo "${repo_ml}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${repo_ml}/pkg/q"
cat >"${repo_ml}/pkg/q/q.go" <<'GO'
package q
const leaseQuery = `WITH "hb" AS (SELECT 1), "leased" AS (SELECT 2) SELECT * FROM hb, leased`
GO
cat >"${repo_ml}/pkg/q/edge_test.go" <<'GO'
package q
import ("fmt"; "testing")
func TestEdge(t *testing.T) {
  _ = `SELECT 1 -- FROM leased`
  _ = "SELECT 1 /* FROM leased */"
  _ = `SELECT * FROM HB`
  leased := "ok" // previously FROM leased
  _ = fmt.Sprintf("SELECT * FROM other", leased)
  _ = `SELECT * FROM other`
  _ = "foo, leased"
  require.Contains(t, "other", "other")
  _ = fmt.Sprintf("%s, %q", leased, "leased")
}
GO
git -C "${repo_ml}" add pkg/q/q.go pkg/q/edge_test.go
git -C "${repo_ml}" commit -q -m "seed quoted CTEs and green edge cases"
git -C "${repo_ml}" update-ref refs/remotes/origin/main HEAD
git -C "${repo_ml}" checkout -q -b feat/ml-green
cat >"${repo_ml}/pkg/q/q.go" <<'GO'
package q
// leased and hb were retired
const leaseQuery = `SELECT subhb AS x`
GO
printf 'package q\nimport "testing"\nfunc TestQ(t *testing.T) {}\n' >"${repo_ml}/pkg/q/q_test.go"
git -C "${repo_ml}" add pkg/q/q.go pkg/q/q_test.go
git -C "${repo_ml}" commit -q -m "retire quoted CTEs with comment mentioning them"
expect_allow "PR216 GREEN: SQL/Go comments, cross-statement neighbors, fmt.Sprintf, and uppercase HB do not false-positive" "${repo_ml}" "git push"
for pair in \
	$'wrapped-contains|require.Contains(\n  t, leaseQuery,\n  "leased",\n)' \
	$'split-from|_ = `SELECT *\n  FROM hb, -- split list\n    leased`' \
	$'lead-block|/* check */ _ = `SELECT * FROM hb`' \
	$'from-only|_ = `SELECT * FROM ONLY leased`' \
	$'update-only|_ = `UPDATE ONLY leased SET x = 1`' \
	$'join-lateral|_ = `SELECT * FROM t JOIN LATERAL hb ON true`' \
	$'using-cte|_ = `DELETE FROM t USING leased`' \
	$'concat-from|_ = "SELECT * FROM " + "leased"'; do
	label="${pair%%|*}"
	body="${pair#*|}"
	git -C "${repo_ml}" checkout -q main
	printf 'package q\nimport "testing"\nfunc TestEdge(t *testing.T) {\n%s\n}\n' "${body}" >"${repo_ml}/pkg/q/edge_test.go"
	git -C "${repo_ml}" add pkg/q/edge_test.go
	git -C "${repo_ml}" commit -q -m "seed ${label}"
	git -C "${repo_ml}" update-ref refs/remotes/origin/main HEAD
	git -C "${repo_ml}" checkout -q -B "feat/ml-${label}" main
	printf 'package q\n// leased and hb retired\n/*\nconst oldQ = `WITH leased AS (SELECT 1)`\n*/\nconst leaseQuery = `SELECT subhb AS x` // keep hb as backup\n' >"${repo_ml}/pkg/q/q.go"
	printf 'package q\nimport "testing"\nfunc TestQ(t *testing.T) {}\n' >"${repo_ml}/pkg/q/q_test.go"
	git -C "${repo_ml}" add pkg/q/q.go pkg/q/q_test.go
	git -C "${repo_ml}" commit -q -m "retire for ${label}"
	expect_block "PR216 RED: single-word CTE blocks on ${label} (with quoted CTE + comment)" "${repo_ml}" "git push" "removed-sql-refs"
done
if python3 -B -c "import sys; sys.path.insert(0, '${KIT}/skills/eshu/executor-preflight/scripts'); import proof_gate_equiv as m; assert m.match_removed_cte_hit('/x', 'p', 'bad', 'leased', '    \"leased\",', {}, lambda r, p: 'x') is False"; then
	ok "PR216 GREEN: non-numeric lineno returns False without ValueError"
else
	no "PR216 GREEN: non-numeric lineno returns False without ValueError"
fi
