---
id: stream-processing-semantics
cite: paper:dataflow-model
evidence: moderate
thresholds: derived
decision: how a pipeline treats event time, windows and delivery guarantees, and whether it needs streaming at all
tools: broker-kafka
related: log-vs-queue-messaging, queue-in-the-database, batch-pipeline-design, consistent-global-snapshot-for-recovery, lineage-recompute-vs-replicate, stream-checkpoints-and-event-time-policy, stream-joins-and-state, exactly-once-read-process-write, micro-batch-vs-record-streaming, window-type-choice
---
## When
Preconditions: You know the freshness the consumer needs in seconds, whether events arrive late or out of order, and whether results must be exact. [own: freshness and lateness drive the model]
Scale: Streaming pays off when freshness must be under a few minutes and volume is above what one batch job per hour handles. [own: planning heuristic, tune per workload] Numeric bar: freshness under 5 minutes and volume above one hourly batch. [own: five minutes is the line between hourly batch and streaming]
## Choose
- When input, state and output all live in one log, commit consumed offsets, state changelog writes and output records in a single log transaction so a crash neither duplicates nor drops output. [cite: paper:kafka-consistency-completeness]
- Compute on event time, with watermarks to decide when a window is complete and a rule for late data. [cite: paper:dataflow-model] [cite: paper:millwheel]
- Get exactly-once effects from periodic consistent checkpoints of operator state plus idempotent or transactional sinks, not from the transport alone. [cite: paper:apache-flink] [cite: paper:lightweight-asynchronous-snapshots-distributed] [tools: broker-kafka]
- Use batch when freshness of hours is fine: it is simpler to rerun and test. [own: neither batch paper argues this rule]
- Batch jobs recompute from immutable inputs, and lost partitions are rebuilt from lineage instead of replicated state. [cite: paper:mapreduce] [cite: paper:resilient-distributed-datasets]
- Rebuild lost state by restoring the last snapshot and replaying sources from the recorded offsets. [cite: paper:lightweight-asynchronous-snapshots-distributed] [cite: paper:apache-flink] [tools: broker-kafka]
- Commit source offsets inside the checkpoint, never by consumer auto-commit. [own: auto-commit can run ahead of state and lose or repeat events] [tools: broker-kafka]
```yaml
job:
  time_domain: event
  allowed_lateness_s: 300
  checkpoint_interval_s: 60
  sink: idempotent
```
## Avoid
- Windowing on processing time when results must match the real order of events. [cite: paper:dataflow-model]
- Counting on at-least-once delivery without deduplication at the sink. [cite: paper:millwheel]
- Streaming a job whose consumers read once a day. [own: batch is cheaper to run]
- Two code paths for one derivation (an approximate stream path and an exact batch path): merging their outputs is easy for plain windowed counts and hard for joins and sessions, and incremental batches bring back the late-data problems; prefer one engine that replays history, which needs a replayable source, exactly-once effects and event-time windows. [cite: ddia1:ch12]
- Reading a per-record acknowledgement scheme as exactly-once: in a design that tracks every source record through the records derived from it and replays the source record on timeout, a downstream operator can see the same input twice, so every non-idempotent effect it has must be deduplicated or moved into checkpointed state. [cite: paper:storm-at-twitter]
## Trade-offs
Reverse to batch when consumers read results less often than the batch interval and lateness handling becomes the main cost. [own: streaming complexity needs a freshness reason]
Longer allowed lateness gives more correct results and higher state and latency. Frequent checkpoints shorten recovery and cost throughput.

Reversal trigger: Use batch when freshness of 5 minutes or more is fine and one hourly batch handles the volume; stream above that. [own: assuming a batch needs about 1 minute of startup, a 5 minute interval is the shortest where startup stays under 20 percent; measure real startup to move the break]

## Failure modes
- Watermark stalls because one partition is idle. Detect with watermark lag alert.
- State grows without bound. Detect with state size per operator.
- Duplicated sink writes after recovery. Detect with duplicate key counts at the sink.
## Alternatives
- Batch recompute on db-postgres: wins when freshness is hours.
- Log plus consumers, built with broker-kafka: wins for simple per-event transforms.
- Full stream engine: none in tree.
