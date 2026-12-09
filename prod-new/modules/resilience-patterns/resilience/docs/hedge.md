# Hedged requests

Code: `go/hedge.go`, `py/resilience/hedge.py`. Proven by: `hedge_only_for_idempotent_requests`, `hedge_fires_after_delay_and_cancels_loser`, `hedge_not_launched_when_primary_answers_first`, `hedge_respects_its_budget`, `hedge_timers_and_goroutines_do_not_leak`.

## When to use
Idempotent READS whose latency has a long tail you cannot fix at the source (one slow replica, a garbage-collection pause) and where the dependency has spare capacity. If the first request has not answered after `delay`, send a second to another replica, take the first answer, cancel the other. It buys tail latency, not availability.

## When NOT to use
Never on a write, and a key is NOT enough: the two copies run at the same time, so they would race (this module hedges only `Idempotent`). Never on a dependency with no spare capacity: hedging adds load (about `1 - quantile` of calls, 5 % at a p95 delay) and an overloaded dependency answers slower, which fires more hedges. Never without the deadline and a budget. Not on failure: a request that failed before the delay is a retry's job.

## The parameter that matters
`delay`: the dependency's p95 (or p99) latency, so only the slowest few percent are duplicated. Below p50 you double the traffic for little gain; above p99 nothing fires. Re-measure it: a fixed delay drifts out of date.

## What it does not cover
Slowness that is shared by all replicas (the second copy is slow too); the work the cancelled loser already did (it must honour cancellation to free its slot); a dependency that cannot cancel.

## Source
Jeffrey Dean and Luiz Andre Barroso, "The Tail at Scale" (Communications of the ACM, 2013): hedged requests and tied requests, and the observation that a small extra load removes most of the tail.
