# Write-behind with a bounded queue

A write is acknowledged from the cache and queued; a flush writes the queue to the origin later. This pattern loses acknowledged writes on a crash and is not the default: prefer an outbox where durability matters.

Reference subject: `write_behind`. Vectors: `patterns/vectors/write_behind.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [wb.a] The queue is bounded by distinct keys. A write for a new key when the queue is full is REFUSED to its caller (`queue_full`), never dropped silently.
2. [wb.b] One entry per key: later writes to a queued key replace its value and keep its place and its enqueue time, so the origin sees the last value once and a key's writes are never reordered. Keys flush in first-enqueue order.
3. [wb.c] Flushes run at scheduled times, at most ONE BATCH (`flush_batch` keys) per `flush_interval_ms`: a flush is due at max(enqueue time of the oldest REMAINING entry + interval, previous flush + interval). A clock that jumps runs every flush due inside the jump; a partial flush does not restart the age of the entries left behind.
4. [wb.d] A failed origin write keeps the entry queued and the next scheduled flush retries it. The entry is removed only after the origin accepted it.
5. [wb.e] LOSS WINDOW, stated: a write that finds D entries ahead of it reaches the origin after at most interval + ceil(D / batch) * interval. A crash loses every write still queued, and the number lost is observable (`lost_writes`). Persisting the queue is the only way to remove this window and is not modelled here.
6. [wb.f] Reads see the acknowledged value from the cache before the flush. If that cache entry is evicted first, a read goes to the origin, sees the OLD row and re-caches it: the new value is then invisible to reads until that entry's TTL, even after the flush (vector `write_behind.evicted-entry-reads-the-old-row-until-the-ttl`). Do not use this pattern where that matters.

## Failure modes

- Unbounded queue: memory grows without limit when the origin is slow, and the loss window grows with it.
- Dropping an entry when its flush fails: an acknowledged write disappears with no crash.
- No coalescing: the origin takes every intermediate value.
- Flushing before the interval: the batching the pattern exists for is gone.
- Age restarted by a partial flush: with a backlog the entries left behind wait longer than the stated window.
- Newest-first flush: a key's older write can land after its newer one on a retry.

## Bound

Loss window = interval + ceil(depth / batch) * interval of acknowledged writes on a crash, plus any time flushes keep failing. There is no staleness bound: the origin lags the cache by up to that window.

## Vectors

- `write_behind.queue-bound-rejects-with-backpressure`: the queue holds at most max_queue keys; the next distinct key is refused to its caller, not dropped
- `write_behind.same-key-writes-coalesce`: three writes to one key are one queue entry and one origin write carrying the last value
- `write_behind.not-flushed-before-the-interval`: nothing reaches the origin before the flush interval has passed: this is the loss window
- `write_behind.origin-failure-keeps-the-entry-for-the-next-flush`: a failed flush loses nothing: the entry stays queued and the next interval retries it
- `write_behind.crash-loses-exactly-the-unflushed-writes`: a crash loses the writes still in the queue and no others; the count is observable
- `write_behind.read-sees-the-acknowledged-write`: before the flush the cache already answers with the acknowledged value
- `write_behind.backlog-drains-one-batch-per-interval`: with a batch of 1 a backlog of 3 reaches the origin at one, two and three intervals, in first-enqueue order
- `write_behind.crash-at-the-bound-loses-the-remaining-backlog`: one tick before the second flush is due, a crash loses the two writes still queued and the number is observable
- `write_behind.big-tick-does-not-delay-the-drain`: flushes happen at their scheduled times however the clock is advanced: 1500 then 500 equals 2000
- `write_behind.partial-flushes-keep-order-and-coalescing`: across partial flushes a coalesced key keeps its place and its original age, a re-enqueued key goes to the back, and each key is written once per entry
- `write_behind.evicted-entry-reads-the-old-row-until-the-ttl`: FAILURE MODE, stated: if the cache entry is evicted before the flush, a read returns the old row and re-caches it, so the new value is invisible until that entry's TTL even after the flush
