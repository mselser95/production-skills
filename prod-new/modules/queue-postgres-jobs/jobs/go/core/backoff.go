// Package core is the pure logic of the Postgres job queue: backoff, state machine, lease decisions. Standard library only,
// integer arithmetic only, so it matches jobs/py/pgjobs byte for byte and runs on a fake clock.
package core

import "errors"

const (
	BaseMs int64 = 5_000
	CapMs  int64 = 3_600_000
	PPM    int64 = 1_000_000
)

// CeilingMs is min(cap, base * 2^(attempt-1)) without overflow.
func CeilingMs(attempt int, baseMs, capMs int64) (int64, error) {
	if attempt < 1 {
		return 0, errors.New("attempt starts at 1")
	}
	if baseMs < 2 || capMs < baseMs {
		return 0, errors.New("need 2 <= base <= cap")
	}
	d := baseMs
	for i := 1; i < attempt; i++ {
		if d > capMs/2 { // doubling would pass the cap
			return capMs, nil
		}
		d *= 2
	}
	return d, nil
}

// DelayMs is the retry delay in [ceiling/2, ceiling). rPPM is a random integer in [0, 1_000_000) drawn by the caller.
func DelayMs(attempt int, rPPM, baseMs, capMs int64) (int64, error) {
	if rPPM < 0 || rPPM >= PPM {
		return 0, errors.New("rPPM outside [0, 1_000_000)")
	}
	c, err := CeilingMs(attempt, baseMs, capMs)
	if err != nil {
		return 0, err
	}
	half := c / 2
	return half + (c-half)*rPPM/PPM, nil
}
