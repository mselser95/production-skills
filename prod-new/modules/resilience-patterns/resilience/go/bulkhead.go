package resilience

import (
	"context"
	"sync/atomic"
)

// Bulkhead bounds concurrent calls to one dependency at Max. Policy: Queue==0 refuses at once (ErrBulkheadFull); Queue>0 lets that many
// callers wait for a slot, bounded by their own deadline, and refuses the rest.
type Bulkhead struct {
	Clock      Clock
	Queue      int
	Obs        Observer
	Dependency string

	slots   chan struct{}
	waiting atomic.Int64
}

func NewBulkhead(clock Clock, max, queue int) *Bulkhead {
	return &Bulkhead{Clock: clock, Queue: queue, slots: make(chan struct{}, max)}
}

func (b *Bulkhead) acquire(ctx context.Context, dl Deadline) error {
	select {
	case b.slots <- struct{}{}:
		return nil
	default:
	}
	if b.waiting.Add(1) > int64(b.Queue) {
		b.waiting.Add(-1)
		inc(b.Obs, MetricBulkheadRejected, b.Dependency)
		return ErrBulkheadFull
	}
	defer b.waiting.Add(-1)
	rem := dl.Remaining(b.Clock.Now())
	if rem <= 0 {
		return ErrDeadlineExceeded
	}
	expired, stop := b.Clock.NewTimer(rem)
	defer stop() // admitted early or not, the timer must not outlive the wait
	select {
	case b.slots <- struct{}{}:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	case <-expired:
		inc(b.Obs, MetricBulkheadRejected, b.Dependency)
		return ErrDeadlineExceeded
	}
}

func BulkheadCall[T any](ctx context.Context, b *Bulkhead, dl Deadline, call Call[T]) (T, error) {
	var zero T
	if err := b.acquire(ctx, dl); err != nil {
		return zero, err
	}
	defer func() { <-b.slots }()
	return call(ctx, dl) // resilience:outbound deadline=dl
}
