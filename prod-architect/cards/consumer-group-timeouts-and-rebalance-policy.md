---
id: consumer-group-timeouts-and-rebalance-policy
cite: paper:kafka
evidence: moderate
thresholds: derived
decision: how session, heartbeat and processing timeouts and the assignment mode are set so deploys and slow batches do not trigger group-wide rebalance storms
tools: broker-kafka
related: consumer-parallelism-and-partition-count, consumer-fetch-batching-and-inflight-cap, partitioning-and-rebalancing, failure-detection-and-timeouts
---
## When
Preconditions: A consumer group of at least 3 members reads a partitioned log, members are replaced by rolling deploys or autoscaling, and you know the p99 time to process one fetched batch. [own: the batch time bounds the processing timeout]
Scale: More than 10 consumers or any member holding local state above 1 GB, where each full stop-the-world rebalance costs tens of seconds of lag. [own: assumed state reload rate of 100 MB/s]
## Choose
- Treat every membership change as a partition move: a group gives each partition to one member at a time, so a restart, a crash and a scale event all reassign work. [cite: paper:kafka]
- Set the failure-detection timeout (session) to 30 s and the heartbeat interval to a third of it, 10 s, so one missed beat is not a verdict. [own: 30 / 3 = 10 s; shorter sessions evict on a GC pause]
- Set the maximum gap between polls to at least 3 times the p99 batch time (p99 of 20 s means 60 s), and shrink the batch rather than raising the timeout when the handler is slow. [own: 20 x 3 = 60 s; a longer gap hides a stuck consumer]
- Choose the assignment mode as consumer-parallelism-and-partition-count describes (cooperative and sticky); this card adds the timeout sizing around it. [own: the module README gives cooperative-sticky as guidance, not an enforced setting] [tools: broker-kafka]
- Check which group protocol your broker and client versions use: with the newer broker-side protocol some of these timeouts are set on the broker or group instead of the client. [own: behaviour is version-dependent, so verify against your versions]
- Give stateful or slow-to-warm consumers a stable member id and a session long enough to cover a restart, so a rolling deploy returns the same partitions without any reassignment. [own: an id that survives restart makes the deploy invisible to the group]
- Deploy one member at a time with a readiness wait of at least one session timeout between steps. [own: faster rollouts overlap the detection windows]
## Avoid
- A processing timeout shorter than the slowest legitimate batch; the member is evicted mid-work and the batch is processed twice. [own: eviction hands back every uncommitted offset]
- Committing offsets before the work is durable just to stay inside the timeout. [own: a crash after the commit loses the batch]
- Autoscaling consumers on short CPU spikes, which churns the group continually. [own: every scale event triggers one rebalance]
## Trade-offs
Long sessions detect a dead member slowly (30 s of lag on its partitions) but survive pauses and restarts; short ones detect fast and thrash. Stable member ids reduce movement and require cleanup when an instance is retired for good, otherwise its partitions wait for the session to lapse.

Reversal trigger: Raise the session timeout when over 1 rebalance per hour happens outside deploys, and cap the processing timeout at 3 times the p99 batch time. [own: three times the p99 batch lets a slow batch finish without eviction]

## Failure modes
- Rebalance loop: members evicted, rejoin, evicted again. Detect with rebalance count per hour per group and a rate of join events.
- Lag sawtooth after each deploy. Detect with consumer lag in time per partition crossing the SLO within a deploy window.
- Duplicate processing after eviction. Detect with the redelivery count per message id above one.
## Alternatives
- Partition assignment on a log broker with a group coordinator, shipped as broker-kafka.
- Pull consumers with per-message ack and no partition ownership, so no rebalance exists, see broker-nats and broker-sqs.
- External coordinator that assigns shards, see partitioning-and-rebalancing; none in tree.
