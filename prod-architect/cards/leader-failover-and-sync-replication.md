---
id: leader-failover-and-sync-replication
cite: paper:chain-replication-supporting-high
evidence: moderate
thresholds: derived
decision: whether replicas acknowledge synchronously or asynchronously, and how a failed leader is detected and replaced without losing or duplicating writes
tools: db-postgres, db-mysql
related: leader-follower-read-consistency, consensus-when-you-need-it, durability-and-recovery, failure-detection-and-timeouts
---
## When
Preconditions: You have a written recovery point objective (seconds of acceptable loss) and recovery time objective, and you can measure replication lag per replica. [own: objectives precondition, a judgement call of this card]
Scale: Asynchronous replication loses up to the lag at failover (often under 1 s but unbounded in overload); synchronous adds one replica round trip, 0.5 to 5 ms in a zone. [own: planning figures, a judgement call of this card]
## Choose
- Recovery point of zero: require synchronous acknowledgement from at least one standby in another zone; accept the added commit latency. [own: objective-driven rule, a judgement call of this card] [tools: db-postgres]
- Recovery point of seconds: asynchronous replicas, with an alert when lag nears the objective. [own: objective-driven rule, a judgement call of this card] [tools: db-mysql]
- Quorum-style: acknowledge from a majority (2 of 3), so one slow replica does not stall commits. [own: majority rule, a judgement call of this card]
- Automate failover through an external consensus-based coordinator, with a detection timeout of 10 to 30 seconds. [own: timeout band: shorter flaps, longer extends outage] [tools: db-postgres]
- Fence the old leader (revoke its network or storage access, or a token check) before promoting. [cite: paper:leases]
- Promote the replica with the highest applied position and rewind or rebuild the old leader as a follower. [own: promotion rule, a judgement call of this card] [tools: db-postgres]
## Avoid
- Two nodes that both accept writes after a partition. [own: split brain, a judgement call of this card]
- Promoting a lagging replica without recording the lost range. [own: silent loss, a judgement call of this card]
- Auto-failover with no limit on frequency. [own: flapping, a judgement call of this card]
## Trade-offs
Synchronous buys zero loss and costs latency and availability if the standby is down (unless degraded to async by policy). Asynchronous buys speed and costs data at failover. Reverse to synchronous when the cost of one lost transaction exceeds the latency cost across all.
## Failure modes
- Split brain. Detect with two nodes reporting leader role; alert immediately.
- Lag spikes widen the loss window. Detect with lag gauge over the objective.
- Failover loop. Detect with more than 2 promotions in an hour.
## Alternatives
- Streaming replication with a coordinator, built with db-postgres.
- Binary log replication, built with db-mysql.
- Consensus-replicated store, see consensus-when-you-need-it; none in tree as a module.
