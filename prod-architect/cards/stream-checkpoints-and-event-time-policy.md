---
id: stream-checkpoints-and-event-time-policy
cite: paper:apache-flink
evidence: strong
thresholds: derived
decision: how often a stateful stream job snapshots its state and how it decides an event-time window is complete when events arrive late
tools: broker-kafka
related: consistent-global-snapshot-for-recovery, stream-processing-semantics, stream-joins-and-state, batch-pipeline-design, exactly-once-read-process-write, window-type-choice
---
## When
Preconditions: The job keeps keyed state, the input has a replayable position, and you can measure how late events arrive relative to their event time. [own: lateness distribution drives the watermark rule]
Scale: Tune checkpoints when state exceeds what restores within your recovery target, for example 100 GB restoring over 1 GB per second takes 100 seconds. [own: arithmetic with assumed restore throughput]
## Choose
- Take periodic consistent snapshots of operator state together with input positions, so recovery restores the snapshot and replays the input after it. [cite: paper:apache-flink]
- Use event time with a watermark that trails the largest seen time by the lateness you measured, and close windows when the watermark passes. [cite: paper:apache-flink]
- Route events later than the allowed lateness to a side output and count them, instead of dropping them silently. [own: a dropped late event is an unlogged wrong answer]
- Take a manual snapshot before changing the job graph or the state schema, so the new version starts from known state. [own: assuming the engine can start a job from a saved snapshot, a change then cannot lose state]
- Set the checkpoint interval so replay time after a failure stays under the recovery target: replay time is about interval x source rate / (catch-up throughput - source rate), and the same interval rule and the snapshot protocol itself are in consistent-global-snapshot-for-recovery. [own: arithmetic, events backlogged during the interval drain at the surplus throughput] [tools: broker-kafka]
- For exactly-once output without a transactional sink, persist each produced record together with the state change before sending it on, and have the receiver discard duplicates by a unique record id. [cite: paper:millwheel]
- When recovery time is dominated by rebuilding state from its changelog, place a restarted task on the host that kept its state files and count any move to a new host as a full restore in your recovery estimate; compaction of the changelog bounds how much a full restore must read. [cite: paper:samza-stateful-stream-processing]
- Snapshot without pausing the job: send a marker through the data flow with the records, let an operator snapshot its state once the marker has arrived on every input (holding back inputs that delivered it early) and then forward it; in an acyclic graph in-flight records need not be saved, but on a cycle the records travelling the loop edge must be logged with the snapshot. [cite: paper:lightweight-asynchronous-snapshots-distributed]
## Avoid
- Using processing time for results someone compares across reruns. [own: a rerun assigns different arrival times, so windows differ]
- A watermark tuned to the worst straggler seen once, which delays every window. [own: window latency grows by the full lateness allowance]
- Trusting a device clock for event time on clients that buffer while offline: record the occurred time and send time by the device clock and the receive time by the server clock, then shift the occurred time by (receive - send), accepting that this assumes small network delay and no drift in between. [cite: ddia1:ch11]
## Trade-offs
Frequent checkpoints shorten replay and cost steady throughput; a long lateness allowance gives complete windows and delays output.
## Failure modes
- Checkpoints taking longer than the interval. Detect it with checkpoint duration against interval and backpressure on sources.
- Windows never closing. Detect it with watermark lag against wall clock per partition, since one idle partition holds it back.
## Alternatives
- Replayable log input in broker-kafka with consumer state in your service code.
- Batch recompute on db-clickhouse for results that tolerate hours.
- Managed stream engine; none in tree.
