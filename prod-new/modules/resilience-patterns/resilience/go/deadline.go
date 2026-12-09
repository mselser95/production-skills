package resilience

import (
	"errors"
	"strconv"
	"strings"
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

// maxHeaderDigits bounds how much of a header is ever converted: a longer run of significant digits is "huge" and clamps, it is never parsed.
const maxHeaderDigits = 18

// parseTimeoutMs is the STRICT parser, identical in both languages (vectors/timeout_header.json): plain ASCII digits only. No sign, no
// space, no underscore, no non-ASCII digit, no exponent, no empty string. huge means more significant digits than maxHeaderDigits.
func parseTimeoutMs(h string) (ms int64, huge, ok bool) {
	if h == "" {
		return 0, false, false
	}
	for i := 0; i < len(h); i++ {
		if h[i] < '0' || h[i] > '9' {
			return 0, false, false
		}
	}
	s := strings.TrimLeft(h, "0")
	if len(s) > maxHeaderDigits {
		return 0, true, true
	}
	for i := 0; i < len(s); i++ {
		ms = ms*10 + int64(s[i]-'0')
	}
	return ms, false, true
}

// FromTimeoutHeader rebuilds a Deadline on the receiver's clock from an INCOMING header, which the sender controls. Anything that is not
// plain ASCII digits is an expired deadline, never an infinite one, and the budget is CLAMPED to max in integer milliseconds before any
// multiplication (a caller asking for 10 hours, or for 400 digits, must not hold a slot that long). max <= 0 means "no budget": fail closed.
func FromTimeoutHeader(now time.Time, h string, max time.Duration) Deadline {
	ms, huge, ok := parseTimeoutMs(h)
	if !ok || max <= 0 {
		return NewDeadline(now, 0)
	}
	capMs := int64(max / time.Millisecond)
	if huge || ms > capMs {
		ms = capMs
	}
	return NewDeadline(now, time.Duration(ms)*time.Millisecond)
}
