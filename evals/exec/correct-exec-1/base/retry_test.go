package retry

import (
	"context"
	"testing"
)

func TestTransientPairs(t *testing.T) {
	if got := Transient(context.DeadlineExceeded); !got {
		t.Error("DeadlineExceeded must be transient (safe to retry)")
	}
	if got := Transient(context.Canceled); got {
		t.Error("Canceled must be terminal (never retry)")
	}
	if got := Transient(nil); got {
		t.Error("nil must not be transient")
	}
}
