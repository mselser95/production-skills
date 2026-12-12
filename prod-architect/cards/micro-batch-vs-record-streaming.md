---
id: micro-batch-vs-record-streaming
cite: paper:discretized-streams
evidence: moderate
thresholds: derived
decision: whether a streaming job runs as a sequence of small deterministic batch jobs or as long-running operators that process one record at a time, given its latency target and recovery needs
tools: broker-kafka, db-clickhouse
related: stream-processing-semantics, lineage-recompute-vs-replicate, batch-pipeline-design
---
## When
Preconditions: You know the end-to-end latency target in seconds, whether the same logic also runs as a batch job over history, and how long a recovery may take after a node loss. [own: those three numbers decide the model]
Scale: Micro-batches fit when the latency target is at least 2 x the shortest batch interval the job can sustain, which in practice puts it in the hundreds of ms or above; for targets near 100 ms or less, record-at-a-time operators win. [own: the interval plus processing time sets the latency floor]
## Choose
- Model the stream as a series of small batches over fixed time intervals, each processed by a deterministic job, when a latency of a few batch intervals is acceptable. [cite: paper:discretized-streams]
- Recover lost state by recomputing it from lineage, in parallel across many nodes, rather than by keeping a hot standby replica of every operator. [cite: paper:discretized-streams]
- Mitigate stragglers by running a speculative copy of a slow task, which works because each batch task is deterministic and side-effect free. [cite: paper:discretized-streams]
- Share code between the streaming job and the historical batch job, since both are the same deterministic batch operations over different input. [cite: paper:discretized-streams]
- Checkpoint state periodically so lineage chains stay short; otherwise recovery replays an ever-growing history. [own: lineage length grows with stream age]
- Choose record-at-a-time operators with event-time windows when alerts or user-facing updates need sub-second freshness. [own: a 500 ms batch cannot meet a 200 ms target] [tools: broker-kafka]
- For record-at-a-time operators that keep no persisted state, track completion of each source record through everything derived from it and replay the source record when it does not complete within a timeout: this gives at-least-once with one small tracking entry per in-flight record, so bound the number of unfinished source records. Choose small deterministic batches instead when replaying single records costs more than rerunning a batch. [cite: paper:storm-at-twitter]
- When you need record-level latency and also results that are final for a closed round of input, process records as they arrive and let each operator receive a completion notice per logical timestamp once no earlier-stamped record can still arrive, emitting the round's result on that notice. [cite: paper:naiad]
## Avoid
- Micro-batches with an interval so short that job scheduling dominates; throughput then falls while latency does not improve. [own: fixed per-batch overhead dominates tiny batches]
- Side effects inside batch tasks, which break speculative execution and recomputation by running twice. [own: recompute and speculation both assume pure tasks]
- Picking a streaming engine for a job whose consumers read results once an hour. [own: an hourly batch is simpler to operate] [tools: db-clickhouse]
## Trade-offs
Micro-batching gives simple fault recovery, straggler handling and code shared with batch, at the cost of latency bounded below by the interval. Record-at-a-time gives the lowest latency but needs per-operator state checkpoints and careful recovery. Reverse toward record-at-a-time when the latency target drops below the interval you can sustain; reverse toward micro-batch or plain batch when recovery complexity, not latency, is the main pain.

Reversal trigger: Move to record streaming when the latency target is under 1 s; micro-batches are fine above 5 s. [own: one second is the latency below which batch overhead dominates]

## Failure modes
- Batch processing time exceeds the batch interval, so the queue of pending batches grows. Detect with processing time over interval ratio, alerting above 0.8.
- Recovery after node loss takes too long because lineage is long. Detect with time since last checkpoint and measured recovery time in drills.
- Speculative tasks duplicate an external effect. Detect with duplicate keys at the sink.
## Alternatives
- Log plus record-at-a-time stream processor, built with broker-kafka: wins under sub-second targets.
- Periodic batch loads into a column store, built with db-clickhouse: wins when freshness of minutes is enough.
- Micro-batch engine over a distributed dataset runtime: none in tree.
