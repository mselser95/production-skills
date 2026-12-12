---
id: incremental-processing-with-notifications
cite: paper:large-scale-incremental-processing
evidence: moderate
thresholds: derived
decision: once incremental maintenance is chosen (see materialised-view-refresh-strategy for that choice), whether it runs as transactional observers over the stored table or as a stream consumer, and how locks, timestamps and notifications are handled
tools: db-postgres, broker-kafka
related: derived-data-and-reprocessing, batch-pipeline-design, materialised-view-refresh-strategy, transaction-scope-and-entity-groups, serializable-snapshot-retry-design
---
## When
Preconditions: Incremental maintenance of a large derived table (index, aggregate, link graph) is already chosen over a rebuild, using the change-share figure in materialised-view-refresh-strategy, and a refresh may be seconds late, not milliseconds. [own: observer-style updates run as multi-step transactions, so they are slow per row]
Scale: Freshness target in seconds with observers committing multi-row transactions; a target under 1 s points to a stream consumer instead. [own: lock resolution and timestamp round trips put a floor of seconds on observer latency]
## Choose
- Run the update as a transaction over the stored table under snapshot isolation, with start and commit timestamps from one timestamp source, so each observer sees a consistent view while writers continue. [cite: paper:large-scale-incremental-processing]
- Trigger work by a change notification on a row or column, and let several changes to the same row collapse into one run; the observer must read current state, not the event. [cite: paper:large-scale-incremental-processing]
- Commit multi-row updates with a primary lock plus secondary locks so a crashed client leaves a lock that a later reader can resolve by checking the primary, with no central lock manager. [cite: paper:large-scale-incremental-processing]
- Choose observers when one update must read and write several rows consistently (a link graph, an index entry plus its counter); choose a stream consumer when each change maps to an independent per-key update that needs no multi-row read. [own: only the observer transaction gives a consistent multi-row read-write, while per-key updates need no lock round trips]
- When a step must run only after all input of a logical round has arrived, and not merely after something changed, use per-timestamp completion notices from a dataflow that tracks progress, because change notifications may collapse and say nothing about completeness; keep change notifications where a rerun on current state is always safe. [cite: paper:naiad]
## Avoid
- Using observers for an aggregate that every change touches, such as a global counter; all writers then contend on one row and abort each other. [own: one hot row serialises every transaction]
- Relying on a notification as a delivery guarantee for one specific event; notifications are found by scanning for changed rows and may be collapsed (several changes, one run), not lost, so an observer must read current state and be safe to run again. [own: collapsed notifications carry no per-event guarantee]
## Trade-offs
Freshness improves from the batch period to seconds, at the cost of per-row latency, lock cleanup and a timestamp source that every transaction touches. Reverse to a stream consumer when the freshness target falls under 1 s, or to a rebuild when the change-share figure in materialised-view-refresh-strategy is exceeded.

Reversal trigger: Return to scheduled full refresh when observer work adds over 10% to write latency or change volume exceeds 20% of the table per refresh. [own: a tenth extra write latency is where owners complain]

## Failure modes
- Timestamp source becomes the bottleneck or goes unreachable. Detect with timestamp request latency and the age of the oldest open transaction.
- Orphaned locks after a client crash stall readers. Detect with lock age per row and the count of lock resolutions per minute.
- Notification backlog grows faster than observers drain it. Detect with the oldest pending notification age against the freshness target.
## Alternatives
- Rerun a full batch over db-postgres data, see materialised-view-refresh-strategy for when and batch-pipeline-design for how.
- Stream the changes through a log and update the derived table from a consumer, built with broker-kafka.
