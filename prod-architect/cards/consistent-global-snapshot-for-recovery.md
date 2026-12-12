---
id: consistent-global-snapshot-for-recovery
cite: paper:distributed-snapshots
evidence: strong
thresholds: derived
decision: how a set of communicating processes records a state it can restart from without stopping, and what must be captured besides process state
tools: broker-kafka
related: stream-checkpoints-and-event-time-policy, stream-processing-semantics, ordering-and-clocks
---
## When
Preconditions: You know whether the channels between processes are FIFO, whether the topology has cycles, the state size per operator, and the replay rate of the sources in events per second. [own: these four inputs decide the variant]
Scale: Checkpoint interval times source rate bounds the replay after a failure: 60 s at 10,000 events per second is up to 600,000 events. [own: 60 x 10000 events replayed after a failure]
## Choose
- Use marker-based recording over FIFO channels: a process saves its state on the first marker, forwards markers on every outgoing channel, and logs messages arriving on each other channel until its marker comes. [cite: paper:distributed-snapshots]
- Read the result as a consistent cut: a state the system could have been in, reachable from the start and leading to the end, which it may never actually have passed through. [cite: paper:distributed-snapshots]
- For an acyclic dataflow, inject barriers at the sources and snapshot operator state on barrier alignment; no channel contents are stored, and the snapshot stays small. [cite: paper:lightweight-asynchronous-snapshots-distributed]
- For a cyclic dataflow, also log the records travelling on the back edges, which the acyclic shortcut does not cover. [cite: paper:lightweight-asynchronous-snapshots-distributed]
- Write snapshots to storage outside the process hosts and record source offsets inside them. [own: a local-only snapshot dies with the host that holds it] [tools: broker-kafka]
- Where every event already carries a logical clock that obeys the clock condition, take as the cut all events stamped at or below a chosen value on every process: an event can only depend on events with smaller stamps, so that set is consistent without markers, and record as channel state every message stamped at or below the value but received after it, or the restart loses it. [cite: paper:time-clocks-ordering-events]
## Avoid
- Stopping the pipeline to copy state. [own: a stop-the-world copy makes latency spikes equal to the state transfer time]
- Snapshots by wall clock on each host. [own: clock skew yields cuts where a message is received before it is sent]
- Non-FIFO channels without sequence numbers when using markers. [cite: paper:distributed-snapshots]
## Trade-offs
Shorter intervals shorten replay and add steady overhead; barrier alignment adds latency on skewed inputs.

Reversal trigger: Snapshot more often when the work lost on restore exceeds the recovery objective, for example a snapshot interval over 5 minutes against a 1 minute objective; slow it when snapshots take over 5% of runtime. [own: a 5 minute interval against a 1 minute objective loses 5 times the allowance]

## Failure modes
- Checkpoint duration grows past the interval. Detect with checkpoint duration over interval.
- Barrier stuck behind a slow partition. Detect with alignment time per operator.
- Restore replays duplicates into the sink. Detect with duplicate key count at the sink.
## Alternatives
- Replay from the log with idempotent consumers on broker-kafka: wins when state is small.
- Per-record durable state in db-postgres: wins at low rates.
