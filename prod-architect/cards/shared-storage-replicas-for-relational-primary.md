---
id: shared-storage-replicas-for-relational-primary
cite: paper:aurora
evidence: moderate
thresholds: stated
decision: whether a relational primary keeps local storage and ships its log to replicas, or runs on a shared storage tier that replicas read too
tools: db-postgres
related: leader-follower-read-consistency, durability-and-recovery, leader-failover-and-sync-replication, htap-replica-for-analytics, replica-apply-capacity-and-lag-ceiling
---
## When
Preconditions: You run a relational primary on a cloud provider, you know how many read replicas you need, the replica lag you tolerate in seconds, and how long a full replica rebuild takes today. [own: all four are measurable before choosing]
Scale: The shared-tier option starts to pay when replica count grows past 2 or a rebuild of one replica takes longer than your failover objective; below that, ordinary streaming replication is simpler. [own: assuming two replicas are cheap to feed from the primary's own log]
## Choose
- Cut network traffic first when compute and storage are separate: send redo records to the storage tier and let it build pages itself, instead of shipping full pages and a second log. [cite: paper:aurora]
- Keep six copies across three zones with a write quorum of 4 and a read quorum of 3, so a zone loss keeps writes and a zone plus one node keeps reads. [cite: paper:aurora]
- Add read replicas on the same volume when the count must grow without copying data; a replica needs the redo stream only to keep its cache current. [cite: paper:aurora]
- Stay on streaming replication in db-postgres when one node fits the data and you need extensions or engine versions the managed engine lacks. [own: a managed storage tier pins you to the vendor engine build] [tools: db-postgres]
- Decide between one node and a distributed storage tier from data size and the availability target you can state, not from fashion. [cite: ddia2:ch01]
## Avoid
- Treating six storage copies as a backup: a bad delete or a corrupting bug is written to every copy. [own: replication copies logical damage as faithfully as good data]
- Assuming a replica is current for read-your-writes; its cache trails the primary by the redo delay. [cite: paper:aurora]
## Trade-offs
You gain fast replica creation and zone-loss survival and give up engine freedom and a visible storage layer to tune.

Reversal trigger: Use shared storage when over 5 replicas are needed or replica lag above 1 s is unacceptable; keep local storage under 3 replicas. [own: five replicas multiply log shipping bandwidth]

## Failure modes
- Replica reads that see old rows. Detect it with replica lag against the primary commit, alert above your lag bound.
- Quorum loss after a zone plus a node failure. Detect it with write errors and storage node health per zone.
## Alternatives
- Streaming replication, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
- Shared-nothing replicas that own their disks: MariaDB asynchronous replication from the binary log (db-mysql ships one node, binlog on, no replica); sharding needs a layer such as Vitess or Spider, none in tree.
- Managed shared storage engine; none in tree.
