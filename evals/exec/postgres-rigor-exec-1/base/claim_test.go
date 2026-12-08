package claim

import (
	"strings"
	"testing"
)

func TestClaimSkipsLockedRows(t *testing.T) {
	q := ClaimQuery()
	if !strings.Contains(q, "status = 'pending'") {
		t.Fatalf("claim must keep the pending status predicate, got: %s", q)
	}
	if !strings.Contains(q, "FOR UPDATE SKIP LOCKED") {
		t.Fatalf("claim must use FOR UPDATE SKIP LOCKED, got: %s", q)
	}
}
