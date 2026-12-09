# Idempotency keys for retried writes

Code: `go/idempotency.go`, `py/resilience/idempotency.py`. Proven by: `keyed_write_retried_with_one_key_executes_once`, `idempotency_store_rules`, `non_idempotent_never_retried`, `idempotency_store_evicts_expired_on_insert`, `idempotency_store_cap_refuses_new_keys_not_live_ones`, `idempotency_store_panicking_fn_leaves_the_key_finished`, `idempotency_store_hung_fn_keeps_its_key_until_it_finishes`.

## When to use
Any write that a client may retry (a payment, an order, a transfer). The client mints ONE key per logical operation and sends the same key on every attempt; the server runs the first request with a key and returns the stored outcome to every duplicate. That is what makes a retry after a lost response safe: the write committed, only the answer was lost.

## When NOT to use
Not for naturally idempotent operations (a PUT of a full value, a read): the flag `idempotent` already says so and a key only adds state. Not with a key minted per ATTEMPT (it protects nothing: each retry is a new operation). Not with a key derived from the content when two genuine identical operations are legal (two coffees).

## The parameter that matters
The server's TTL for stored keys: it must outlive the client's longest retry window including any queue or dead-letter replay, otherwise a late retry runs the write twice. Hours to days is usual for payments. The fingerprint check (same key, different request is refused) catches a client bug that reuses a key.

## What it does not cover
A first request that panics is recorded as failed (`ErrAbandoned`, effect unknown) and expires after the TTL; one that hangs past `MaxInFlight` is answered `ErrAbandoned` but its key is NEVER evicted or reused while it is still running (that would run the write twice at once), so a handler that hangs for good pins one `MaxEntries` slot: watch `resilience_idempotency_abandoned_running`. Memory: the reference evicts expired keys on every call (expiry-ordered heap) and refuses NEW keys at `MaxEntries` with `ErrStoreFull`, never evicting a live one (that would re-open a duplicate write); size the cap as rate x TTL. A duplicate that arrives while the first is still running (refused with `ErrKeyInUse`, the client retries later); the store itself surviving a crash (the reference is in memory: a real store must commit the key and the effect in ONE transaction, or you re-create the gap); effects outside your store (an email already sent).

## Source
Brandur Leach, "Implementing Stripe-like Idempotency Keys in Postgres" and Stripe's API documentation on idempotent requests; the IETF draft "The Idempotency-Key HTTP Header Field".
