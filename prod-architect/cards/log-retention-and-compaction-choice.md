---
id: log-retention-and-compaction-choice
cite: paper:kafka
evidence: moderate
thresholds: derived
decision: whether a log topic keeps messages for a time or size window, keeps the latest message per key (compaction), or keeps everything, given who must be able to rebuild from it
tools: broker-kafka
related: change-stream-bootstrap-and-catch-up, log-vs-queue-messaging, search-index-lifecycle-and-refresh, topic-granularity-and-event-routing, lambda-vs-kappa-reprocessing
---
## When
Preconditions: You can name every consumer of the topic, the longest outage or redeploy it must survive in hours, and whether any consumer rebuilds state by reading from the start. [own: the longest absence sets the minimum retention]
Scale: Retention bytes = write rate x retention time x replication factor; 10 MB/s kept 7 days at factor 3 is 10 x 604800 x 3, about 18 TB. [own: arithmetic on an assumed write rate]
## Choose
- For event notifications that consumers process and forget, use time retention equal to the longest tolerated consumer outage plus a generous margin for slow recovery, as the original Kafka design does with time-based retention. [cite: paper:kafka] [tools: broker-kafka]
- For a changelog of entity state (the topic is a table over time), use compaction so the log keeps at least the last value per key and its size is bounded by key count, not history; the 2011 Kafka paper predates compaction, so this is our rule. [own: compaction trades history for a size bounded by key count] [tools: broker-kafka]
- A new consumer that must reconstruct state reads a compacted topic from the start; it needs delete markers (a null value) so removed keys disappear, and those markers must stay longer than the slowest consumer's gap. [own: an early-expired marker resurrects a deleted key for a lagging reader]
- For legal erasure, compaction with a delete marker is not immediate: the marker survives its retention, the cleaner must run, and the active segment is never cleaned, so erasure takes time; keep personal data out of keys and out of long-retention topics. [own: erasure waits on cleaner timing and segment rolls]
- Use infinite retention (or archive to object storage) only when the log is the system of record, as in event sourcing, and budget the storage growth above. [own: storage grows linearly with kept history]
## Avoid
- Time retention on a topic that new consumers must bootstrap from; the first message they need may be gone. [own: age deletes the oldest keys that were never updated]
- Compaction on a topic where each message is a distinct event that must all be seen. [own: compaction drops earlier events for the same key]
- Sizing retention from average write rate alone; peaks fill disks first. [own: disk fills at the peak rate not the mean]
## Trade-offs
Compaction bounds size and loses history; time retention keeps history and loses old keys; unbounded retention keeps both and costs storage.

Reversal trigger: Keep everything only while a full replay finishes within the rebuild window, for example 8 hours; switch to compaction when retention cost exceeds 20% of the topic's budget. [own: a fifth of the topic budget is the usual storage ceiling]

## Failure modes
- Consumer finds its offset already deleted. Detect with out-of-range offset errors and lag in time units against retention.
- Disk pressure on brokers. Detect with disk used above 70 percent.
- Compaction cleaner falling behind. Detect with the dirty-ratio gauge per partition.
## Alternatives
- Snapshot plus short log, see change-stream-bootstrap-and-catch-up, over broker-kafka.
- Table in the database as the state, in db-postgres.
- Object storage archive: none in tree as a module.
