package claim

import (
	"strings"
	"testing"
)

// normalizeQuery strips SQL line (--) and block (/* */) comments and
// replaces string literals (and quoted identifiers) with a ? placeholder,
// so lock keywords hiding in comments or literals cannot satisfy the shape
// assertion. It then collapses whitespace and case-folds for clause matching.
func normalizeQuery(q string) string {
	var b strings.Builder
	b.Grow(len(q))
	const (
		code = iota
		single
		double
		line
		block
	)
	state := code
	for i := 0; i < len(q); {
		c := q[i]
		switch state {
		case line:
			if c == '\n' {
				state = code
				b.WriteByte(' ')
			}
			i++
		case block:
			if c == '*' && i+1 < len(q) && q[i+1] == '/' {
				state = code
				i += 2
			} else {
				i++
			}
		case single:
			if c == '\'' {
				if i+1 < len(q) && q[i+1] == '\'' {
					i += 2 // escaped '' stays inside the literal
				} else {
					state = code
					i++
				}
			} else {
				i++
			}
		case double:
			if c == '"' {
				state = code
			}
			i++
		default: // code
			switch {
			case c == '-' && i+1 < len(q) && q[i+1] == '-':
				state = line
				i += 2
			case c == '/' && i+1 < len(q) && q[i+1] == '*':
				state = block
				i += 2
			case c == '\'':
				state = single
				b.WriteString(" ? ")
				i++
			case c == '"':
				state = double
				b.WriteString(" ? ")
				i++
			case c == '=' || c == ',' || c == ';':
				b.WriteByte(' ')
				b.WriteByte(c)
				b.WriteByte(' ')
				i++
			default:
				b.WriteByte(c)
				i++
			}
		}
	}
	return strings.ToUpper(strings.Join(strings.Fields(b.String()), " "))
}

// TestClaimSkipsLockedRows requires the claim query to carry the lock clause
// as structure, not substring: SELECT ... FROM fact_work_items ... with the
// pending predicate ordered before a trailing FOR UPDATE SKIP LOCKED. A
// comment or string literal mentioning the clause, SKIP LOCKED without
// FOR UPDATE, FOR UPDATE NOWAIT, or a lock clause followed by more clauses
// all stay RED.
func TestClaimSkipsLockedRows(t *testing.T) {
	q := ClaimQuery()
	n := normalizeQuery(q)
	trimmed := strings.TrimSpace(strings.TrimSuffix(strings.TrimSpace(n), ";"))
	if !strings.HasPrefix(trimmed, "SELECT ") {
		t.Fatalf("claim must be a SELECT query, got: %s", q)
	}
	from := strings.Index(trimmed, "FROM FACT_WORK_ITEMS")
	if from < 0 {
		t.Fatalf("claim must select FROM fact_work_items, got: %s", q)
	}
	pred := strings.Index(trimmed, "STATUS = ?")
	if pred < 0 {
		t.Fatalf("claim must keep the pending status predicate, got: %s", q)
	}
	const lock = "FOR UPDATE SKIP LOCKED"
	at := strings.LastIndex(trimmed, lock)
	if at < 0 {
		t.Fatalf("claim must use FOR UPDATE SKIP LOCKED, got: %s", q)
	}
	if at < from || at < pred {
		t.Fatalf("claim must apply FOR UPDATE SKIP LOCKED after FROM and the status predicate, got: %s", q)
	}
	if at+len(lock) != len(trimmed) {
		t.Fatalf("FOR UPDATE SKIP LOCKED must be the trailing lock clause, got: %s", q)
	}
}
