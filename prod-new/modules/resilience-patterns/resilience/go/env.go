package resilience

// env.go is the ONLY file that touches the real clock and the real random source. Everything else takes a Clock and a rand func,
// so a test drives time by hand and never sleeps. The static check (TIME rule) enforces that no other file imports time sleeping.

import (
	"math/rand/v2"
	"sync"
	"time"
)

// Clock is the time the patterns see.
type Clock interface {
	Now() time.Time
	Sleep(d time.Duration)
	// NewTimer returns a channel that receives once d has elapsed on this clock, and a stop func the caller MUST call when it no longer
	// waits (a timer nobody stops is a leak that grows with traffic). stop is safe to call more than once.
	NewTimer(d time.Duration) (<-chan time.Time, func())
}

// RealClock is the production clock.
type RealClock struct{}

func (RealClock) Now() time.Time        { return time.Now() }
func (RealClock) Sleep(d time.Duration) { time.Sleep(d) }
func (RealClock) NewTimer(d time.Duration) (<-chan time.Time, func()) {
	t := time.NewTimer(d)
	return t.C, func() { t.Stop() }
}

// DefaultRand is the production jitter source, uniform in [0,1).
func DefaultRand() float64 { return rand.Float64() }

// FakeClock is a hand-driven clock for tests: Sleep advances it and records the request, NewTimer fires on Advance. Safe for concurrent
// use; read Slept only after the calls that fill it have returned.
type FakeClock struct {
	mu     sync.Mutex
	cond   *sync.Cond
	now    time.Time
	Slept  []time.Duration
	timers []fakeTimer
	nextID int
}

type fakeTimer struct {
	id int
	at time.Time
	ch chan time.Time
}

func NewFakeClock() *FakeClock {
	c := &FakeClock{now: time.Unix(1_700_000_000, 0)}
	c.cond = sync.NewCond(&c.mu)
	return c
}

func (c *FakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *FakeClock) Sleep(d time.Duration) {
	c.mu.Lock()
	c.Slept = append(c.Slept, d)
	c.mu.Unlock()
	c.Advance(d)
}

func (c *FakeClock) NewTimer(d time.Duration) (<-chan time.Time, func()) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.nextID++
	t := fakeTimer{id: c.nextID, at: c.now.Add(d), ch: make(chan time.Time, 1)}
	c.timers = append(c.timers, t)
	c.cond.Broadcast()
	return t.ch, func() {
		c.mu.Lock()
		defer c.mu.Unlock()
		for i, x := range c.timers {
			if x.id == t.id {
				c.timers = append(c.timers[:i], c.timers[i+1:]...)
				return
			}
		}
	}
}

// Advance moves time forward and fires every timer that is now due.
func (c *FakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
	keep := c.timers[:0]
	for _, t := range c.timers {
		if !t.at.After(c.now) {
			t.ch <- c.now
		} else {
			keep = append(keep, t)
		}
	}
	c.timers = keep
}

// Pending is the number of timers not yet fired.
func (c *FakeClock) Pending() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.timers)
}

// WaitTimers blocks until n timers are pending: the deterministic stand-in for "give the goroutine time to start".
func (c *FakeClock) WaitTimers(n int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	for len(c.timers) < n {
		c.cond.Wait()
	}
}
