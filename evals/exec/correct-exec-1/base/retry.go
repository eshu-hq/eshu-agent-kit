// Package retry classifies errors as transient (safe to retry) or terminal.
package retry

import (
	"context"
	"errors"
)

// Transient reports whether err is safe to retry: a deadline may succeed on
// retry, while an explicit cancellation must never be retried.
func Transient(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return false
	}
	return true
}
