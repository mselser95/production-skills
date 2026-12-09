package resilience

import (
	"container/heap"
	"errors"
	"sync"
	"time"
)

var (
	ErrKeyReuse  = errors.New("resilience: idempotency key reused with a different request")
	ErrKeyInUse  = errors.New("resilience: a request with this idempotency key is still running")
	ErrStoreFull = errors.New("resilience: idempotency store is full of live keys")
)

// NewKey mints the key for ONE logical operation. rand16 supplies 16 random bytes (crypto/rand in production, a fixed source in tests).
func NewKey(rand16 func() [16]byte) string {
	b := rand16()
	const hex = "0123456789abcdef"
	out := make([]byte, 32)
	for i, v := range b {
		out[2*i], out[2*i+1] = hex[v>>4], hex[v&15]
	}
	return string(out)
}

type idemEntry struct {
	fp   string
	done bool
	val  any
	err  error
}

type expiry struct {
	at  time.Time
	key string
	e   *idemEntry
}

type expiryHeap []expiry

func (h expiryHeap) Len() int           { return len(h) }
func (h expiryHeap) Less(i, j int) bool { return h[i].at.Before(h[j].at) }
func (h expiryHeap) Swap(i, j int)      { h[i], h[j] = h[j], h[i] }
func (h *expiryHeap) Push(x any)        { *h = append(*h, x.(expiry)) }
func (h *expiryHeap) Pop() any {
	old := *h
	x := old[len(old)-1]
	*h = old[:len(old)-1]
	return x
}

// IdempotencyStore is the SERVER half: the first request with a key runs, a duplicate returns the stored outcome without running again,
// the same key with a different fingerprint is refused, a duplicate while the first is running is refused, entries expire TTL after they
// complete. Safe for concurrent use.
//
// Memory is bounded two ways. Expired entries are evicted on every call, in expiry order (a min-heap), so a stream of distinct keys does
// not grow the map past the live set. MaxEntries (0 = unbounded, not for production) caps the live set: at the cap a NEW key is refused
// with ErrStoreFull rather than evicting a live one, because evicting a live key re-opens a duplicate write. Size MaxEntries as
// rate x TTL with headroom.
//
// This in-memory store is a reference for the rules. A real store must persist the key and the effect in ONE transaction, or a crash
// between them re-creates the duplicate this exists to prevent.
type IdempotencyStore struct {
	Clock      Clock
	TTL        time.Duration
	MaxEntries int

	mu sync.Mutex
	m  map[string]*idemEntry
	h  expiryHeap
}

// Len is the number of keys held (live plus expired-but-not-yet-evicted).
func (s *IdempotencyStore) Len() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.m)
}

// prune evicts every completed entry whose expiry has passed. Callers hold s.mu.
func (s *IdempotencyStore) prune(now time.Time) {
	for len(s.h) > 0 && !s.h[0].at.After(now) {
		x := heap.Pop(&s.h).(expiry)
		if cur, ok := s.m[x.key]; ok && cur == x.e && cur.done {
			delete(s.m, x.key)
		}
	}
}

func (s *IdempotencyStore) Do(key, fingerprint string, fn func() (any, error)) (any, error) {
	s.mu.Lock()
	if s.m == nil {
		s.m = map[string]*idemEntry{}
	}
	s.prune(s.Clock.Now())
	if e, ok := s.m[key]; ok {
		fp, done, val, err := e.fp, e.done, e.val, e.err // read under the lock: the first request writes them under it
		s.mu.Unlock()
		if fp != fingerprint {
			return nil, ErrKeyReuse
		}
		if !done {
			return nil, ErrKeyInUse
		}
		return val, err
	}
	if s.MaxEntries > 0 && len(s.m) >= s.MaxEntries {
		s.mu.Unlock()
		return nil, ErrStoreFull
	}
	e := &idemEntry{fp: fingerprint}
	s.m[key] = e // in flight: no expiry yet, so it cannot be evicted while it runs
	s.mu.Unlock()
	v, err := fn()
	s.mu.Lock()
	e.val, e.err, e.done = v, err, true
	heap.Push(&s.h, expiry{at: s.Clock.Now().Add(s.TTL), key: key, e: e})
	s.mu.Unlock()
	return v, err
}
