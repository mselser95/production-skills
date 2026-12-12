---
id: stream-joins-and-state
cite: paper:dataflow-model
evidence: moderate
thresholds: derived
decision: where the other side of a stream join lives and as of which time it is read, so that results are correct and reprocessing reproduces them
tools: broker-kafka
related: stream-processing-semantics, change-data-capture, log-vs-queue-messaging, derived-data-and-reprocessing, stream-checkpoints-and-event-time-policy
---
## When
Preconditions: You know each input's key, its out-of-order bound in seconds, the state bytes per key, and whether the other side is a stream of events or a table that changes. [own: these inputs size the state and choose the join form]
Scale: State = keys x bytes per key x retention window; restore time after a failure is state / restore throughput, so 10 GB at 100 MB/s is 100 s of unavailability per task unless a standby holds the state. [own: arithmetic on an assumed restore rate]
## Choose
- Decide the time semantics first: a join that reads the table as of the event's own time gives the same answer on reprocessing, while one that reads the latest table value changes its results every time the stream is replayed after the table moved. [own: reproducibility follows from which table version is read]
- For an as-of-event-time join keep a versioned copy of the table (key, valid-from, value) fed from its change log and look up the version valid at the event time; keep versions at least as long as the lateness bound plus the longest replay you intend. [own: version retention follows from lateness and replay horizon] [tools: broker-kafka]
- For a latest-value enrichment accept non-reproducible replays, keep the table as a local copy fed from its change log keyed like the stream, and never make a remote call per event. [own: latest-value joins trade reproducibility for state size] [tools: broker-kafka]
- Table-table joins: keep both sides as materialised change logs; a change on either side emits a retraction of the old joined row and an insertion of the new one, so downstream consumers must handle updates, not only appends. [own: the result is itself a changing table]
- Event-event joins: join within a window equal to the largest expected gap between matching events plus the lateness bound, then drop the state. [cite: paper:dataflow-model]
- Co-partition the inputs by the join key with the same partition count. [own: matching keys must meet in one task] [tools: broker-kafka]
- Use event time with a watermark and choose a lateness policy per pipeline: drop, side output, or update the result. [cite: paper:millwheel]
- Choose the checkpoint interval from the replay you can tolerate: after a failure the task reprocesses at most interval x event rate events, about half of that on average if failures fall uniformly between checkpoints. [own: replay is bounded by the distance back to the last checkpoint]
- Keep each task's per-key state in a store local to that task and write every change to a compacted changelog of the same log system; a failed task rebuilds its store by rereading the changelog, so the restore time is the changelog size over the replay rate, and a task restarted on the host that still holds its store files only has to catch up on the tail. Fall back to a remote store only when tasks move between hosts so often that the local files are rarely reused. [cite: paper:samza-stateful-stream-processing]
## Avoid
- A database call per event in the hot path. [own: throughput becomes bounded by the database's latency]
- State with no time to live. [own: the state would grow without any bound]
- Joining on processing time when producers have different delays. [own: matches depend on arrival jitter, not on when events happened]
## Trade-offs
A versioned local copy costs state and retention but gives reproducible replays; a latest-value copy is smaller and silently changes history on replay. Remote lookups are simplest and cost latency and load; use them only for small reference data with a time to live equal to the staleness you accept.

Reversal trigger: Move the other join side to a table lookup when its state exceeds 50% of task memory or changes over 1000 times per second. [own: half of task memory leaves room for window state]

## Failure modes
- State grows without limit. Detect with state size per task trending up over days.
- Replay yields different join results than the first run. Detect by replaying a fixed day in CI and comparing outputs.
- Late events silently dropped. Detect with a late-drop counter per stream.
## Alternatives
- Log-based pipeline with topics as the change logs, built with broker-kafka.
- Cached lookup tables, built with cache-redis (latest-value only).
- Periodic batch join, see batch-pipeline-design; none in tree as a module.
