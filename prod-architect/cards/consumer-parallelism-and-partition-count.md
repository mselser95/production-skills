---
id: consumer-parallelism-and-partition-count
cite: paper:kafka
evidence: moderate
thresholds: derived
decision: how many partitions a log topic gets and how consumers are sized to it, given that partitions cap parallelism and are hard to change later
tools: broker-kafka
related: log-vs-queue-messaging, hot-key-and-skew-mitigation, consumer-group-timeouts-and-rebalance-policy, queue-backlog-based-worker-scaling
---
## When
Preconditions: You know the peak message rate, the per-message handling time of the slowest consumer, whether per-key order matters, and the growth you plan for over the next year. [own: these four fix the partition count]
Scale: Needed consumers = peak rate x handling time; 5000 messages per second at 20 ms each needs 100 busy consumers, so at least 100 partitions, plus headroom. [own: 5000 x 0.02 = 100 arithmetic]
## Choose
- Start from needed consumers at peak, multiply by 2 for growth and for rebalancing slack, and round up; this is the partition count. [own: headroom doubles because partitions cannot be reduced]
- Keep per-key order by partitioning on the key; adding partitions later changes which partition a key maps to, so ordering across the change is lost for in-flight keys. [own: the key-to-partition mapping depends on the partition count]
- Run consumers equal to or fewer than partitions within one group, since a partition is read by one consumer there; newer queue-style consumption modes may relax this (check your broker version). [cite: paper:kafka]
- Alert on lag in time (age of the oldest unread message), not in message count, and on lag per partition. [own: counts hide a slow handler behind a quiet topic]
- Make consumer rebalances cheap (small state, sticky assignment) or stateful consumers will stall on every deploy. [own: eager rebalancing pauses the whole group, cooperative rebalancing avoids the full stop] [tools: broker-kafka]
## Avoid
- A single partition for a topic you expect to grow; the only fix later is a new topic and a migration. [own: partition count cannot be lowered and raising it breaks key mapping]
- Thousands of partitions per topic on a small cluster; each costs file handles and failover time. [own: leader election work grows with partition count]
- Scaling consumers up when one hot key causes the lag; more consumers cannot split one key. [own: a key maps to one partition]
- A log for expensive, uneven-cost messages whose order does not matter: one slow message holds up every message behind it in its partition and consumers cannot exceed partitions; use a queue with per-message acknowledgement there, and keep the log for fast, ordered messages where one offset per partition is the only bookkeeping. [cite: ddia1:ch11]
## Trade-offs
More partitions allow more parallelism and cost recovery time and memory; fewer are simpler and cap throughput.

Reversal trigger: Add partitions when consumer lag grows for 15 minutes with every consumer saturated; start with 2 times the consumers needed at peak, since partitions cannot be cut later. [own: double the peak need allows growth without re-partitioning for a year]

## Failure modes
- One partition lagging while others are idle. Detect with per-partition lag spread above 10x.
- Frequent rebalances. Detect with rebalance count per hour.
- Idle consumers. Detect with consumers minus partitions greater than 0.
## Alternatives
- Competing consumers on a queue with no key order, in broker-sqs.
- Subject-based fan-out, in broker-nats.
- Shard the hot key explicitly, see hot-key-and-skew-mitigation, with broker-kafka sub-keys.
