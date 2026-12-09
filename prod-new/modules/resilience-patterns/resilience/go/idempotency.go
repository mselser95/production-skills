package resilience

import (
	"errors"
	"sync"
	"time"
)

var (
	ErrKeyReuse = errors.New("resilience: idempotency key reused with a different request")
	ErrKeyInUse = errors.New("resilience: a request with this idempotency key is still running")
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
	done    bool
	val     any
	err     error
	expires time.Time
}

// IdempotencyStore is the SERVER half: the first request with a key runs, a duplicate returns the stored outcome without running again,
// the same key with a different fingerprint is refused, a duplicate while the first is running is refused (retry later), entries expire.
type IdempotencyStore struct {
	Clock Clock
	TTL   time.Duration

	mu sync.Mutex
	m  map[string]*idemEntry
}

func (s *IdempotencyStore) Do(key, fingerprint string, fn func() (any, error)) (any, error) {
	s.mu.Lock()
	if s.m == nil {
		s.m = map[string]*idemEntry{}
	}
	e, ok := s.m[key]
	if ok && !e.expires.After(s.Clock.Now()) {
		delete(s.m, key)
		ok = false
	}
	if ok {
		s.mu.Unlock()
		if e.fp != fingerprint {
			return nil, ErrKeyReuse
		}
		if !e.done {
			return nil, ErrKeyInUse
		}
		return e.val, e.err
	}
	e = &idemEntry{fp: fingerprint, expires: s.Clock.Now().Add(s.TTL)}
	s.m[key] = e
	s.mu.Unlock()
	v, err := fn()
	s.mu.Lock()
	e.val, e.err, e.done = v, err, true
	s.mu.Unlock()
	return v, err
}
