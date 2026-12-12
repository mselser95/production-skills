---
id: replication-lag-reads
cite: ddia2:ch05.2
edition: 2e
evidence: strong
thresholds: derived
decision: which read consistency a replicated store promises to its clients
tools: db-postgres, cache-redis
related: cache-aside-invalidation
---
## When
Preconditions: Reads are served by asynchronous followers, the read to write ratio is above 10 to 1, and users see their own writes within one session. [own: below 10 to 1 the leader absorbs every read anyway, so followers add lag without relief]
Scale: Applies from 3 replicas upward, with a replica lag budget of 2 seconds at p99 and an eject threshold of 10 seconds. [own: assuming 3 replicas, one ejected follower leaves a quorum and 2 of 3 still serve reads]
## Choose
- Route a user's own reads to the leader for 5 seconds after that user writes. [cite: ddia2:ch05.2] [tools: db-postgres] [own: 5 seconds exceeds the typical replica lag of 2 seconds, so the leader read covers it]
- Cap follower lag at 2 seconds and take a follower out of rotation past 10 seconds. [cite: ddia2:ch05.2] [tools: db-postgres] [own: a follower 10 seconds behind serves reads older than any user write window of 5 seconds]
- Pin reads that must be monotonic to one replica per session, keyed by session id. [cite: ddia2:ch05.2] [tools: cache-redis]
```yaml
read_routing:
  own_writes_window_s: 5
  max_replica_lag_s: 2
  eject_lag_s: 10
```
## Avoid
- Serving a read from a follower whose lag is unknown or older than the eject threshold. [cite: ddia2:ch05.2]
- Sizing the own-writes window below the observed tail replica lag. [cite: ddia2:ch05.2]
## Trade-offs
Each second of window sends more reads to the leader, so leader CPU rises with the write rate times the window.
Reversal trigger: Send every read to the leader when replica lag stays above 10 seconds for 5 minutes; return reads to replicas once lag holds under 2 seconds. [cite: ddia2:ch05.2]
## Failure modes
- A user reads data older than their last write. Detect it with the replica lag gauge held above 2 seconds for 1 minute, plus a read-your-writes canary that fails.
- Every follower is ejected at once and the leader takes all reads. Detect it with leader read QPS above 3 times its baseline.
## Alternatives
- Synchronous replication to one follower, built with db-postgres.
- Session pinning in a store, built with cache-redis.
- Quorum reads across replicas; none in tree.
