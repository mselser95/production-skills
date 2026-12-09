# Circuit breaker

Code: `go/breaker.go`, `py/resilience/breaker.py`. Proven by: `breaker_opens_after_threshold`, `breaker_success_resets_the_count`, `breaker_refuses_fast_while_open`, `breaker_half_opens_then_closes`, `breaker_failed_probe_reopens_for_a_full_cooldown`, `breaker_admits_one_probe_only`.

## When to use
In front of a dependency whose failure is slow (timeouts, hung connections): after `Threshold` consecutive failures the breaker opens and refuses at once for `Cooldown`, so callers stop queueing behind a dead dependency and the dependency gets quiet to recover. After the cooldown ONE probe goes; success closes, failure re-opens for a full cooldown.

## When NOT to use
Not as the only protection: it reacts after the failure, so the first `Threshold` calls still pay the timeout (the deadline and the bulkhead cover that window). Not on a call whose failures are the request's fault (pass `counts` so a 4xx does not trip it). Not per instance of a load-balanced dependency unless you want one bad instance to remove itself: a breaker on the whole service hides a healthy majority behind one bad node.

## The parameter that matters
`Cooldown`: how long a broken dependency typically needs. Too short and the probes themselves are load on a recovering service; too long and you refuse a dependency that is healthy again. Start at 10 to 30 s. `Threshold` matters less: consecutive failures is the simplest honest signal; a failure RATE over a window is the usual refinement for high-volume calls and is not implemented here.

## What it does not cover
Slow-but-successful responses (the breaker sees them as healthy: bound them with the deadline); the cost of refusing, which is an error to the user (decide the fallback: a cached value, a degraded answer); partial failure by tenant or route when the breaker is keyed too coarsely.

## Source
Michael Nygard, "Release It!" (the circuit breaker stability pattern and its three states); Martin Fowler's bliki entry "CircuitBreaker".
