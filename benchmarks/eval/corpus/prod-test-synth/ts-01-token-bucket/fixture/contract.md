# bucket.py contract

- TB-1: the token count never exceeds `capacity`, however long the bucket sits idle.
- TB-2: elapsed time adds `elapsed * refill_per_sec` tokens (capped by TB-1), read from the injected clock only.
- TB-3: a refused `try_take(n)` returns False and consumes nothing.
- TB-4: `try_take(n)` with n larger than `capacity` is refused (returns False, no exception).
- TB-5: `try_take(n)` succeeds when exactly n tokens are available.
