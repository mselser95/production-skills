---
id: exactly-once-read-process-write
cite: paper:kafka-consistency-completeness
evidence: moderate
thresholds: derived
decision: whether a stream processor that reads a log, updates state and writes results commits all three atomically, or relies on at-least-once delivery plus idempotent sinks
tools: broker-kafka, db-postgres
related: stream-processing-semantics, idempotency-and-retries, stream-checkpoints-and-event-time-policy
---
## When
Preconditions: Input and output both live in the same log system, the processor keeps local state (counts, joins, windows), and a duplicate or missing output has a business cost. [own: atomic commit is only possible inside one system]
Scale: Transactions add a commit per batch, so with a 100 ms commit interval output becomes visible to read-committed consumers about 100 ms later; acceptable unless the end-to-end budget is under a few hundred ms. [own: visibility waits for the commit marker]
## Choose
- Commit the consumed input offsets, the state changes and the produced output in one transaction on the log, so after a crash either all three advance or none does. [cite: paper:kafka-consistency-completeness]
- Keep processor state as a changelog topic in the same log, so restoring state is replaying a log that the same transactions protect. [cite: paper:kafka-consistency-completeness]
- Have downstream consumers read only committed records, otherwise they see output from aborted attempts. [cite: paper:kafka-consistency-completeness] [tools: broker-kafka]
- Handle late, out-of-order input by emitting revised results for a window rather than blocking until all input has arrived, [cite: paper:kafka-consistency-completeness]
- Bound how late input may still revise a window, and drop or side-log anything later, so state for old windows can be freed. [own: unbounded lateness keeps every window's state forever]
- When the sink is outside the log (a database, an external API), switch to at-least-once with an idempotent write keyed by input offset or event id. [own: no shared transaction spans both systems] [tools: db-postgres]
- Make sure a zombie copy of a processor cannot commit: the older exactly-once mode fences by a stable transactional id per input partition, while the current mode fences through the consumer group generation attached to each offset commit. [own: two live copies would both commit otherwise]
```yaml
# stream processor
processing.guarantee: exactly_once_v2
commit.interval.ms: 100
```
```yaml
# plain downstream consumer
isolation.level: read_committed
```
## Avoid
- Claiming exactly-once for side effects outside the log, such as sending an email per record. [own: external effects are not rolled back on abort]
- Very short commit intervals to cut latency; per-transaction overhead then dominates throughput. [own: fixed cost per commit divided by fewer records]
- Consumers in read-uncommitted mode downstream of a transactional producer. [own: aborted output becomes visible to them]
## Trade-offs
Atomic read-process-write removes duplicate and lost output inside the log at the cost of commit latency, coordinator load and stricter consumer settings. At-least-once with idempotent sinks is simpler, works with any sink, and moves the dedup cost to the writer. Reverse toward idempotent sinks when most outputs leave the log; reverse toward transactions when the pipeline is log to log and duplicates show up in reconciliations.

Reversal trigger: Use idempotent sinks with at-least-once delivery when atomic commit adds over 20% to throughput cost or the sink cannot join the commit. [own: a fifth of throughput lost to atomic commit exceeds idempotent sink cost]

## Failure modes
- Long-running open transaction blocks read-committed consumers on that partition. Detect with the last-stable-offset lag versus the high watermark per partition.
- Zombie instance after a network split keeps producing. Detect with producer fencing errors per transactional id.
- Revisions arrive after downstream already acted on the first result. Detect with count of updates per window key after the first emission.
## Alternatives
- Transactional log-to-log processing, built with broker-kafka: wins when input, state and output all live in the log.
- At-least-once consumer with idempotent upsert, built with db-postgres: wins when the sink is a database.
- Queue with per-message delete after processing, built with broker-sqs: wins for independent tasks without shared state.
