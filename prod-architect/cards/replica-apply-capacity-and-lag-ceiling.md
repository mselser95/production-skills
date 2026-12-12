---
id: replica-apply-capacity-and-lag-ceiling
cite: paper:aries
evidence: moderate
thresholds: derived
decision: how to size replicas and the apply path so replication lag stays under its ceiling at peak write rate
tools: db-postgres, db-mysql
related: leader-follower-read-consistency, leader-failover-and-sync-replication, durability-and-recovery, shared-storage-replicas-for-relational-primary, change-data-capture
---
## When
Preconditions: Replicas replay the primary's log, you can measure the primary's log generation rate in MB per second at peak and the replica's replay rate, and you have a lag ceiling in seconds from the read or failover policy. [own: lag grows whenever generation exceeds replay]
Scale: If the primary writes 40 MB/s of log at peak for 10 minutes and the replica replays 30 MB/s, the backlog is (40 - 30) x 600 = 6000 MB; if off-peak writes are 10 MB/s, it drains at 30 - 10 = 20 MB/s in 6000 / 20 = 300 s. [own: backlog divided by replay rate minus incoming rate]
## Choose
- Measure peak log rate and replay rate separately and require replay at least 1.5 times the peak rate, otherwise lag grows during every peak. [own: margin so short write bursts still drain]
- Remember that PostgreSQL streaming replicas replay the log with a single process, so replay speed is bounded by one core and by page reads from storage; give the replica fast storage and enough memory to avoid reading pages in during replay. [own: engine fact about one replay process, confirm for your version] [tools: db-postgres]
- Recovery by redo is the basis of replica replay, and redo of different pages can in principle run in parallel. [cite: paper:aries]
- Enable the engine's parallel apply where it exists and the workload has independent tables or keys, then re-measure the rate. [own: the gain depends on conflict structure] [tools: db-mysql]
- Size replica hardware like the primary for write replay, not like a read-only box; cheaper machines are the usual cause of runaway lag. [own: replay does the same page work as the primary]
- Cap the primary's log retention for a lagging replica and decide beforehand whether a replica that falls behind that cap is rebuilt or the primary is protected first. [own: unbounded retention can fill the primary's disk] [tools: db-postgres]
- Eject a replica from read routing when lag passes the ceiling and readmit it only after it is below half of it. [own: hysteresis avoids flapping at the threshold]
## Avoid
- Judging a replica by CPU alone. [own: replay is often limited by storage latency and cache misses]
- Large single transactions or bulk updates at peak. [own: one big transaction replays serially and stalls the stream behind it]
## Trade-offs
Fast replicas cost as much as the primary. Parallel apply adds conflict handling and sometimes weaker ordering inside the replica. Reverse to shared-storage replicas when lag exceeds the ceiling at peak even with a primary-class replica.

Reversal trigger: Add replica capacity or parallel apply when lag exceeds its ceiling, for example 5 s, at over 70% of peak write rate. [own: 70 percent of peak leaves headroom for bursts]

## Failure modes
- Lag grows over every peak. Detect with lag in seconds and bytes against the generation rate.
- Primary disk fills from retained log. Detect with log directory size and the oldest slot position.
- Replica ejected repeatedly. Detect with the count of ejects per hour per replica.
## Alternatives
- Shared-storage replicas as in shared-storage-replicas-for-relational-primary; none in tree as a module.
- Logical decoding into db-postgres from change capture, which tolerates schema differences but adds its own lag.
