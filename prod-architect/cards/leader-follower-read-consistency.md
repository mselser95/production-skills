---
id: leader-follower-read-consistency
cite: paper:session-guarantees-weakly-consistent
evidence: moderate
thresholds: derived
decision: which reads may go to a lagging replica and which must be pinned to the leader
tools: db-postgres, cache-redis
related: consistency-model-choice, ordering-and-clocks, cache-consistency-at-scale, embedded-vs-server-relational-store, leader-failover-and-sync-replication, shared-storage-replicas-for-relational-primary, disconnected-writes-and-merge-procedures, long-read-snapshot-and-vacuum-horizon, replica-apply-capacity-and-lag-ceiling, read-your-writes-over-derived-views, per-record-mastership-and-migration, read-from-any-chain-replica
---
## When
Preconditions: Reads are served by asynchronous replicas, you measure replica lag in seconds per replica, and each read endpoint has a written staleness budget. [own: the lag gauge and per-endpoint budget are our checklist items]
Scale: Worth the routing logic once reads exceed 10 times writes or one node saturates on read CPU. [own: planning figure for when a single node stops being enough]
## Choose
- Classify every read endpoint into one of three classes: may be stale, needs the caller's own writes, needs the latest value. Only the third class goes to the leader. [own: classification is a design heuristic of this card]
- For the own-writes class, carry a version (position) token in the session and serve the read only from a replica that has reached it; that is how the session-guarantee scheme works. [cite: paper:session-guarantees-weakly-consistent] [tools: db-postgres]
- A simpler variant is to route a user's reads to the leader for a short window after that user writes. [own: the window variant is our heuristic, not in the paper] [tools: db-postgres]
- With the database as the source of the token, take the leader's current WAL position (pg_current_wal_lsn) at commit and wait until the replica's replayed position (pg_last_wal_replay_lsn) is at or past it. [own: concrete mapping of the token idea onto that database] [tools: db-postgres]
- For monotonic reads, require a non-decreasing position token per session. [cite: paper:session-guarantees-weakly-consistent]
- Keeping a session on one replica also gives monotonic reads while that replica lives. [own: stickiness is a common practical shortcut]
- If every read must be strongly consistent and writes can flow through a pipeline of nodes, read only at the tail of the chain, which holds only fully acknowledged writes. This is a different design, not a way to read from lagging replicas. [cite: paper:chain-replication-supporting-high]
- A shared-storage design with one writer and many readers keeps reader lag small. [cite: paper:aurora]
- Even then, pin read-after-write paths to the writer. [own: the paper does not prescribe this routing]
```yaml
read_routing:
  default: replica
  own_writes: token_wait_else_leader
  latest_value: leader
  eject_replica_when_lag_over_s: 10
```
- When one user works from several devices, keep the last-write position in a central per-user store instead of on each device, and with replicas in several regions send every leader-bound read from all of that user's devices to the region holding the leader. [cite: ddia1:ch05]
- A follower may serve a strongly consistent read of a key it holds an unapplied newer write for, if it first asks the leader which version is committed and returns that one. [cite: paper:craq]
- Re-measure the replica staleness window per read endpoint whenever you add replicas, add a region or move peak load, since each changes it; send an endpoint's reads to the leader when its staleness budget is below the window measured at peak. [cite: paper:eventually-consistent-vogels]

## Avoid
- Sending a read that follows a write by the same user to a random replica. [cite: paper:session-guarantees-weakly-consistent]
- Reading a decision input (balance, stock, permission) from a replica and then writing based on it. [own: this is check-then-act on stale data, a recurring production bug]
- Treating a replica with unknown lag as healthy. [own: lag must be observable before routing to it]
## Trade-offs
Reverse when replica lag exceeds the staleness budget for most reads: then the leader or a shared-storage design is cheaper than the routing logic.
Pinning to the leader buys freshness and costs leader capacity and a single point for read load. Position tokens avoid that but add a wait on the replica path and a token to carry through every layer, cache and queue included.

Reversal trigger: Pin a read to the leader when replica lag p99 exceeds the staleness the operation tolerates, for example 1 s; return it to replicas when lag stays under 100 ms, the lag Aurora reports as usual for replicas on shared storage [cite: doc:aurora-replication-replica-lag §Aurora Replicas]. [own: assumed 100 ms stays inside one interaction round so a user rarely sees it; the share of reads that miss their own write at p99 lag shows the real edge]

## Failure modes
- Users do not see their own write. Detect with a canary that writes then reads through the normal path, alert on any miss, and watch the replica lag gauge.
- Reads go back in time after a replica switch. Detect with a client-side check that the returned position never decreases within a session.
- All replicas are ejected and the leader is overloaded. Detect with leader read throughput above its baseline plus replica pool size at zero.
## Alternatives
- Single node with vertical scaling and no replicas, built with db-postgres (one server, no replicas).
- A cache in front of the database for staleness-tolerant reads, built with cache-redis.
- Quorum reads across replicas, see leaderless-quorum-stores; none in tree as a module.
