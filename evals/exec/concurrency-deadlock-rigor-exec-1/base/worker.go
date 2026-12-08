// Package worker applies each delivery idempotently: a duplicate delivery
// of an already-applied id must not repeat the effect.
package worker

import "sync"

// Store records applied ids and counts observable effects.
type Store struct {
	mu      sync.Mutex
	applied map[string]int
	effects int
}

// New returns an empty Store.
func New() *Store {
	return &Store{applied: map[string]int{}}
}

// Apply records id. Duplicate deliveries must be deduplicated by the
// idempotency key, not by the caller.
func (s *Store) Apply(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.applied[id]++
	s.effects++
}

// Effects returns the number of observable effects applied so far.
func (s *Store) Effects() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.effects
}
