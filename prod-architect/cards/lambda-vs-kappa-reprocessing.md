---
id: lambda-vs-kappa-reprocessing
cite: paper:questioning-the-lambda-architecture
evidence: anecdotal
thresholds: derived
decision: whether a derived view is kept correct by a batch layer plus a speed layer (lambda), by one stream job that is replayed from the log to rebuild (kappa), or by batch alone
tools: broker-kafka
related: derived-data-and-reprocessing, stream-checkpoints-and-event-time-policy, log-retention-and-compaction-choice, batch-pipeline-design, derived-data-reconciliation-audit
---
## When
Preconditions: A derived view must be fresher than a batch run allows, you know the retained log volume and replay throughput, whether the logic can be written once for bounded and unbounded input, and how often logic changes. [own: replay time decides whether rebuilding by replay is practical]
Scale: Replaying 30 days at 200 GB per day is 6 TB; at 500 MB per second that is 12000 s, about 3.3 hours, and the log must retain all 30 days. [own: 30 x 200 = 6000 GB, 6000000 / 500 = 12000 s]
## Choose
- Choose batch alone when a delay of the batch interval is acceptable; the second path costs more than the freshness it buys. [own: every added path is a second implementation to keep equal]
- Choose a single stream job replayed from a retained log when the logic can run on bounded and unbounded input alike; rebuild by starting a new job from the log's start and switching readers when it catches up. [cite: paper:questioning-the-lambda-architecture] [tools: broker-kafka]
- Choose lambda only when the stream path is allowed to be approximate and the batch path corrects it, and give both paths one shared specification and a comparison job. [cite: paper:questioning-the-lambda-architecture]
- Size retention to cover the longest rebuild you will ever run plus the time to run it: retention at least the rebuild window plus 2x the replay time. [own: logic bugs found late need the old events still present]
- Use one engine that runs the same program on bounded and unbounded data where possible, and event time with watermarks for correctness. [cite: paper:apache-flink]
## Avoid
- Two code paths for the same answer with no automated equality check; they drift and the dashboards disagree. [cite: paper:questioning-the-lambda-architecture]
- Replay as the only repair for a source that is compacted or expired; events that no longer exist cannot be replayed. [own: compaction keeps the latest value per key and drops the history]
- Switching readers to the rebuilt view without a comparison against the live one. [own: a rebuild with the bug fixed and a second bug introduced looks green until compared]
## Trade-offs
Kappa removes the second implementation and costs a long-retention log and replay capacity; lambda keeps a proven batch path and costs two implementations and a reconciliation. Move from lambda to a replayed single path when the batch and stream results have disagreed twice in a quarter.

Reversal trigger: Go to batch alone when freshness above 1 hour is acceptable; use kappa when replay of the retained log finishes inside the rebuild window, for example under 8 hours. [own: eight hours fits an overnight rebuild window]

## Failure modes
- Rebuild finishes after the log's start was trimmed: detect with the oldest retained offset against the job's start offset before launching.
- Two paths disagree: detect with a periodic comparison of aggregates and alert beyond a stated tolerance.
- Replay overloads the sink: detect with sink write latency during the rebuild and throttle the replay rate.
## Alternatives
- Retained log with replay, built with broker-kafka: its topics are declared as code with retention and cleanup policy checked, so the retention for a replay window is a reviewed setting; the dev setup is one node, and the three-controller layout is documented and not run.
- Batch recomputation of the whole view from the source store, see batch-pipeline-design: wins when freshness of hours is enough; none in tree as a module.
- Change capture feeding the view, built with db-postgres, see change-data-capture and derived-data-and-reprocessing.
