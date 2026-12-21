Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`cargo test --offline`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket PLT-233. When the upstream blips, every client of ours retries on the same fixed 100 ms beat and hits it together again. Add `retry_jittered` to `src/lib.rs` (the old `retry` stays for the callers that still use it): exponential backoff with full jitter, and honest handling of fatal errors. Its signature is `retry_jittered<T>(policy: &Policy, jitter: &mut dyn Jitter, sleeper: &mut dyn Sleeper, op: &mut dyn FnMut(u32) -> Result<T, CallError>) -> Result<T, RetryError>`, with a new public trait `Jitter { fn below(&mut self, upper_ms: u64) -> u64; }` (implementations return a value in `0..=upper_ms`; production code will back it with a random source, tests script it) and a new `RetryError::InvalidPolicy` variant. `CallError`, `Policy`, `Sleeper`, `ThreadSleeper` and `retry` stay as they are.
- A policy with `max_attempts == 0`, a zero `base`, or `cap < base` is `Err(RetryError::InvalidPolicy)` and `op` is never called.
- After attempt `n` (counting from 1) fails with `CallError::Retryable`, and another attempt is still allowed, ask the jitter exactly once for `upper = min(cap, base * 2^(n-1))`, computed in whole milliseconds and without overflowing however large `n` gets, and sleep for the `Duration` of whatever it returns, in milliseconds.
- If that failure carried `retry_after: Some(d)`, wait at least `d`: sleep for the larger of `d` and the jittered value. `d` is not limited by `cap`. The jitter is still asked exactly once for that retry.
- `CallError::Fatal(msg)` stops at once with `Err(RetryError::Fatal(msg))`: no sleep, no further attempt, no jitter call.
- When the last allowed attempt fails, return `Err(RetryError::Exhausted { attempts })` without sleeping after it.
- A success returns `Ok` straight away.

Existing tests must keep passing.
