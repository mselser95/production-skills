# Timeouts with deadline propagation

Code: `go/deadline.go`, `py/resilience/deadline.py`. Proven by: `deadline_child_never_exceeds_parent`, `deadline_shrinks_across_retries`, `deadline_header_round_trip_never_extends`, `deadline_header_is_clamped`, `deadline_header_strict_shared_vectors`.

## When to use
Every outbound call, with no exception. A call with no deadline holds a thread, a connection and a caller's patience for as long as the other side likes. The deadline is ONE absolute instant set at the edge; every hop derives its own budget as `min(what I want, what my caller has left)` and passes the remainder on (a header carrying whole milliseconds, rounded down).

## When NOT to use
Nowhere as an optimisation target: do not set the edge deadline from the average latency. Do not give a child call MORE than its parent has left "to be safe": the answer arrives to a caller that already left.

## The parameter that matters
The edge budget. Set it from the slowest answer a user will still wait for, not from the dependency's p99. Per-try budgets (`PerTry`) are then a fraction of it so that two attempts fit: with a 1 s edge budget and a 400 ms per-try, a retry still has room.

## What it does not cover
The header is attacker-controlled and parsed strictly (plain ASCII digits only, the same accepted set in Go and Python, `vectors/timeout_header.json`; a run of more than 18 significant digits clamps without being converted): `FromTimeoutHeader` takes a MAXIMUM and clamps to it (a request asking for 10 hours must not hold a slot that long), and fails closed when none is configured. A deadline stops the CALLER waiting, it does not stop the callee working: the server must check the propagated budget (`shed.md`) or the work continues unseen. Clock skew between hosts is avoided by sending a remaining duration, not an instant; the duration loses the network transit time, which is why the header rounds down and the receiver should subtract a margin.

## Source
The gRPC deadline-propagation guidance (deadlines are absolute, children inherit the remainder); Google's SRE book, chapter on cascading failures (set deadlines, check them on the server).
