package resilience

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

var errBoom = errors.New("boom")

// fakeDown is the scripted downstream: it answers from a list, counts calls and never touches a network.
type fakeDown struct {
	mu    sync.Mutex
	calls int
	keys  []string
	errs  []error // error for call i; beyond the list: success
}

func (f *fakeDown) call(key string) Call[int] {
	return func(ctx context.Context, dl Deadline) (int, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		i := f.calls
		f.calls++
		f.keys = append(f.keys, key)
		if i < len(f.errs) && f.errs[i] != nil {
			return 0, f.errs[i]
		}
		return i, nil
	}
}

func always(n int) []error {
	e := make([]error, n)
	for i := range e {
		e[i] = errBoom
	}
	return e
}

func policy(clk *FakeClock, r float64) RetryPolicy {
	return RetryPolicy{MaxAttempts: 5, Base: 100 * time.Millisecond, Cap: 2 * time.Second, PerTry: time.Second, Rand: func() float64 { return r }}
}

func TestBackoffWithinBounds(t *testing.T) {
	p := policy(nil, 0)
	for attempt := 0; attempt < 80; attempt++ {
		ceil := p.Cap
		if attempt < 5 && p.Base<<uint(attempt) < ceil {
			ceil = p.Base << uint(attempt)
		}
		for _, r := range []float64{0, 0.25, 0.5, 0.999999} {
			d := Backoff(p, attempt, r)
			if d < 0 || d >= ceil {
				t.Fatalf("attempt %d r %v: %v outside [0,%v)", attempt, r, d, ceil)
			}
		}
	}
}

func TestBackoffIsJittered(t *testing.T) {
	p := policy(nil, 0)
	seen := map[time.Duration]bool{}
	for _, r := range []float64{0.1, 0.3, 0.5, 0.7, 0.9} {
		seen[Backoff(p, 3, r)] = true
	}
	if len(seen) != 5 {
		t.Fatalf("five different draws must give five different waits, got %d", len(seen))
	}
	if Backoff(p, 3, 0) != 0 {
		t.Fatal("full jitter reaches 0 at draw 0")
	}
}

func TestRetrySleepsTheJitteredBackoff(t *testing.T) {
	clk := NewFakeClock()
	f := &fakeDown{errs: always(2)}
	_, err := Retry(context.Background(), clk, policy(clk, 0.5), Request{Idempotent: true}, NewDeadline(clk.Now(), time.Minute), f.call(""))
	if err != nil || f.calls != 3 {
		t.Fatalf("err=%v calls=%d", err, f.calls)
	}
	want := []time.Duration{50 * time.Millisecond, 100 * time.Millisecond}
	if len(clk.Slept) != 2 || clk.Slept[0] != want[0] || clk.Slept[1] != want[1] {
		t.Fatalf("slept %v want %v", clk.Slept, want)
	}
}

func TestRetryBudgetCapsRetries(t *testing.T) {
	clk := NewFakeClock()
	budget := NewRetryBudget(0.1, 10)
	f := &fakeDown{errs: always(100000)}
	const n = 1000
	for i := 0; i < n; i++ {
		Retry(context.Background(), clk, RetryPolicy{MaxAttempts: 4, Base: time.Millisecond, Cap: time.Millisecond, PerTry: time.Second, Budget: budget, Rand: func() float64 { return 0 }},
			Request{Idempotent: true}, NewDeadline(clk.Now(), time.Hour), f.call(""))
	}
	retries := f.calls - n
	if retries > n/10 {
		t.Fatalf("%d retries over %d calls: more than 10%%", retries, n)
	}
	if retries < n/10-1 {
		t.Fatalf("budget unused: %d retries", retries)
	}
}

func TestRetryBudgetExhaustedIsReported(t *testing.T) {
	clk := NewFakeClock()
	f := &fakeDown{errs: always(10)}
	p := policy(clk, 0)
	p.Budget = NewRetryBudget(0.1, 10)
	_, err := Retry(context.Background(), clk, p, Request{Idempotent: true}, NewDeadline(clk.Now(), time.Hour), f.call(""))
	if !errors.Is(err, ErrRetryBudgetExhausted) || !errors.Is(err, errBoom) || f.calls != 1 {
		t.Fatalf("err=%v calls=%d", err, f.calls)
	}
}

func TestNonIdempotentNeverRetried(t *testing.T) {
	clk := NewFakeClock()
	f := &fakeDown{errs: always(10)}
	_, err := Retry(context.Background(), clk, policy(clk, 0.5), Request{}, NewDeadline(clk.Now(), time.Minute), f.call(""))
	if !errors.Is(err, errBoom) || f.calls != 1 || len(clk.Slept) != 0 {
		t.Fatalf("err=%v calls=%d slept=%v", err, f.calls, clk.Slept)
	}
}

func TestKeyedWriteRetriedWithOneKeyExecutesOnce(t *testing.T) {
	clk := NewFakeClock()
	store := &IdempotencyStore{Clock: clk, TTL: time.Hour}
	executed := 0
	var keys []string
	key := NewKey(func() [16]byte { return [16]byte{1, 2, 3} })
	// the downstream commits the write, then the response is lost on the first two attempts
	lose := 2
	call := func(ctx context.Context, dl Deadline) (int, error) {
		keys = append(keys, key)
		v, _ := store.Do(key, "POST /pay 10", func() (any, error) { executed++; return 42, nil })
		if lose > 0 {
			lose--
			return 0, errBoom
		}
		return v.(int), nil
	}
	v, err := Retry(context.Background(), clk, policy(clk, 0.5), Request{IdempotencyKey: key}, NewDeadline(clk.Now(), time.Minute), call)
	if err != nil || v != 42 || len(keys) != 3 || executed != 1 {
		t.Fatalf("v=%d err=%v attempts=%d executed=%d", v, err, len(keys), executed)
	}
	for _, k := range keys {
		if k != key {
			t.Fatal("the key changed between attempts")
		}
	}
}

func TestIdempotencyStoreRules(t *testing.T) {
	clk := NewFakeClock()
	s := &IdempotencyStore{Clock: clk, TTL: time.Minute}
	runs := 0
	if v, err := s.Do("k", "a", func() (any, error) { runs++; return 11, nil }); err != nil || v != 11 {
		t.Fatal(v, err)
	}
	if v, err := s.Do("k", "a", func() (any, error) { runs++; return 22, nil }); err != nil || v != 11 || runs != 1 {
		t.Fatalf("a duplicate must return the stored outcome without running again: v=%v err=%v runs=%d", v, err, runs)
	}
	if _, err := s.Do("k", "b", func() (any, error) { return 2, nil }); !errors.Is(err, ErrKeyReuse) {
		t.Fatalf("different request under the same key: %v", err)
	}
	var inner error
	s.Do("j", "a", func() (any, error) { _, inner = s.Do("j", "a", func() (any, error) { return 9, nil }); return 1, nil })
	if !errors.Is(inner, ErrKeyInUse) {
		t.Fatalf("duplicate while running: %v", inner)
	}
	clk.Advance(2 * time.Minute)
	ran := false
	s.Do("k", "a", func() (any, error) { ran = true; return 1, nil })
	if !ran {
		t.Fatal("an expired key runs again")
	}
}

func TestRetryDoesNotRetryOwnRefusals(t *testing.T) {
	for _, e := range []error{ErrCircuitOpen, ErrBulkheadFull, ErrShed} {
		clk := NewFakeClock()
		f := &fakeDown{errs: []error{e, e, e}}
		Retry(context.Background(), clk, policy(clk, 0.5), Request{Idempotent: true}, NewDeadline(clk.Now(), time.Minute), f.call(""))
		if f.calls != 1 {
			t.Fatalf("%v retried %d times", e, f.calls)
		}
	}
}

func TestDeadlineChildNeverExceedsParent(t *testing.T) {
	now := time.Unix(1000, 0)
	parent := NewDeadline(now, 300*time.Millisecond)
	for _, want := range []time.Duration{0, 10 * time.Millisecond, 300 * time.Millisecond, time.Hour} {
		c, err := parent.Child(now, want)
		if err != nil || c.At.After(parent.At) {
			t.Fatalf("want %v: child %v parent %v err %v", want, c.At, parent.At, err)
		}
	}
	if _, err := parent.Child(now.Add(300*time.Millisecond), time.Second); !errors.Is(err, ErrDeadlineExceeded) {
		t.Fatal("no time left must be an error")
	}
}

func TestDeadlineShrinksAcrossRetries(t *testing.T) {
	clk := NewFakeClock()
	dl := NewDeadline(clk.Now(), 400*time.Millisecond)
	var budgets []time.Duration
	call := func(ctx context.Context, d Deadline) (int, error) {
		budgets = append(budgets, d.Remaining(clk.Now()))
		clk.Advance(150 * time.Millisecond)
		return 0, errBoom
	}
	p := policy(clk, 0)
	p.PerTry = time.Second
	_, err := Retry(context.Background(), clk, p, Request{Idempotent: true}, dl, call)
	if err == nil {
		t.Fatal("expected failure")
	}
	rem := 400 * time.Millisecond
	for i, b := range budgets {
		if b > rem {
			t.Fatalf("attempt %d got %v with %v left", i, b, rem)
		}
		rem -= 150 * time.Millisecond
	}
	if len(budgets) > 3 {
		t.Fatalf("kept calling past the deadline: %d attempts", len(budgets))
	}
}

func TestDeadlineHeaderRoundTripNeverExtends(t *testing.T) {
	now := time.Unix(5000, 0)
	d := NewDeadline(now, 1234567*time.Microsecond)
	back := FromTimeoutHeader(now, d.TimeoutHeader(now), time.Hour)
	if back.At.After(d.At) {
		t.Fatal("header round trip extended the deadline")
	}
	for _, bad := range []string{"", "x", "-5"} {
		if FromTimeoutHeader(now, bad, time.Hour).Remaining(now) > 0 {
			t.Fatalf("malformed %q must be expired", bad)
		}
	}
}

func TestBreakerOpensAfterThreshold(t *testing.T) {
	clk := NewFakeClock()
	b := &Breaker{Clock: clk, Threshold: 3, Cooldown: 10 * time.Second}
	f := &fakeDown{errs: always(10)}
	dl := NewDeadline(clk.Now(), time.Hour)
	for i := 0; i < 2; i++ {
		BreakerCall(context.Background(), b, dl, nil, f.call(""))
	}
	if b.State() != Closed {
		t.Fatal("two failures must not open a threshold-3 breaker")
	}
	BreakerCall(context.Background(), b, dl, nil, f.call(""))
	if b.State() != Open {
		t.Fatal("third consecutive failure opens")
	}
}

func TestBreakerSuccessResetsTheCount(t *testing.T) {
	clk := NewFakeClock()
	b := &Breaker{Clock: clk, Threshold: 3, Cooldown: time.Second}
	f := &fakeDown{errs: []error{errBoom, errBoom, nil, errBoom, errBoom}}
	for i := 0; i < 5; i++ {
		BreakerCall(context.Background(), b, NewDeadline(clk.Now(), time.Hour), nil, f.call(""))
	}
	if b.State() != Closed {
		t.Fatal("failures must be consecutive")
	}
}

func TestBreakerRefusesFastWhileOpen(t *testing.T) {
	clk := NewFakeClock()
	b := &Breaker{Clock: clk, Threshold: 1, Cooldown: 10 * time.Second}
	f := &fakeDown{errs: always(10)}
	dl := NewDeadline(clk.Now(), time.Hour)
	BreakerCall(context.Background(), b, dl, nil, f.call(""))
	clk.Advance(9 * time.Second)
	_, err := BreakerCall(context.Background(), b, dl, nil, f.call(""))
	if !errors.Is(err, ErrCircuitOpen) || f.calls != 1 {
		t.Fatalf("err=%v downstream calls=%d: an open breaker must not reach the downstream", err, f.calls)
	}
}

func TestBreakerHalfOpensThenCloses(t *testing.T) {
	clk := NewFakeClock()
	b := &Breaker{Clock: clk, Threshold: 1, Cooldown: 10 * time.Second}
	f := &fakeDown{errs: []error{errBoom}} // then healthy
	dl := NewDeadline(clk.Now(), time.Hour)
	BreakerCall(context.Background(), b, dl, nil, f.call(""))
	clk.Advance(10 * time.Second)
	if _, err := BreakerCall(context.Background(), b, dl, nil, f.call("")); err != nil {
		t.Fatalf("the probe after the cooldown must go through: %v", err)
	}
	if b.State() != Closed {
		t.Fatal("a successful probe closes")
	}
}

func TestBreakerFailedProbeReopensForAFullCooldown(t *testing.T) {
	clk := NewFakeClock()
	b := &Breaker{Clock: clk, Threshold: 1, Cooldown: 10 * time.Second}
	f := &fakeDown{errs: always(3)}
	dl := NewDeadline(clk.Now(), time.Hour)
	BreakerCall(context.Background(), b, dl, nil, f.call(""))
	clk.Advance(10 * time.Second)
	BreakerCall(context.Background(), b, dl, nil, f.call("")) // the probe, fails
	clk.Advance(9 * time.Second)
	if _, err := BreakerCall(context.Background(), b, dl, nil, f.call("")); !errors.Is(err, ErrCircuitOpen) {
		t.Fatal("after a failed probe the cooldown restarts")
	}
}

func TestBreakerAdmitsOneProbeOnly(t *testing.T) {
	clk := NewFakeClock()
	b := &Breaker{Clock: clk, Threshold: 1, Cooldown: time.Second}
	b.record(false)
	clk.Advance(time.Second)
	if !b.allow() || b.allow() {
		t.Fatal("exactly one probe while half-open")
	}
}

func TestBulkheadNeverExceedsMax(t *testing.T) {
	const max, callers = 3, 12
	clk := NewFakeClock()
	b := NewBulkhead(clk, max, callers)
	var in, peak atomic.Int64
	entered := make(chan struct{}, callers)
	gate := make(chan struct{})
	var wg sync.WaitGroup
	for i := 0; i < callers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			BulkheadCall(context.Background(), b, NewDeadline(clk.Now(), time.Hour), func(ctx context.Context, dl Deadline) (int, error) {
				n := in.Add(1)
				for {
					p := peak.Load()
					if n <= p || peak.CompareAndSwap(p, n) {
						break
					}
				}
				entered <- struct{}{}
				<-gate
				in.Add(-1)
				return 0, nil
			})
		}()
	}
	for i := 0; i < max; i++ {
		<-entered
	}
	// every other caller is parked on its deadline timer: from here a (max+1)th entry is a bug, not a slow start
	parked := make(chan struct{})
	go func() { clk.WaitTimers(callers - max); close(parked) }()
	select {
	case <-parked:
	case <-entered:
		t.Fatalf("a caller beyond the limit of %d got in", max)
	}
	close(gate)
	wg.Wait()
	if peak.Load() != max {
		t.Fatalf("peak concurrency %d, limit %d", peak.Load(), max)
	}
}

func TestBulkheadRefusesWhenFullAndNoQueue(t *testing.T) {
	clk := NewFakeClock()
	b := NewBulkhead(clk, 1, 0)
	hold, entered := make(chan struct{}), make(chan struct{})
	done := make(chan struct{})
	go func() {
		BulkheadCall(context.Background(), b, NewDeadline(clk.Now(), time.Hour), func(ctx context.Context, dl Deadline) (int, error) {
			close(entered)
			<-hold
			return 0, nil
		})
		close(done)
	}()
	<-entered
	f := &fakeDown{}
	_, err := BulkheadCall(context.Background(), b, NewDeadline(clk.Now(), time.Hour), f.call(""))
	if !errors.Is(err, ErrBulkheadFull) || f.calls != 0 {
		t.Fatalf("err=%v calls=%d", err, f.calls)
	}
	close(hold)
	<-done
}

func TestBulkheadQueuesThenAdmitsAndBoundsTheQueue(t *testing.T) {
	clk := NewFakeClock()
	b := NewBulkhead(clk, 1, 1)
	hold, entered := make(chan struct{}), make(chan struct{})
	dl := NewDeadline(clk.Now(), time.Hour)
	go BulkheadCall(context.Background(), b, dl, func(ctx context.Context, d Deadline) (int, error) { close(entered); <-hold; return 0, nil })
	<-entered
	queued := make(chan error, 1)
	f := &fakeDown{}
	go func() { _, err := BulkheadCall(context.Background(), b, dl, f.call("")); queued <- err }()
	clk.WaitTimers(1) // the waiter is parked on its deadline timer
	if _, err := BulkheadCall(context.Background(), b, dl, f.call("")); !errors.Is(err, ErrBulkheadFull) {
		t.Fatalf("the second waiter exceeds the queue of 1: %v", err)
	}
	close(hold)
	if err := <-queued; err != nil || f.calls != 1 {
		t.Fatalf("queued caller: err=%v calls=%d", err, f.calls)
	}
}

func TestBulkheadQueueWaitEndsAtDeadline(t *testing.T) {
	clk := NewFakeClock()
	b := NewBulkhead(clk, 1, 1)
	hold, entered := make(chan struct{}), make(chan struct{})
	go BulkheadCall(context.Background(), b, NewDeadline(clk.Now(), time.Hour), func(ctx context.Context, d Deadline) (int, error) { close(entered); <-hold; return 0, nil })
	<-entered
	res := make(chan error, 1)
	go func() {
		_, err := BulkheadCall(context.Background(), b, NewDeadline(clk.Now(), 50*time.Millisecond), (&fakeDown{}).call(""))
		res <- err
	}()
	clk.WaitTimers(1)
	clk.Advance(50 * time.Millisecond)
	if err := <-res; !errors.Is(err, ErrDeadlineExceeded) {
		t.Fatalf("got %v", err)
	}
	close(hold)
}

func TestShedOverload(t *testing.T) {
	clk := NewFakeClock()
	s := &Shedder{Limit: 2}
	dl := NewDeadline(clk.Now(), time.Minute)
	r1, _ := s.Admit(clk.Now(), dl)
	_, _ = s.Admit(clk.Now(), dl)
	if _, err := s.Admit(clk.Now(), dl); !errors.Is(err, ErrShed) {
		t.Fatal("third request over a limit of 2 must be shed")
	}
	r1()
	if _, err := s.Admit(clk.Now(), dl); err != nil {
		t.Fatal("a released slot is reusable")
	}
}

func TestShedDeadlineThatCannotBeMet(t *testing.T) {
	clk := NewFakeClock()
	s := &Shedder{Limit: 100, MinService: 20 * time.Millisecond}
	if _, err := s.Admit(clk.Now(), NewDeadline(clk.Now(), 5*time.Millisecond)); !errors.Is(err, ErrShed) {
		t.Fatal("5ms left, 20ms needed: shed")
	}
	if _, err := s.Admit(clk.Now(), NewDeadline(clk.Now(), 50*time.Millisecond)); err != nil {
		t.Fatal(err)
	}
}

func TestHedgeOnlyForIdempotentRequests(t *testing.T) {
	for _, req := range []Request{{}, {IdempotencyKey: "k"}} {
		clk := NewFakeClock()
		var n atomic.Int32
		entered, release, done := make(chan struct{}), make(chan struct{}), make(chan struct{})
		go func() {
			Hedge(context.Background(), clk, req, NewDeadline(clk.Now(), time.Hour), time.Millisecond, nil, nil, func(ctx context.Context, dl Deadline) (int, error) {
				n.Add(1)
				entered <- struct{}{}
				<-release
				return 0, nil
			})
			close(done)
		}()
		<-entered
		if clk.Pending() != 0 {
			t.Fatalf("%+v: a hedge timer exists for a request that is not idempotent", req)
		}
		close(release)
		<-done
		if n.Load() != 1 {
			t.Fatalf("%+v hedged: %d calls", req, n.Load())
		}
	}
}

func TestHedgeFiresAfterDelayAndCancelsLoser(t *testing.T) {
	clk := NewFakeClock()
	var n atomic.Int32
	loserCancelled := make(chan struct{})
	primaryCtx := make(chan context.Context, 1)
	slow := func(ctx context.Context, dl Deadline) (int, error) {
		if n.Add(1) == 1 { // the primary hangs until cancelled
			primaryCtx <- ctx
			<-ctx.Done()
			close(loserCancelled)
			return 0, ctx.Err()
		}
		return 7, nil // the hedge answers at once
	}
	res := make(chan int, 1)
	go func() {
		v, _ := Hedge(context.Background(), clk, Request{Idempotent: true}, NewDeadline(clk.Now(), time.Hour), 80*time.Millisecond, nil, nil, slow)
		res <- v
	}()
	clk.WaitTimers(1)
	if n.Load() > 1 {
		t.Fatal("hedge fired before the delay")
	}
	clk.Advance(80 * time.Millisecond)
	if v := <-res; v != 7 {
		t.Fatalf("got %d", v)
	}
	if (<-primaryCtx).Err() == nil {
		t.Fatal("Hedge returned with the loser's context still live")
	}
	<-loserCancelled
}

func TestHedgeNotLaunchedWhenPrimaryAnswersFirst(t *testing.T) {
	clk := NewFakeClock()
	f := &fakeDown{}
	v, err := Hedge(context.Background(), clk, Request{Idempotent: true}, NewDeadline(clk.Now(), time.Hour), time.Second, nil, nil, f.call(""))
	if err != nil || v != 0 || f.calls != 1 {
		t.Fatalf("v=%d err=%v calls=%d", v, err, f.calls)
	}
}

type recObs struct {
	mu sync.Mutex
	c  map[string]int
}

func (r *recObs) Inc(name, label string)            { r.mu.Lock(); defer r.mu.Unlock(); r.c[name+"/"+label]++ }
func (r *recObs) Set(name, label string, v float64) {}

func TestMetricsEmitted(t *testing.T) {
	clk := NewFakeClock()
	o := &recObs{c: map[string]int{}}
	p := policy(clk, 0.5)
	p.Obs, p.Dependency = o, "d"
	f := &fakeDown{errs: always(1)}
	Retry(context.Background(), clk, p, Request{Idempotent: true}, NewDeadline(clk.Now(), time.Hour), f.call(""))
	s := &Shedder{Limit: 0, Obs: o}
	s.Admit(clk.Now(), NewDeadline(clk.Now(), time.Hour))
	if o.c[MetricCalls+"/d"] != 1 || o.c[MetricRetries+"/d"] != 1 || o.c[MetricShed+"/overload"] != 1 {
		t.Fatalf("%v", o.c)
	}
}

func TestHedgeRespectsItsBudget(t *testing.T) {
	clk := NewFakeClock()
	o := &recObs{c: map[string]int{}}
	var n atomic.Int32
	entered, release, done := make(chan struct{}), make(chan struct{}), make(chan struct{})
	go func() {
		Hedge(context.Background(), clk, Request{Idempotent: true}, NewDeadline(clk.Now(), time.Hour), time.Millisecond, NewRetryBudget(0, 1), o,
			func(ctx context.Context, dl Deadline) (int, error) {
				if n.Add(1) == 1 {
					entered <- struct{}{}
					<-release
				}
				return 0, errBoom
			})
		close(done)
	}()
	<-entered
	clk.WaitTimers(1)
	clk.Advance(time.Millisecond) // the delay elapses while the primary is still out: the hedge asks its (empty) budget
	close(release)
	<-done
	if n.Load() != 1 || o.c[MetricHedges+"/"] != 0 {
		t.Fatalf("an empty budget forbids the hedge: %d calls, %d hedges", n.Load(), o.c[MetricHedges+"/"])
	}
}

func TestRetryBudgetConcurrentWithdrawNeverOverdraws(t *testing.T) {
	const k, workers = 100, 32
	b := NewRetryBudget(1, k)
	for i := 0; i < k; i++ {
		b.Deposit()
	}
	var won atomic.Int64
	var wg sync.WaitGroup
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 1000; i++ {
				if b.Withdraw() {
					won.Add(1)
				}
			}
		}()
	}
	wg.Wait()
	if won.Load() != k {
		t.Fatalf("%d withdrawals succeeded against a budget of %d", won.Load(), k)
	}
}

func TestIdempotencyStoreEvictsExpiredOnInsert(t *testing.T) {
	clk := NewFakeClock()
	s := &IdempotencyStore{Clock: clk, TTL: 10 * time.Second}
	most := 0
	for i := 0; i < 10000; i++ {
		s.Do("key-"+strconv.Itoa(i), "fp", func() (any, error) { return i, nil })
		if n := s.Len(); n > most {
			most = n
		}
		clk.Advance(time.Second) // one key per second, each lives 10 s: at most 11 are live
	}
	if most > 11 {
		t.Fatalf("the store held %d keys, but at most 11 are live: expired keys are not evicted on insert", most)
	}
	clk.Advance(time.Hour)
	s.Do("last", "fp", func() (any, error) { return 0, nil })
	if s.Len() != 1 {
		t.Fatalf("after every key expired the store holds %d keys", s.Len())
	}
}

func TestIdempotencyStoreCapRefusesNewKeysNotLiveOnes(t *testing.T) {
	clk := NewFakeClock()
	s := &IdempotencyStore{Clock: clk, TTL: time.Minute, MaxEntries: 3}
	for i := 0; i < 3; i++ {
		s.Do("k"+strconv.Itoa(i), "fp", func() (any, error) { return i, nil })
	}
	if _, err := s.Do("new", "fp", func() (any, error) { return 9, nil }); !errors.Is(err, ErrStoreFull) {
		t.Fatalf("a 4th live key at a cap of 3 must be refused, got %v", err)
	}
	ran := false
	if v, err := s.Do("k0", "fp", func() (any, error) { ran = true; return 5, nil }); err != nil || v != 0 || ran {
		t.Fatalf("a live key must survive the cap: v=%v err=%v ran=%v", v, err, ran)
	}
	clk.Advance(2 * time.Minute)
	if _, err := s.Do("new", "fp", func() (any, error) { return 9, nil }); err != nil {
		t.Fatalf("once the live keys expire there is room again: %v", err)
	}
}

func TestBulkheadTimersStoppedWhenAdmittedEarly(t *testing.T) {
	clk := NewFakeClock()
	b := NewBulkhead(clk, 1, 1)
	base := runtime.NumGoroutine()
	for i := 0; i < 1000; i++ {
		hold, entered, done := make(chan struct{}), make(chan struct{}), make(chan struct{})
		dl := NewDeadline(clk.Now(), time.Hour)
		go func() {
			BulkheadCall(context.Background(), b, dl, func(ctx context.Context, d Deadline) (int, error) { close(entered); <-hold; return 0, nil })
		}()
		<-entered
		go func() {
			BulkheadCall(context.Background(), b, dl, (&fakeDown{}).call(""))
			close(done)
		}()
		clk.WaitTimers(1) // the waiter is parked on its deadline timer
		close(hold)
		<-done // admitted early
	}
	if clk.Pending() != 0 {
		t.Fatalf("%d deadline timers outlived the waits that admitted early", clk.Pending())
	}
	settle(base)
	if g := runtime.NumGoroutine(); g > base {
		t.Fatalf("%d goroutines, baseline %d", g, base)
	}
}

func TestHedgeTimersAndGoroutinesDoNotLeak(t *testing.T) {
	clk := NewFakeClock()
	base := runtime.NumGoroutine()
	for i := 0; i < 1000; i++ {
		Hedge(context.Background(), clk, Request{Idempotent: true}, NewDeadline(clk.Now(), time.Hour), time.Second, nil, nil, (&fakeDown{}).call(""))
	}
	if clk.Pending() != 0 {
		t.Fatalf("%d hedge timers outlived the calls that completed early", clk.Pending())
	}
	settle(base)
	if g := runtime.NumGoroutine(); g > base {
		t.Fatalf("%d goroutines, baseline %d", g, base)
	}
}

// settle yields until the count is back at base: no sleeping, bounded.
func settle(base int) {
	for i := 0; i < 1_000_000 && runtime.NumGoroutine() > base; i++ {
		runtime.Gosched()
	}
}

func TestDeadlineHeaderIsClamped(t *testing.T) {
	now := time.Unix(5000, 0)
	tenHours := strconv.Itoa(10 * 3600 * 1000)
	if got := FromTimeoutHeader(now, tenHours, 30*time.Second).Remaining(now); got != 30*time.Second {
		t.Fatalf("a 10 hour request must be clamped to 30s, got %v", got)
	}
	if got := FromTimeoutHeader(now, "9223372036854775807", 30*time.Second).Remaining(now); got != 30*time.Second {
		t.Fatalf("an overflowing value must clamp, got %v", got)
	}
	if got := FromTimeoutHeader(now, "5000", 30*time.Second).Remaining(now); got != 5*time.Second {
		t.Fatalf("a value under the cap passes through, got %v", got)
	}
	if got := FromTimeoutHeader(now, "5000", 0).Remaining(now); got > 0 {
		t.Fatalf("no configured maximum fails closed, got %v", got)
	}
}

func TestRetryBudgetWithdrawInterleavedAtTheCheckNeverOverdraws(t *testing.T) {
	for round := 0; round < 2000; round++ {
		b := NewRetryBudget(1, 1)
		b.Deposit() // exactly one token
		var won atomic.Int64
		start := make(chan struct{})
		var wg sync.WaitGroup
		for i := 0; i < 2; i++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				<-start // both callers are released together, to meet at the check
				if b.Withdraw() {
					won.Add(1)
				}
			}()
		}
		close(start)
		wg.Wait()
		if won.Load() != 1 {
			t.Fatalf("round %d: %d callers spent the one token", round, won.Load())
		}
	}
}

func TestIdempotencyStorePanickingFnLeavesTheKeyFinished(t *testing.T) {
	clk := NewFakeClock()
	s := &IdempotencyStore{Clock: clk, TTL: time.Minute}
	func() {
		defer func() {
			if recover() == nil {
				t.Fatal("the panic must propagate")
			}
		}()
		s.Do("k", "fp", func() (any, error) { panic("boom") })
	}()
	ran := false
	if _, err := s.Do("k", "fp", func() (any, error) { ran = true; return 1, nil }); !errors.Is(err, ErrAbandoned) || ran {
		t.Fatalf("a key whose first request panicked must be finished with ErrAbandoned and must not run again: err=%v ran=%v", err, ran)
	}
	clk.Advance(2 * time.Minute)
	s.Do("other", "fp", func() (any, error) { return 1, nil })
	if s.Len() != 1 {
		t.Fatalf("the abandoned key must expire: %d keys held", s.Len())
	}
}

func TestIdempotencyStoreHungFnKeepsItsKeyUntilItFinishes(t *testing.T) {
	clk := NewFakeClock()
	o := &recObs{c: map[string]int{}}
	s := &IdempotencyStore{Clock: clk, TTL: time.Minute, MaxInFlight: 10 * time.Second, MaxEntries: 1, Obs: o}
	var calls atomic.Int32
	entered, release, done := make(chan struct{}), make(chan struct{}), make(chan struct{})
	go func() {
		s.Do("k", "fp", func() (any, error) { calls.Add(1); close(entered); <-release; return 7, nil })
		close(done)
	}()
	<-entered
	again := func() (any, error) { calls.Add(1); return 0, nil }
	if _, err := s.Do("k", "fp", again); !errors.Is(err, ErrKeyInUse) {
		t.Fatalf("inside its lifetime a running key is in use: %v", err)
	}
	clk.Advance(11 * time.Second)
	if _, err := s.Do("k", "fp", again); !errors.Is(err, ErrAbandoned) {
		t.Fatalf("past MaxInFlight duplicates are answered ErrAbandoned at once: %v", err)
	}
	if s.AbandonedRunning() != 1 {
		t.Fatalf("AbandonedRunning = %d, want 1", s.AbandonedRunning())
	}
	clk.Advance(5 * time.Minute) // far past the TTL while fn is STILL running: the key must not be evicted
	if _, err := s.Do("k", "fp", again); !errors.Is(err, ErrAbandoned) || calls.Load() != 1 {
		t.Fatalf("a running key is never evicted or reused: err=%v, fn invoked %d times (a second concurrent write)", err, calls.Load())
	}
	if _, err := s.Do("other", "fp", again); !errors.Is(err, ErrStoreFull) {
		t.Fatalf("a hung handler pins its slot under MaxEntries: %v", err)
	}
	close(release)
	<-done // fn returned: finish ran
	if s.AbandonedRunning() != 0 {
		t.Fatalf("AbandonedRunning = %d after finish", s.AbandonedRunning())
	}
	if v, err := s.Do("k", "fp", again); err != nil || v != 7 || calls.Load() != 1 {
		t.Fatalf("after finish the real outcome is returned, TTL not yet over: v=%v err=%v calls=%d", v, err, calls.Load())
	}
	clk.Advance(2 * time.Minute) // TTL counted from finish
	if _, err := s.Do("k", "fp", again); err != nil || calls.Load() != 2 {
		t.Fatalf("only after the TTL from finish may the key be reused: err=%v calls=%d", err, calls.Load())
	}
}

func TestDeadlineHeaderStrictSharedVectors(t *testing.T) {
	raw, err := os.ReadFile("../vectors/timeout_header.json")
	if err != nil {
		t.Fatal(err)
	}
	var v struct {
		MaxMs int64 `json:"max_ms"`
		Cases []struct {
			H   string `json:"h"`
			Rep int    `json:"rep"`
			Ms  int64  `json:"ms"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(raw, &v); err != nil || len(v.Cases) < 20 {
		t.Fatalf("vectors: %v (%d cases)", err, len(v.Cases))
	}
	now := time.Unix(5000, 0)
	for _, c := range v.Cases {
		h := c.H
		if c.Rep > 0 {
			h = strings.Repeat(c.H, c.Rep)
		}
		got := FromTimeoutHeader(now, h, time.Duration(v.MaxMs)*time.Millisecond).Remaining(now)
		if got != time.Duration(c.Ms)*time.Millisecond {
			t.Errorf("header %.24q (x%d): got %v, want %dms", c.H, c.Rep, got, c.Ms)
		}
	}
}
