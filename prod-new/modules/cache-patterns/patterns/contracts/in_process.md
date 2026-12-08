# In-process cache

A bounded map inside one process: the fastest cache and the one with the least to say about the others. Each process has its own copy, so every question about a fleet is a question about copies that may disagree.

Reference subject: `in_process_cache`. Vectors: `patterns/vectors/in_process.json`. Reading the vectors: `patterns/vectors/SCHEMA.md` ("The materialized_view and in_process patterns"). The reference is `patterns/ref/inproc.py`: caches ("nodes") that share an origin and nothing else, an injected clock, and concurrency written out as a schedule of steps (`start_get`, `complete_load`); no thread, no sleep.

## Contract

1. [ip.a] The map is bounded by entry count AND by total weight (`max_entries`, `max_weight` with a `weigher`); a cache with no bound is refused. The eviction policy is least recently used: a hit or a store makes the key the most recent; after an insert, while the count or the weight is over its bound, entries that are already past their expiry are removed first, then the least recently used live entry. An entry whose own weight exceeds the whole weight bound is never admitted: the caller gets the loaded value and nothing is stored. (A frequency-aware admission is a different policy and is not specified here.)
2. [ip.b] Entries expire by time on an injected clock: an entry is live strictly before its deadline and gone at it. Expire-after-write fixes the deadline at write time plus `ttl_ms` and reads never move it. Expire-after-access moves the deadline to now plus `ttl_ms` on every hit, and is refused unless an absolute `max_age_ms` caps the entry's total life from its write.
3. [ip.c] Loading is single-flight per key: callers that miss a key whose load is in flight join it; one loader run answers all of them. A loader failure is delivered to every waiter and is NOT cached, so the next read loads again (an absent key is a normal result, a failure is not). Only with negative caching and `cache_failures` configured is a failure kept, for `negative_ttl_ms` and inside the negative bound. A slow load of one key never delays another key.
4. [ip.d] Each process has its own copy. An invalidation clears the process that makes it; peers keep serving until their entry expires. A broadcast to peers is at most once: if the message is lost the peer is stale for the rest of its entry's ttl, so `ttl_ms` is the fleet's staleness bound, and the broadcast only shortens it when it arrives. The shared tier, the shorter L1 ttl and the bus are specified in `contracts/two_tier.md`; this contract adds nothing to them.
5. [ip.e] The cache hands every caller its own copy and stores its own copy (copy on store and on read): a caller may change what it receives and nobody else sees it. Sharing the stored value (`copy: none`) is a stated failure mode, acceptable only for values the program makes immutable by construction.
6. [ip.f] Key cardinality is bounded even when keys come from user input: keys are normalised before lookup (so spelling variants share one entry), a key over `max_key_len` is loaded and never stored, and negative entries live in their own bounded budget (`max_negative_entries`, oldest replaced first) so a stream of absent keys cannot push real entries out; negative caching without that budget is refused.
7. [ip.g] Metrics, per cache: hits, misses, loads, load failures, joined callers, rejected (too heavy), fills refused by the fence (`fill_refused`), bypassed (key too long), negative hits, evictions by cause (capacity, expired, explicit) and the gauges size, weight, negative entries and fence entries (`fence_entries`). `fill_refused` counts a completed load that the fence stopped from storing something it would otherwise have stored: a value, a negative entry when negative caching is on, or a failure when `cache_failures` is on; a detached load that failed, or found nothing with negative caching off, had nothing to store and counts as nothing, and so does a load that was never going to be stored (a key over `max_key_len`). `fence_entries` is the number of loads in flight that an invalidation has detached and that have not completed; it is 0 when none is. A miss that joins a load counts as a miss and a join, not a load.
8. [ip.h] A load in flight is fenced against an invalidation of its key. The loader reads the origin when the load starts, so a load that started before an invalidation holds a value that invalidation meant to remove. An invalidation DETACHES the load in flight for its key (and only that key; a hit, a miss, an expiry, an eviction or an invalidation of another key detaches nothing): the callers already waiting on it still get the value it loaded, it stores nothing when it completes, and a caller arriving after the invalidation starts a NEW load, which reads the origin after the write, instead of joining the old one. The fence is a flag on the flight record, so no per-key state outlives a load (the cache metrics report `fence_entries`, the detached loads still running, which is 0 when none is). Requirements: (1) a write commits to the origin FIRST and invalidates SECOND, the same order as the aside contract's delete after commit (`contracts/aside.md`): invalidating first lets a load that starts in between read the old row, which nothing fences (a failure-mode vector shows it); (2) the origin must give read-your-writes to the loader: a load that starts after the invalidation and reads a pre-commit value from a lagging replica is stale whatever the fence does (NOT modelled here; a requirement on the origin). The idea is the lease of the aside contract (a fill is accepted only while the situation at the miss still holds), not restated. An implementation without the fence (`fill_fence: none`) stores the stale value, and it is then stale for at most `ttl_ms` (no ttl, no bound: the reference refuses that configuration). An eviction of OTHER keys for capacity while a load runs does not fence it: the load still stores its entry when it completes; the fence is for invalidations only (what the model leaves out is listed under "Not proven").

## Store requirements

process memory; no store. No cache-redis function applies: nothing here is shared, so there is no atomic store primitive to name and no network round trip. What the process provides is memory that is lost at restart and a copy per process.

## Failure modes

- No bound, or a bound on count only: one large value, or a stream of keys, takes the process's memory.
- Eviction that ignores a hit (first in, first out): the hottest key is the first to go.
- Expire-after-access with no absolute cap: a key read more often than its ttl never refreshes from the source.
- No single flight: a popular key that expires sends one load per caller to the origin at the same instant.
- A failed load cached as a not-found: an outage becomes a long run of wrong answers.
- Treating an invalidation as fleet-wide: a lost or never-sent message leaves peers serving the old value for the whole ttl.
- Returning the stored object: one caller's edit appears in every later read.
- A load that reads the origin, then an invalidation, then a fill: the invalidated value comes back and stays for the whole ttl.
- Caching by raw user input: spelling variants and probing keys fill the map.

## Bound

Staleness across a fleet: at most `ttl_ms` of the entry in each process (broadcast lost or absent), bounded earlier by a delivered broadcast. Memory: at most `max_entries` entries and `max_weight` weight (negative entries inside the same count, at most `max_negative_entries`). A fill racing an invalidation: refused by the fence (and a caller arriving after the invalidation gets the new load), or at most `ttl_ms` without it. Loader runs per key per expiry: one per process.

## Vectors

- `in_process.least-recently-used-entry-is-evicted-first`: with room for three entries, a hit moves its key to the most recent end, so the next insert evicts the key nobody touched
- `in_process.a-weight-bound-evicts-until-the-total-fits`: with a weight bound of 10, inserting a 4-weight entry beside two 4-weight entries evicts the least recent one; a 6-weight insert evicts again until the total is at most 10
- `in_process.an-entry-heavier-than-the-bound-is-never-admitted`: a value heavier than the whole weight bound is returned to the caller and not stored; it evicts nothing
- `in_process.expired-entries-go-before-live-ones`: when an insert goes over the bound, entries already past their expiry are removed first; a live entry that is merely older is kept
- `in_process.expire-after-write-ignores-reads`: with expire-after-write a read does not extend the life: the entry expires at write time plus ttl however often it is read
- `in_process.expire-after-access-extends-on-every-read`: with expire-after-access each hit pushes the deadline to now plus ttl: an entry read every 60 ms outlives its first ttl, and dies a full ttl after its last read
- `in_process.expire-after-access-is-capped-by-an-absolute-age`: a sliding entry never lives past its write time plus max_age_ms, however often it is read
- `in_process.expire-after-access-without-an-absolute-age-is-refused`: a sliding expiry with no absolute cap is refused at construction: a hot key would never expire
- `in_process.concurrent-misses-run-the-loader-once`: three callers miss the same key before the load returns: one loader run, two joiners, all three get the value, the next read is a hit
- `in_process.a-load-failure-reaches-every-waiter-and-is-not-cached`: a failed load is delivered to the leader and every joiner; it is not stored as a not-found, and the next read runs the loader again
- `in_process.a-failure-is-cached-only-when-configured-and-bounded`: with failure caching on, a failed key answers an error from the cache for negative_ttl_ms and then loads again; the failure entries are bounded by max_negative_entries
- `in_process.a-slow-load-does-not-block-another-key`: while the loader for one key is still running, a miss on a different key starts its own load at once
- `in_process.a-finished-load-for-one-key-leaves-the-other-pending`: the load that returns first answers its own callers and nobody else's; the slow key stays in flight until its loader returns
- `in_process.invalidation-does-not-cross-processes`: a local invalidation clears this process only: the other process keeps serving the old value
- `in_process.a-lost-broadcast-is-bounded-by-the-ttl`: when the invalidation message is lost the peer serves the old value until its entry's ttl and loads the new one the instant it expires
- `in_process.a-delivered-broadcast-clears-the-peers`: a broadcast that arrives clears the peer's entry, so its next read loads the new value without waiting for the ttl
- `in_process.a-caller-that-mutates-its-result-cannot-change-the-cache`: every caller receives its own copy: changing a returned value changes neither the entry nor what the next caller gets
- `in_process.without-copying-a-mutation-leaks-into-the-cache`: FAILURE MODE: with copy set to none the returned value is the stored one, so a caller's change is served to everyone after it
- `in_process.keys-are-normalised-before-lookup`: keys that differ only by case or surrounding space share one entry, one load and one slot
- `in_process.an-over-long-key-bypasses-the-cache`: a key longer than max_key_len is loaded every time and never stored, so a caller cannot grow memory by key length
- `in_process.absent-keys-cannot-evict-real-entries`: a stream of keys that do not exist fills only the bounded negative slots: the real entry stays, the oldest absent key is replaced
- `in_process.negative-caching-without-a-bound-is-refused`: negative caching with no cap on negative entries is refused at construction
- `in_process.an-unbounded-cache-is-refused`: a cache with no room for even one entry is refused at construction
- `in_process.metrics-count-hits-misses-loads-and-evictions-by-cause`: hits, misses, loads, load failures and evictions are counted, and an eviction is counted under its own cause: capacity, expiry or an explicit invalidation
- `in_process.size-and-weight-gauges-follow-the-contents`: the size and weight gauges report what is stored now, after inserts and after an invalidation
- `in_process.invalidation-during-a-load-is-not-overwritten-by-its-result`: a load that started before an invalidation of its key is not stored: its callers get what it loaded, the next read loads the new value
- `in_process.a-write-during-a-load-is-not-overwritten-by-its-result`: a write to the origin and its invalidation while a load is in flight fence that load's fill the same way
- `in_process.without-the-fence-the-stale-result-is-stored-until-the-ttl`: FAILURE MODE: with fill_fence none the load that started before the invalidation stores its old value, which is then served until the ttl
- `in_process.a-load-that-overlaps-an-unrelated-invalidation-still-fills`: the fence is per key: an invalidation of another key during a load does not stop the load from filling
- `in_process.no-fence-without-a-ttl-is-refused`: dropping the fence is only allowed with a ttl, since the stale fill then needs a bound
- `in_process.a-caller-arriving-after-an-invalidation-does-not-join-the-old-load`: an invalidation detaches the load in flight: a caller that arrives after a finished write starts a new load that reads the origin after the write, instead of joining the old one and getting the old value
- `in_process.a-detached-load-answers-its-waiters-and-stores-nothing`: the callers that were already waiting on a load when its key was invalidated still receive what it loaded, and nothing is stored
- `in_process.no-fence-state-outlives-the-load`: after many distinct keys were loaded and invalidated the cache holds no per-key fence state: it lives in the loads in flight and goes with them
- `in_process.invalidating-before-the-commit-lets-a-load-store-the-old-value`: FAILURE MODE: if the invalidation comes before the origin commit, a load that starts in between reads the old row and nothing fences it, so the old value is stored until the ttl; invalidate after the commit (the aside contract's rule)
- `in_process.write-commits-then-invalidates`: a write commits to the origin first and invalidates second: a reader that arrives between the two loads the new row, and the invalidation then fences that load, so nothing stale is stored either way
- `in_process.expiry-or-eviction-during-a-load-does-not-fence-it`: the fence is only for invalidations: while a load runs, other keys are inserted and evicted for capacity, and the load still stores its entry when it completes (the expiry of the key's old entry in that vector happens before the load starts: it is what made the read a miss)
- `in_process.a-failed-detached-load-refuses-nothing`: a load detached by an invalidation that then fails had nothing to store: the failure reaches its waiters and `fill_refused` stays 0

## Not proven

- Expiry or eviction of the key's OWN entry while its load runs: the model cannot hold a key's entry and a load of the same key at once (a load starts on a miss), so only an unrelated capacity eviction is shown not to fence a load.
- Read-your-writes of the origin: requirement (2) of rule `[ip.h]` is a requirement on the origin, not modelled; the vectors read the origin as one consistent source.
- The fence is modelled for ONE process and ONE origin: a load in a peer process is not fenced by an invalidation in this one (that is `[ip.d]`, bounded by the ttl), and no vector runs two origins or a lagging replica.
