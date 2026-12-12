---
id: read-repair-and-anti-entropy-cadence
cite: paper:cassandra
evidence: moderate
thresholds: derived
decision: how often background repair must run so replicas converge before deleted data can come back
tools: db-cassandra
related: leaderless-quorum-stores, conflict-resolution-multi-writer, hot-key-and-skew-mitigation, partitioning-and-rebalancing
---
## When
Preconditions: A leaderless store keeps several replicas per key, deletes are written as markers that are purged after a grace period, and you know the grace period, the repair duration, and the replica count. [own: three values fix the safe repair interval]
Scale: With a grace period of 10 days, a full repair that takes 2 days and must finish twice inside the period, repair must start at least every 4 days; use 3 for margin. [own: (10 - 2) / 2 = 4 days, minus one day of margin]
## Choose
- Run scheduled full-range repair on every node and set its interval from the grace period minus the repair duration, with margin for one failed run. [own: the deletion marker must outlive the longest gap between repairs]
- Keep read repair on for reads that use quorum, since it fixes only the keys read; do not count it as a substitute for scheduled repair. [cite: paper:cassandra] [tools: db-cassandra]
- Repair by token range in small slices so one slice failing does not restart a multi-hour run, and throttle the stream rate to protect foreground latency. [own: the slice size bounds the lost work] [tools: db-cassandra]
- After a replica was down longer than the grace period, rebuild it from the others instead of bringing it back with stale data. [own: its old data can resurrect deleted rows]
- Choose a quorum for reads and writes that overlaps, so a single repair lag does not serve stale answers; see leaderless-quorum-stores. [own: overlap bounds staleness between repairs]
- Where only read repair runs, a value that is rarely read can stay stale on a replica without bound and has fewer durable copies than the write count suggests; measure staleness by reading a canary key from every replica, because with no single log order there is no position to subtract. [cite: ddia1:ch05]
- Read the published staleness bound as a ceiling on your window only while every write reaches all replicas: it conservatively assumes read repair and anti-entropy never run, so a repair cadence you run only tightens it, but a write a down replica never received falls outside it until repair runs. [cite: paper:probabilistically-bounded-staleness]

## Avoid
- Lengthening the deletion grace period to escape repair work. [own: it grows storage and scan cost without fixing divergence]
- Running repair only when someone notices inconsistency. [own: divergence is silent until a stale read is exposed]
## Trade-offs
Frequent repair costs disk and network and competes with traffic. Rare repair risks resurrected deletes. Reverse to a shorter grace period only if repair duration is measured and shorter than half of it; reverse to a leader-based store if the workload cannot tolerate even bounded repair-time divergence.

Reversal trigger: Run repair at least every half of the deleted-data retention window, for example every 5 days for a 10 day window; shorten when repair finds over 1% differing data. [own: half the retention window leaves one failed run of margin]

## Failure modes
- Deleted data reappears. Detect with a canary row deleted then read after the grace period.
- Repair overruns its interval. Detect with time since last successful repair per range against the interval.
- Foreground latency spikes during repair. Detect with p99 read latency while repair streams are active.
## Alternatives
- Leader-based replication, a PostgreSQL technique (the db-postgres module ships one server and no replication topology), removing the divergence class at the cost of write availability under partition.
- Merge types without deletion markers per conflict-resolution-multi-writer; none in tree.
