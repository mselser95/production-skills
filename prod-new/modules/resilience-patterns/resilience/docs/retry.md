# Retries: exponential backoff, full jitter, a retry budget

Code: `go/retry.go`, `py/resilience/retry.py`. Proven by: `backoff_within_bounds`, `backoff_is_jittered`, `retry_sleeps_the_jittered_backoff`, `retry_budget_caps_retries`, `retry_budget_exhausted_is_reported`, `retry_does_not_retry_own_refusals`, `non_idempotent_never_retried`, `retry_budget_concurrent_withdraw_never_overdraws`, `retry_budget_withdraw_interleaved_at_the_check_never_overdraws`, `metrics_emitted` (the counters the alerts read).

## When to use
A call that fails for reasons that go away on their own (a dropped connection, a 503 from a restarting instance, a timeout on a healthy dependency) AND is safe to repeat: the request is marked idempotent, or carries an idempotency key (`idempotency.md`). The wait before attempt n is uniform in `[0, min(cap, base * 2^n))`: "full jitter", so a crowd of clients that failed together does not return together.

## When NOT to use
Never on a saturated or failing dependency without a budget: every client multiplies the load by the attempt count, the dependency gets slower, more calls time out, more retry. That is the amplification that turns a blip into an outage. Never on a non-idempotent write without a key. Never on this library's own refusals (open circuit, bulkhead full, shed): they mean "stop sending". Never inside every layer: retry at ONE layer, because three layers of 3 attempts is 27 calls.

## The parameter that matters
The retry budget ratio. Each first attempt earns `ratio` of a token and each retry spends a whole one, so retries stay at or under `ratio` of traffic however long the outage lasts. Start at 10 %: that rescues the ordinary blip (a few failures in a hundred) and is a rounding error on a dependency that is down. `MaxAttempts` is secondary (3 is usual); `Cap` should be a fraction of the deadline.

## What it does not cover
The budget is shared state and is guarded by a lock: every type in the module is safe for concurrent use (Go: `go test -race`). A dependency that is slow for everyone (retries cannot fix it, the budget only limits the damage); a failure that is the request's fault (a 400 is retryable only if you say so: pass `Retryable`); correlated failures across the retry window. The budget here is per process: a fleet of 1000 processes each at 10 % is still 10 % in total, but a fleet-wide cap needs a shared signal.

## Source
Marc Brooker, "Exponential Backoff And Jitter" (AWS Architecture Blog, 2015): the simulation comparing no jitter, equal jitter and full jitter, which is why this is full jitter. Retry budgets: the Google SRE book (per-client retry budget in the chapter on handling overload) and the Finagle `RetryBudget`. The amplification argument: the AWS Builders' Library article "Timeouts, retries and backoff with jitter".
