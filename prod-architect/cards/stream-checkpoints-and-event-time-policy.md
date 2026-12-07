---
id: stream-checkpoints-and-event-time-policy
cite: paper:apache-flink
evidence: strong
thresholds: derived
decision: how often a stateful stream job snapshots its state and how it decides an event-time window is complete when events arrive late
tools: broker-kafka
related: stream-processing-semantics, stream-joins-and-state, batch-pipeline-design
---
## When
Preconditions: The job keeps keyed state, the input has a replayable position, and you can measure how late events arrive relative to their event time. [own: lateness distribution drives the watermark rule]
Scale: Tune checkpoints when state exceeds what restores within your recovery target, for example 100 GB restoring over 1 GB per second takes 100 seconds. [own: arithmetic with assumed restore throughput]
## Choose
- Take periodic consistent snapshots of operator state together with input positions, so recovery restores the snapshot and replays the input after it. [cite: paper:apache-flink]
- Use event time with a watermark that trails the largest seen time by the lateness you measured, and close windows when the watermark passes. [cite: paper:apache-flink]
- Route events later than the allowed lateness to a side output and count them, instead of dropping them silently. [own: a dropped late event is an unlogged wrong answer]
- Take a manual savepoint before changing the job graph or the state schema, so the new version starts from known state. [cite: paper:apache-flink]
- Set the checkpoint interval so replay time after a failure stays under the recovery target: interval plus catch-up speed. [own: replay length equals the interval plus the catch-up ratio] [tools: broker-kafka]
- On a dataflow without cycles, snapshot only operator state and input offsets, because aligning markers at multi-input operators leaves no in-flight records to store; with a feedback edge, also log the records travelling on it. [cite: paper:lightweight-asynchronous-snapshots-distributed]
## Avoid
- Using processing time for results someone compares across reruns. [own: a rerun assigns different arrival times, so windows differ]
- A watermark tuned to the worst straggler seen once, which delays every window. [own: window latency grows by the full lateness allowance]
## Trade-offs
Frequent checkpoints shorten replay and cost steady throughput; a long lateness allowance gives complete windows and delays output.
## Failure modes
- Checkpoints taking longer than the interval. Detect it with checkpoint duration against interval and backpressure on sources.
- Windows never closing. Detect it with watermark lag against wall clock per partition, since one idle partition holds it back.
## Alternatives
- Replayable log input in broker-kafka with consumer state in your service code.
- Batch recompute on db-clickhouse for results that tolerate hours.
- Managed stream engine; none in tree.
