package resilience

import (
	"context"
	"sync"
	"time"
)

type BreakerState int

const (
	Closed BreakerState = iota
	HalfOpen
	Open
)

// Breaker opens after `Threshold` consecutive failures, refuses fast for `Cooldown`, then admits ONE probe (half-open): success closes it,
// failure re-opens it for another full cooldown. A rate-over-window breaker is the usual variant; consecutive failures is the smallest honest one.
type Breaker struct {
	Clock      Clock
	Threshold  int
	Cooldown   time.Duration
	Obs        Observer
	Dependency string

	mu       sync.Mutex
	state    BreakerState
	fails    int
	openedAt time.Time
	probing  bool
}

func (b *Breaker) State() BreakerState {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.state
}

func (b *Breaker) setState(s BreakerState) {
	b.state = s
	if b.Obs != nil {
		b.Obs.Set(MetricBreakerState, b.Dependency, float64(s))
	}
}

// allow reports whether a call may go, and whether it is the half-open probe.
func (b *Breaker) allow() (ok bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	switch b.state {
	case Open:
		if b.Clock.Now().Sub(b.openedAt) < b.Cooldown {
			return false
		}
		b.setState(HalfOpen)
		b.probing = true
		return true
	case HalfOpen:
		if b.probing {
			return false // the one probe is already out
		}
		b.probing = true
		return true
	}
	return true
}

func (b *Breaker) record(success bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if success {
		b.fails = 0
		b.probing = false
		if b.state != Closed {
			b.setState(Closed)
		}
		return
	}
	b.fails++
	if b.state == HalfOpen || (b.state == Closed && b.fails >= b.Threshold) {
		b.probing = false
		b.openedAt = b.Clock.Now()
		b.setState(Open)
		inc(b.Obs, MetricBreakerOpened, b.Dependency)
	}
}

// BreakerCall runs call through the breaker. Only failures the policy counts (Retryable-style) should trip it: pass counts=nil for "every error".
func BreakerCall[T any](ctx context.Context, b *Breaker, dl Deadline, counts func(error) bool, call Call[T]) (T, error) {
	var zero T
	if !b.allow() {
		inc(b.Obs, MetricBreakerRejected, b.Dependency)
		return zero, ErrCircuitOpen
	}
	v, err := call(ctx, dl) // resilience:outbound deadline=dl
	b.record(err == nil || (counts != nil && !counts(err)))
	return v, err
}
