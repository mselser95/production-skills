# Load shedding

Code: `go/shed.go`, `py/resilience/shed.py`. Proven by: `shed_overload`, `shed_deadline_that_cannot_be_met`.

## When to use
On the SERVER, at the door, before any real work. Refuse a request cheaply when you would fail it anyway: more than `Limit` already in flight ("overload") or less deadline left than the fastest possible answer ("deadline": the caller will have left by the time you finish). A fast refusal keeps latency flat for the requests you do accept; accepting everything makes everything slow and then everything fails.

## When NOT to use
Not as a substitute for capacity planning: sustained shedding means you are under-provisioned or a caller is storming (see the alert). Not without telling callers it is a shed: callers must treat it as "do not retry now" (this module's retry never retries `ErrShed`). Not with a limit measured in requests per second when the cost per request varies a lot: limit concurrency, which tracks the work.

## The parameter that matters
`Limit` (in-flight cap): find it by load test as the point where latency starts to climb, then set it just below. `MinService`: the p50 of a successful response; a request with less than that left cannot succeed.

## What it does not cover
Which request to drop (this is arrival-order, not priority: add priority classes when some traffic must survive); the retry storm that arrives AFTER a shed if callers do not honour it; overload that builds before the limit (CPU, memory, a slow database behind the handler).

## Source
The AWS Builders' Library article "Using load shedding to avoid overload"; the Google SRE book chapters on handling overload and cascading failures.
