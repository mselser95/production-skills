# resilience-patterns: the client-side resilience patterns as small tested references

The cache modules ship servers; `cache-patterns` ships what a SERVICE does with a cache. This module is the same idea for calling a dependency that can be slow or down: seven patterns, a reference in Go and in Python (standard library only, no pinned dependency), tests that drive a fake clock and a fake downstream (no sleeps, no network), three alerts with promtool tests, and one README per pattern. It is a library with no runtime unit (`unit_kind` is `none`): the files land at `resilience/` and `scripts/` of the repository that adopts it. Copy the reference into the service's own package; it is a reference to adapt, not a dependency to import.

| pattern | doc | decision it supports |
|---|---|---|
| timeouts with deadline propagation | `docs/deadline.md` | every outbound call has a budget no larger than its caller's remainder |
| retries: backoff, full jitter, retry budget | `docs/retry.md` | retry transient failures without amplifying an outage |
| circuit breaker | `docs/breaker.md` | stop calling a dependency that is failing slowly |
| bulkhead | `docs/bulkhead.md` | one dependency cannot take the whole service's capacity |
| load shedding | `docs/shed.md` | refuse early what cannot be finished |
| idempotency keys | `docs/idempotency.md` | make a retried write safe |
| hedged requests | `docs/hedge.md` | cut the tail of idempotent reads |

How they compose, outermost first: deadline, then retry (with its budget), then hedge (reads only), then breaker, then bulkhead, then the call. Retry sits OUTSIDE the breaker so an open circuit ends the retries (it is never retried), and the bulkhead sits closest to the call so it counts real concurrency.

## What is proven, and where
`properties.tsv` lists 29 properties. Each is one test in `go/resilience_test.go` (`Test<CamelCase>`) and one in `py/tests/test_resilience.py` (`test_<snake_case>`), the same name in both. The tests use `FakeClock` (`go/env.go`, `py/resilience/env.py`): `Sleep` advances time and records the wait, `After` fires on `Advance`, and a test that must wait for a goroutine waits on `WaitTimers`, never on the wall clock. Only `env.go` / `env.py` touch the real clock or the real random source.

## Observability
`observability/alerts.yml` and its promtool tests `observability/alerts.test.yml`: `ResilienceBreakerOpenRate`, `ResilienceRetryRatio`, `ResilienceShedRate`, over the counters in `go/metrics.go` (identical names in `py/resilience/metrics.py`). Run them with the pinned Prometheus image (the digest `db-cassandra` pins): `promtool check rules` then `promtool test rules`.

## Checks
`scripts/resilience-patterns-check.sh` (static rules, `FAIL <RULE>:` lines, final `resilience-patterns-check: FAIL <N>`) and `scripts/tests/resilience-patterns-selftest.sh` (every rule broken once in a scratch copy and required to go red, the Go and Python suites run, and each reference behaviour mutated and required to turn a named test red). The selftest runs the suites with whatever `go` and `python3` are on PATH, so run it inside the CI image (`ps-ci`), never on the host. `service-go` and `service-python` pin no test image of their own.
