package resilience

import (
	"sync/atomic"
	"time"
)

// Shedder is the SERVER side: refuse early and cheaply what the service cannot finish. Two reasons: more than Limit requests in flight
// ("overload"), or less deadline left than the fastest possible answer MinService ("deadline"): doing that work is wasted.
type Shedder struct {
	Limit      int64
	MinService time.Duration
	Obs        Observer

	inflight atomic.Int64
}

// Admit returns a release func, or ErrShed. now is the receiver's clock.
func (s *Shedder) Admit(now time.Time, dl Deadline) (release func(), err error) {
	if dl.Remaining(now) < s.MinService {
		inc(s.Obs, MetricShed, "deadline")
		return nil, ErrShed
	}
	if s.inflight.Add(1) > s.Limit {
		s.inflight.Add(-1)
		inc(s.Obs, MetricShed, "overload")
		return nil, ErrShed
	}
	inc(s.Obs, MetricAdmitted, "")
	return func() { s.inflight.Add(-1) }, nil
}
