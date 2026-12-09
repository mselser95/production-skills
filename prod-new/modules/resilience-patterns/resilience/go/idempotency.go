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
	// ErrAbandoned is the RECORDED outcome of a first request that panicked or ran past MaxInFlight: its effect may or may not have
	// happened, so duplicates are told "unknown, do not assume it did not run" instead of being allowed to run the write again.
	ErrAbandoned = errors.New("resilience: the first request with this idempotency key did not finish; its effect is unknown")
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
	fp      string
	done    bool // an outcome is visible to duplicates (the real one, or ErrAbandoned recorded by prune)
	running bool // the owner has not called finish yet: fn may still be executing, so the key must NOT be evicted or reused
	val     any
	err     error
	expires time.Time // the instant the heap item with this exact time acts on the entry; older items for it are stale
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
// A first request that PANICS is finished in a defer: the key is recorded as failed with ErrAbandoned (not deleted: its effect may have
// happened, and deleting would let a retry run the write twice) and expires TTL later; the panic continues. A first request that hangs is
// marked abandoned once MaxInFlight passes: duplicates get ErrAbandoned at once. A key is NEVER evicted or reused while its first request
// is still running, because that would let a second copy of the write run concurrently with the first. The trade-off: a handler that
// hangs for good pins one MaxEntries slot (the cap protects memory); AbandonedRunning and the gauge MetricIdempotencyAbandoned show it.
//
// This in-memory store is a reference for the rules. A real store must persist the key and the effect in ONE transaction, or a crash
// between them re-creates the duplicate this exists to prevent.
type IdempotencyStore struct {
	Clock      Clock
	TTL        time.Duration
	MaxEntries int
	// MaxInFlight bounds how long a first request may run before it is treated as failed (recorded as ErrAbandoned, expiring TTL later).
	// 0 means TTL. Without it a hung fn would hold its key, and its slot under MaxEntries, forever.
	MaxInFlight time.Duration
	// Obs, when set, receives the gauge MetricIdempotencyAbandoned: abandoned entries whose fn is still running.
	Obs Observer

	mu        sync.Mutex
	m         map[string]*idemEntry
	h         expiryHeap
	abandoned int
}

// Len is the number of keys held (live plus expired-but-not-yet-evicted).
func (s *IdempotencyStore) Len() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.m)
}

func (s *IdempotencyStore) inFlightLimit() time.Duration {
	if s.MaxInFlight > 0 {
		return s.MaxInFlight
	}
	return s.TTL
}

// AbandonedRunning is the number of keys past MaxInFlight whose fn has still not returned. Each pins one MaxEntries slot until it does.
func (s *IdempotencyStore) AbandonedRunning() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.abandoned
}

func (s *IdempotencyStore) setAbandoned(n int) {
	s.abandoned = n
	if s.Obs != nil {
		s.Obs.Set(MetricIdempotencyAbandoned, "", float64(n))
	}
}

// prune acts on every heap item whose time has passed. A finished entry is evicted. An entry whose owner has NOT finished is never evicted
// and never expires: past its MaxInFlight lifetime it is only marked abandoned, so duplicates get ErrAbandoned at once instead of
// ErrKeyInUse, and fn is not run a second time while the first may still be executing. TTL starts when the owner finishes. Items that no
// longer match the entry's current expiry are stale and are dropped. Callers hold s.mu.
func (s *IdempotencyStore) prune(now time.Time) {
	for len(s.h) > 0 && !s.h[0].at.After(now) {
		x := heap.Pop(&s.h).(expiry)
		cur, ok := s.m[x.key]
		if !ok || cur != x.e || !cur.expires.Equal(x.at) {
			continue
		}
		if cur.running {
			if !cur.done {
				cur.val, cur.err, cur.done = nil, ErrAbandoned, true
				s.setAbandoned(s.abandoned + 1)
			}
			continue
		}
		delete(s.m, x.key)
	}
}

// finish is called by the owner, once, on return or panic: it records the outcome, ends "running" and starts the TTL. A late finish of an
// abandoned entry replaces the abandoned record with the real outcome. Callers hold s.mu.
func (s *IdempotencyStore) finish(key string, e *idemEntry, val any, err error) {
	if e.running && e.done { // it had been marked abandoned
		s.setAbandoned(s.abandoned - 1)
	}
	e.val, e.err, e.done, e.running = val, err, true, false
	e.expires = s.Clock.Now().Add(s.TTL)
	heap.Push(&s.h, expiry{at: e.expires, key: key, e: e})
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
	e := &idemEntry{fp: fingerprint, running: true, expires: s.Clock.Now().Add(s.inFlightLimit())}
	s.m[key] = e // in flight until fn returns, panics, or MaxInFlight passes
	heap.Push(&s.h, expiry{at: e.expires, key: key, e: e})
	s.mu.Unlock()
	finished := false
	defer func() {
		if !finished { // fn panicked (or called runtime.Goexit): record the failure, then let the panic continue
			s.mu.Lock()
			s.finish(key, e, nil, ErrAbandoned)
			s.mu.Unlock()
		}
	}()
	v, err := fn()
	finished = true
	s.mu.Lock()
	s.finish(key, e, v, err)
	s.mu.Unlock()
	return v, err
}
