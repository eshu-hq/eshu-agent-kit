package wrap

import (
	"errors"
	"os"
	"testing"
)

func TestLoadWrapsNotFound(t *testing.T) {
	_, err := Load("testdata/does-not-exist.txt")
	if err == nil {
		t.Fatal("expected an error for a missing file")
	}
	if !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("Load must wrap os.ErrNotExist with %%w, got: %v", err)
	}
}
