package resilience

import (
	"errors"
	"strconv"
	"time"
)

var ErrDeadlineExceeded = errors.New("resilience: deadline exceeded")

// Deadline is an absolute instant. A call never gets a budget longer than what its caller has left.
type Deadline struct{ At time.Time }

func NewDeadline(now time.Time, budget time.Duration) Deadline { return Deadline{At: now.Add(budget)} }

func (d Deadline) Remaining(now time.Time) time.Duration { return d.At.Sub(now) }

// Child returns the deadline for a call that wants `want`: min(parent remaining, want). Nothing left is an error, not a zero budget.
func (d Deadline) Child(now time.Time, want time.Duration) (Deadline, error) {
	rem := d.Remaining(now)
	if rem <= 0 {
		return Deadline{}, ErrDeadlineExceeded
	}
	if want <= 0 || want > rem {
		want = rem
	}
	return NewDeadline(now, want), nil
}

// TimeoutHeader is the remaining budget in whole milliseconds, rounded DOWN so the receiver never believes it has more time.
func (d Deadline) TimeoutHeader(now time.Time) string {
	ms := d.Remaining(now).Milliseconds()
	if ms < 0 {
		ms = 0
	}
	return strconv.FormatInt(ms, 10)
}

// FromTimeoutHeader rebuilds a Deadline on the receiver's clock from an INCOMING header, which the sender controls. A malformed or negative
// value is an expired deadline, never an infinite one, and the budget is CLAMPED to max (a caller asking for 10 hours must not hold a slot
// that long). max <= 0 means "no budget": fail closed.
func FromTimeoutHeader(now time.Time, h string, max time.Duration) Deadline {
	ms, err := strconv.ParseInt(h, 10, 64)
	if err != nil || ms < 0 || max <= 0 {
		ms = 0
	}
	d := time.Duration(ms) * time.Millisecond
	if ms > int64(max/time.Millisecond) { // compared in ms so a huge value cannot overflow the Duration multiplication
		d = max
	}
	return NewDeadline(now, d)
}
