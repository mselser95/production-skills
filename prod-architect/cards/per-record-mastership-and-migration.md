---
id: per-record-mastership-and-migration
cite: paper:pnuts
evidence: moderate
thresholds: derived
decision: which region masters each record, how a record's master moves when its writers move, and which read calls a client may use against a lagging local replica
tools: none
related: multi-region-write-topology, leader-follower-read-consistency, causal-consistency-across-regions, consistency-model-choice
---
## When
Preconditions: Records are replicated to several regions, one user or object mostly writes from one place, and you can log the origin region of each write per record. [own: the origin log is the input that drives mastership]
Scale: In a one-week trace of updates to user records, on average 85 percent of the writes to a record came from one datacenter, so mastering each record there made most writes local; check your own origin log for the same skew before copying the design. [cite: paper:pnuts]
## Choose
- Give every record one master replica and send all its writes there in order; the other regions apply the ordered stream asynchronously, so every replica sees the same sequence of versions for that record and none sees a version go backwards. [cite: paper:pnuts]
- Assign mastership per record, not per table or per shard: records in one shard have write affinity for different regions, and a coarser grain would force many writers across regions. [cite: paper:pnuts]
- Record the origin region of recent writes in the record itself, and move the master when the recorded origin of recent writes has shifted to another region, so a user who relocates gets local writes without a global decision. [cite: paper:pnuts]
- Offer a read ladder: read any local copy (maybe stale), read at or above a version the client already saw, read the latest from the master; and a write that applies only if the stored version still equals the one read. [cite: paper:pnuts]
- Use the version-conditioned write for counters and read-modify-write, since mastership alone does not stop two clients from overwriting each other. [own: per-record ordering does not serialise client read-modify-write cycles]
- Pick region pairs by the write-origin shares measured, with a switch threshold of 60 percent so mastership does not oscillate. [own: a hysteresis band above 50 percent damps flip-flopping, assuming 60]
## Avoid
- A single master region for all records when writers are spread worldwide: most writes pay a cross-region round trip. [own: the penalty equals the distance to the master]
- Multi-record invariants across records with different masters: per-record ordering gives no ordering between two records. [cite: paper:pnuts]
## Trade-offs
Per-record mastership gives local writes at the cost of one stale-read class and a forwarding hop for writes from a non-master region; migration adds a handover during which writes to that record wait. Reverse to a consensus store when you need constraints or transactions across records, or when write origin shows no region above 50 percent for most records.

Reversal trigger: Move a record's master when over 60% of its writes come from another region for 1 day; hold it when moves exceed 1 per day per record. [own: sixty percent of writes from one region for a day shows a stable move]

## Failure modes
- A master region is lost with writes not yet replicated. Detect with replication lag per record range and a runbook alarm on failover with unapplied writes.
- Mastership flaps. Detect with migrations per record per hour.
- Clients assume read-your-writes on the lagging read. Detect with a canary writer that reads back through the local replica and logs the version gap.
## Alternatives
- Globally consensus-replicated store, none in tree.
- Multi-leader with merge, built on db-cassandra tunable levels for key-value records.
