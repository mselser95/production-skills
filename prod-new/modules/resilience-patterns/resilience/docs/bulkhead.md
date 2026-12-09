# Bulkhead (concurrency limit)

Code: `go/bulkhead.go`, `py/resilience/bulkhead.py`. Proven by: `bulkhead_never_exceeds_max`, `bulkhead_refuses_when_full_and_no_queue`, `bulkhead_queues_then_admits_and_bounds_the_queue`, `bulkhead_queue_wait_ends_at_deadline`, `bulkhead_timers_stopped_when_admitted_early`.

## When to use
One bulkhead per dependency, so that one slow dependency can occupy only its own share of threads or connections and cannot starve calls to the healthy ones. Policy is explicit: `queue = 0` refuses at once when full (right for latency-sensitive work: fail fast and let the caller decide); `queue = N` lets N callers wait, bounded by their own deadline (right for short bursts).

## When NOT to use
A queue is not free capacity: a long queue turns overload into latency and the caller times out anyway while the work still runs. If you cannot say how long a queued request waits, use `queue = 0`. Do not share one bulkhead across unrelated dependencies, that defeats it.

## The parameter that matters
`max`: by Little's law, concurrency = arrival rate x latency. Size it from the dependency's normal latency with headroom (for 200 calls/s at 50 ms, 10 are in flight; 20 to 30 is a sane limit), NOT from the pool size you happen to have. Too high and it never trips; too low and it refuses healthy traffic.

## What it does not cover
It limits how many calls are out, not how slow they are (the deadline does that); it does not protect the dependency from a fleet, since the limit is per process; it does not shed work already admitted.

## Source
Michael Nygard, "Release It!" (the bulkhead pattern, named for ship compartments); Little's law for the sizing.
