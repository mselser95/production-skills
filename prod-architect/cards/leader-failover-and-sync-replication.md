---
id: leader-failover-and-sync-replication
cite: paper:chain-replication-supporting-high
evidence: moderate
thresholds: derived
decision: which replica a failover promotes, and which acknowledgement rule makes that promotion lose nothing the clients were told was committed
tools: broker-kafka
related: leader-follower-read-consistency, consensus-when-you-need-it, durability-and-recovery, failure-detection-and-timeouts, fencing-tokens-and-exclusive-ownership, replication-protocol-fault-model, shared-storage-replicas-for-relational-primary, storage-layers-and-geo-replication, replica-apply-capacity-and-lag-ceiling, replication-log-format-choice, read-from-any-chain-replica, disaster-recovery-and-backup-policy
---
## When
Preconditions: You have a written recovery point objective (RPO) and recovery time objective (RTO), and you measure replication lag per replica and the acknowledgement rule (which replicas must confirm before a commit returns). [own: the promotion rule must match the acknowledgement rule]
Scale: Asynchronous loss at failover is lag x write rate (2 s of lag at 500 writes per second loses about 1000 writes); outage is detection timeout + election + replay. [own: arithmetic, lag comes from your monitoring]
## Choose
- Zero loss needs two things together: the commit waits for a standby, and failover promotes a standby that had it. Promoting any other replica loses acknowledged writes even though the setting says synchronous. [own: acknowledgement set and promotion set must intersect]
- With a majority acknowledgement (2 of 3), any two majorities overlap, so after one failure promote the member with the highest flushed (received and durably written) log position among those reachable, not the highest applied one: an acknowledgement confirms a flush, replay may lag, and an applied-position ranking can pick a replica that lacks an acknowledged write. The promoted node must replay its flushed log before taking writes, which adds to the recovery time. With a single named standby, promote only that one. [own: acknowledgement is of flush, so the flushed position decides who holds acknowledged writes]
- Chain-shaped replication acknowledges from the last node, so every surviving node already holds every acknowledged write and promotion needs no position comparison, at the cost of latency through all nodes. [cite: paper:chain-replication-supporting-high]
- RPO of seconds: asynchronous replicas with an alert when lag approaches the RPO, and a recorded lost range after each promotion. [own: lag is the loss window]
- Automate failover through an external coordinator; fence the old leader before promoting (see fencing-tokens-and-exclusive-ownership) and rebuild or rewind it as a follower. [own: the rebuild step needs engine tooling you must provide]
- The durability-and-recovery card covers database commit settings and log archiving; this card covers the promotion rule and, for a replicated log broker, the acknowledgement settings it depends on. [own: avoids restating the neighbouring card]
- On a replicated log broker, set replication factor 3, minimum in-sync replicas 2 and producer acks to all together; with these a topic accepts writes through the loss of 1 broker and keeps every acknowledged message. [own: 3 - 2 = 1 broker may be down; fewer in-sync replicas than 2 refuses writes] [tools: broker-kafka]
- Keep unclean leader election off on topics that cannot be regenerated: the partition halts rather than promoting a replica missing committed messages. [own: availability bought with a stale leader is silent loss] [tools: broker-kafka]
- Declare topics as code and fail a check on a replication factor below 3 or a minimum in-sync count at or above the factor, since equal values halt writes on one restart. [own: the shipped topic check enforces exactly this range] [tools: broker-kafka]
- Require that the set of replicas consulted at failover intersects every set that acknowledged a commit, which is the only intersection the safety argument needs between the two phases; the acknowledgement set and the failover set can then be sized unequally. [cite: paper:flexible-paxos]
- Stamp every leadership period with an increasing epoch and have followers refuse messages from an older epoch; promote the quorum member with the most complete history and bring every follower to that history before the new leader accepts a write. [cite: paper:zab-primary-backup-broadcast]
- Choose the next primary by a rule every replica evaluates identically from the view number (rotating through a fixed replica list), so no vote is needed to agree on who it is, and have the new primary rebuild its log from a majority's reports, taking the most recent log among them, before it accepts commands. [cite: paper:viewstamped-replication-revisited]
## Avoid
- Two nodes that both accept writes after a partition. [own: the histories diverge and cannot be merged without loss]
- Promoting a lagging replica without recording the lost range. [own: the loss would be silent and unrecoverable]
- Automatic failover with no limit on its frequency. [own: a flapping detector can loop and repeatedly drop writes]
- Promoting an asynchronous replica that trails the old leader without first moving its counters past anything the old leader issued: it re-issues identifiers that other systems already hold, and unrelated stores then disagree about which row an id names. [cite: ddia1:ch05]

## Trade-offs
Synchronous buys zero loss and costs commit latency and write availability if the standby is down (unless policy degrades it to asynchronous, which restores the loss window). Asynchronous buys speed and loses lag x write rate. Reverse to synchronous when the cost of one lost transaction times expected losses exceeds the latency cost across all commits.

Reversal trigger: Use synchronous replication for 1 follower when the recovery point objective is zero; relax it when commit latency rises over 20% from follower round trips. [own: assuming a 1 ms follower round trip on a 5 ms commit, the added cost is 20 percent (1 over 5); commit p50 with and without the synchronous follower gives your figure]

## Failure modes
- Split brain. Detect with two nodes reporting the leader role; alert at once.
- Promotion of a replica that lacked acknowledged writes. Detect by comparing the promoted position with the last acknowledged position in the old leader's log.
- Failover loop. Detect with promotions per hour; more than one in a short window means a flapping detector.
## Alternatives
- Single database node with backups, the scope of db-postgres and db-mysql here; db-postgres and db-mysql ship no replication topology, failover coordinator or rewind tooling, so the rest is no module yet. broker-kafka ships brokers at replication factor 3 and minimum in-sync 2 with a topic check.
- Consensus-replicated store, see consensus-when-you-need-it; none in tree as a module.
