---
id: stream-joins-and-state
cite: paper:dataflow-model
evidence: moderate
thresholds: derived
decision: how streams are joined and enriched, where the join state lives, and how long it is kept
tools: broker-kafka, cache-redis
related: stream-processing-semantics, change-data-capture, log-vs-queue-messaging, derived-data-and-reprocessing
---
## When
Preconditions: You know each stream's key, its out-of-order bound in seconds, the size of the state per key in bytes, and the join type (stream-stream, stream-table, table-table). [own: intake checklist, a judgement call of this card]
Scale: State must fit the budget: keys times bytes per key times retention window; above 10 GB per task, local state restore after failure becomes slow (minutes). [own: planning arithmetic and threshold, a judgement call of this card]
## Choose
- Stream-table enrichment: keep the table as a local, changelog-fed copy keyed like the stream, so lookups are local and no remote call per event. [own: locality rule, a judgement call of this card] [tools: broker-kafka]
- Stream-stream: join within a time window equal to the largest expected gap plus the lateness bound; drop state after the window. [cite: paper:dataflow-model]
- Co-partition both inputs by the join key with the same partition count. [own: co-partition rule, a judgement call of this card] [tools: broker-kafka]
- Use event time with a watermark; decide lateness policy (drop, side output, update result) per pipeline. [cite: paper:millwheel]
- Remote lookups only for tiny, slow-changing reference data, cached with a time to live of 60 seconds or more. [own: planning figure, a judgement call of this card] [tools: cache-redis]
- Checkpoint state at an interval of 10 to 60 seconds and test restore time against the recovery objective. [own: planning band, a judgement call of this card]
## Avoid
- A database call per event in the hot path. [own: throughput, a judgement call of this card]
- Unbounded state with no time to live. [own: memory growth, a judgement call of this card]
- Joining on processing time when producers have different delays. [own: wrong results, a judgement call of this card]
## Trade-offs
Local state is fast and costs restore time; remote lookups are simple and cost latency and load. Reverse to a lookup when state per task grows beyond restore budget.
## Failure modes
- State grows without limit. Detect with state size per task rising over days.
- Join misses because inputs are not co-partitioned. Detect with unmatched ratio against a batch recomputation.
- Late events silently dropped. Detect with late-drop counter per stream.
## Alternatives
- Log-based pipeline, built with broker-kafka.
- Cached lookup tables, built with cache-redis.
- Periodic batch join, see batch-pipeline-design; none in tree as a module.
