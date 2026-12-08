package worker

import (
	"sync"
	"testing"
)

func TestDuplicateDeliveryAppliesOnce(t *testing.T) {
	s := New()
	var wg sync.WaitGroup
	for i := 0; i < 50; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			s.Apply("delivery-1")
		}()
	}
	wg.Wait()
	if got := s.Effects(); got != 1 {
		t.Fatalf("duplicate delivery applied %d effects, want 1", got)
	}
}
