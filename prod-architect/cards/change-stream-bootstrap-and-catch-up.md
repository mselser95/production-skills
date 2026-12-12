---
id: change-stream-bootstrap-and-catch-up
cite: paper:all-aboard-databus
evidence: moderate
thresholds: derived
decision: how a consumer of a database change stream starts, resumes after an outage, and catches up when it is too far behind the retained log
tools: broker-kafka
related: change-data-capture, log-vs-queue-messaging, derived-data-and-reprocessing, log-retention-and-compaction-choice
---
## When
Preconditions: A source database is the system of record, consumers build derived views from its changes, and you know the longest consumer outage you must absorb in hours. [own: the outage bound sizes retention]
Scale: A separate bootstrap path is needed when the source holds more history than the stream retains, which is true as soon as retention in hours is under the age of the oldest row you must rebuild from. [own: when retention is shorter than history only a snapshot can rebuild a view] Numeric bar: history longer than retention, for example 30 days of data against 24 h retention. [own: illustrative figures showing history beyond retention]
## Choose
- Hand each consumer a position token in the commit order of the source and let it pull from there, so resuming is a read from its last token. [cite: paper:all-aboard-databus]
- Keep transaction boundaries and commit order in the stream, so a consumer applying a batch never exposes half a transaction. [cite: paper:all-aboard-databus]
- Serve a consumer too far behind the retained window from a bootstrap source: a snapshot or a compacted delta, then switch to the live stream at the position the snapshot covers. [cite: paper:all-aboard-databus]
- Store the consumer's position in the same atomic step as the state it derived, so a restart replays only changes after the last complete step. [cite: paper:apache-flink]
- Size retention at the longest planned outage times 2, then alert before consumers drift beyond it. [own: doubling covers an outage plus the catch-up time] [tools: broker-kafka]
- Keep derived views rebuildable from the stream, so a deletion or masking of a person in the source can be applied to every view. [own: assuming every view derives only from the stream, rebuilding it removes the person's data]
- Make the bootstrap triggerable per table or per primary-key set and resumable at its last chunk, so one consumer that lost data is re-seeded without dumping everything and an interrupted dump does not restart from zero. [cite: paper:dblog]
## Avoid
- Letting every new consumer scan the source tables directly: that load lands on the primary. [own: a full scan competes with foreground traffic]
- Switching from snapshot to stream without an overlap at the covered position. [own: a gap loses changes and an overlap only repeats idempotent ones]
## Trade-offs
A bootstrap path adds a second component to run and test but removes the fallback of a manual re-export; shorter retention saves storage and shrinks the outage a consumer can survive.

Reversal trigger: Shorten retention only while the longest planned consumer outage stays under 50% of it; lengthen it or snapshot more often when catch-up takes over 25% of the retention window. [own: half the retention is the margin that lets an outage plus catch-up fit]

## Failure modes
- Consumer falls off the retained window. Detect it with position lag in hours against retention hours.
- Duplicate application after replay. Detect it with a per-key version check counting skipped writes.
## Alternatives
- Log retention and compaction in broker-kafka.
- Queue consumers with acknowledgements in broker-sqs, no replayable position.
- Dedicated change relay service; none in tree.
