package resilience

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"time"
)

var (
	ErrRetryBudgetExhausted = errors.New("resilience: retry budget exhausted")
	ErrCircuitOpen          = errors.New("resilience: circuit open")
	ErrBulkheadFull         = errors.New("resilience: bulkhead full")
	ErrShed                 = errors.New("resilience: shed")
)

// Request describes the logical operation, not an attempt. A retry of a non-idempotent write is safe only with a key the server
// de-duplicates on (idempotency.go); the key is minted ONCE per logical operation and reused on every attempt.
type Request struct {
	Idempotent     bool
	IdempotencyKey string
}

// mayRetry is the single gate every retry site consults.
func mayRetry(req Request) bool { return req.Idempotent || req.IdempotencyKey != "" }

// Call is one attempt against the downstream. It receives the attempt's own deadline.
type Call[T any] func(ctx context.Context, dl Deadline) (T, error)

// RetryBudget caps retries at a fraction of traffic: each first attempt deposits `ratio` of a token, each retry withdraws one.
// Safe for concurrent use: a budget is shared by every caller of a dependency, and an unsynchronised Withdraw lets concurrent callers overdraw it.
type RetryBudget struct {
	ratio, max float64
	mu         sync.Mutex
	tokens     float64
}

func NewRetryBudget(ratio, max float64) *RetryBudget { return &RetryBudget{ratio: ratio, max: max} }

func (b *RetryBudget) Deposit() {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.tokens += b.ratio; b.tokens > b.max {
		b.tokens = b.max
	}
}

func (b *RetryBudget) Withdraw() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

type RetryPolicy struct {
	MaxAttempts int           // total attempts including the first; <1 means 1
	Base, Cap   time.Duration // backoff ceiling for attempt n is min(Cap, Base*2^n)
	PerTry      time.Duration // budget asked of each attempt, clipped to what the parent has left
	Budget      *RetryBudget  // nil means no budget: only for tests that isolate other properties
	Rand        func() float64
	Retryable   func(error) bool // nil means DefaultRetryable
	Obs         Observer
	Dependency  string
}

// Backoff is "full jitter": uniform in [0, min(Cap, Base*2^attempt)). r is the uniform draw in [0,1).
func Backoff(p RetryPolicy, attempt int, r float64) time.Duration {
	ceil := p.Cap
	if attempt < 62 {
		if c := p.Base << uint(attempt); c > 0 && c < ceil {
			ceil = c
		}
	}
	return time.Duration(r * float64(ceil))
}

// DefaultRetryable never retries the library's own refusals: retrying a shed or open-circuit answer is the amplification this module exists to stop.
func DefaultRetryable(err error) bool {
	for _, e := range []error{ErrCircuitOpen, ErrBulkheadFull, ErrShed, ErrDeadlineExceeded, ErrRetryBudgetExhausted, context.Canceled} {
		if errors.Is(err, e) {
			return false
		}
	}
	return true
}

func Retry[T any](ctx context.Context, clock Clock, p RetryPolicy, req Request, dl Deadline, call Call[T]) (T, error) {
	var zero T
	max := p.MaxAttempts
	if max < 1 {
		max = 1
	}
	retryable := p.Retryable
	if retryable == nil {
		retryable = DefaultRetryable
	}
	if p.Budget != nil {
		p.Budget.Deposit()
	}
	inc(p.Obs, MetricCalls, p.Dependency)
	for attempt := 0; attempt < max; attempt++ {
		child, err := dl.Child(clock.Now(), p.PerTry)
		if err != nil {
			return zero, err
		}
		v, err := call(ctx, child) // resilience:outbound deadline=child
		if err == nil {
			return v, nil
		}
		// resilience:retry-site
		if attempt+1 >= max || !mayRetry(req) || !retryable(err) {
			return zero, err
		}
		if p.Budget != nil && !p.Budget.Withdraw() {
			inc(p.Obs, MetricRetryDenied, p.Dependency)
			return zero, fmt.Errorf("%w: %w", ErrRetryBudgetExhausted, err)
		}
		wait := Backoff(p, attempt, p.Rand())
		if wait >= dl.Remaining(clock.Now()) {
			return zero, err // sleeping past the deadline only delays the same failure
		}
		inc(p.Obs, MetricRetries, p.Dependency)
		clock.Sleep(wait)
	}
	return zero, ErrDeadlineExceeded
}
