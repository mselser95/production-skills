package resilience

import (
	"context"
	"time"
)

// Hedge sends a second copy of an IDEMPOTENT READ if the first has not answered after `delay` (pick delay near the dependency's p95),
// returns the first success and cancels the other. A request not marked Idempotent is sent once: a key is NOT enough here, because
// hedging runs two copies at the same time. A failure before the delay is returned as is (that is a retry's job, not a hedge's).
func Hedge[T any](ctx context.Context, clock Clock, req Request, dl Deadline, delay time.Duration, budget *RetryBudget, obs Observer, call Call[T]) (T, error) {
	if !req.Idempotent {
		return call(ctx, dl) // resilience:outbound deadline=dl
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel() // cancels the loser
	type res struct {
		v   T
		err error
	}
	ch := make(chan res, 2)
	launch := func() {
		go func() {
			v, err := call(ctx, dl) // resilience:outbound deadline=dl
			ch <- res{v, err}
		}()
	}
	timer, stopTimer := clock.NewTimer(delay) // registered BEFORE the primary starts, so a test can see "no timer" once the primary is in
	defer stopTimer()
	launch()
	outstanding, launched := 1, 1
	var last res
	for outstanding > 0 {
		select {
		case <-timer:
			timer = nil
			if launched < 2 && (budget == nil || budget.Withdraw()) {
				inc(obs, MetricHedges, "")
				launch()
				outstanding++
				launched++
			}
		case r := <-ch:
			outstanding--
			if r.err == nil {
				return r.v, nil
			}
			last = r
		}
	}
	return last.v, last.err
}
