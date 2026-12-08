# Write-behind with a bounded queue

A write is acknowledged from the cache and queued; a flush writes the queue to the origin later. This pattern loses acknowledged writes on a crash and is not the default: prefer an outbox where durability matters.

Reference subject: `write_behind`. Vectors: `patterns/vectors/write_behind.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. The queue is bounded by distinct keys. A write for a new key when the queue is full is REFUSED to its caller (`queue_full`), never dropped silently.
2. One entry per key: later writes to a queued key replace its value, so the origin sees the last value once, and per-key order is trivially kept. Different keys flush in first-enqueue order.
3. A flush happens when the oldest queued write is as old as the flush interval. Nothing reaches the origin earlier.
4. A failed origin write keeps the entry queued and the next flush retries it. The entry is removed only after the origin accepted it.
5. LOSS WINDOW, stated: a crash loses every write still in the queue, that is the writes of at most one flush interval plus any time flushes keep failing. The number lost is observable (`lost_writes`).
6. Reads see the acknowledged value from the cache before the flush; if the cache entry is evicted before the flush, a read goes to the origin and sees the old row. Do not use this pattern where that matters.

## Failure modes

- Unbounded queue: memory grows without limit when the origin is slow, and the loss window grows with it.
- Dropping an entry when its flush fails: an acknowledged write disappears with no crash.
- No coalescing: the origin takes every intermediate value.
- Flushing before the interval: the batching the pattern exists for is gone.

## Bound

Loss window = flush interval (plus failed-flush time) of acknowledged writes on a crash. There is no staleness bound: the origin lags the cache by up to that window.

## Vectors

- `write_behind.queue-bound-rejects-with-backpressure`: the queue holds at most max_queue keys; the next distinct key is refused to its caller, not dropped
- `write_behind.same-key-writes-coalesce`: three writes to one key are one queue entry and one origin write carrying the last value
- `write_behind.not-flushed-before-the-interval`: nothing reaches the origin before the flush interval has passed: this is the loss window
- `write_behind.origin-failure-keeps-the-entry-for-the-next-flush`: a failed flush loses nothing: the entry stays queued and the next interval retries it
- `write_behind.crash-loses-exactly-the-unflushed-writes`: a crash loses the writes still in the queue and no others; the count is observable
- `write_behind.read-sees-the-acknowledged-write`: before the flush the cache already answers with the acknowledged value
