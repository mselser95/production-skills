---
id: incremental-processing-with-notifications
cite: paper:large-scale-incremental-processing
evidence: moderate
thresholds: derived
decision: whether a continuously changing dataset is kept up to date by rerunning a batch over everything or by small transactions that react to each change
tools: db-postgres, broker-kafka
related: derived-data-and-reprocessing, batch-pipeline-design, transaction-scope-and-entity-groups, serializable-snapshot-retry-design
---
## When
Preconditions: A large derived table (index, aggregate, link graph) must stay fresh while only a small share of the input changes per cycle, and a refresh may be seconds late, not milliseconds. [own: observer-style updates run as multi-step transactions, so they are slow per row]
Scale: Change share per cycle under about 10 percent of rows, assuming an incremental update costs ten times the per-row cost of a batch pass (break-even is 1 / 10). [own: break-even share equals 1 divided by the per-row cost ratio]
## Choose
- Run the update as a transaction over the stored table under snapshot isolation, with start and commit timestamps from one timestamp source, so each observer sees a consistent view while writers continue. [cite: paper:large-scale-incremental-processing]
- Trigger work by a change notification on a row or column, and let several changes to the same row collapse into one run; the observer must read current state, not the event. [cite: paper:large-scale-incremental-processing]
- Commit multi-row updates with a primary lock plus secondary locks so a crashed client leaves a lock that a later reader can resolve by checking the primary, with no central lock manager. [cite: paper:large-scale-incremental-processing]
- Keep the full batch job as the repair path: rerun it when the observer logic changes, because notifications only reach rows that changed afterwards. [own: a changed rule leaves untouched rows stale until a full pass]
- Measure the change share per cycle before building; stay in batch above the break-even share. [own: the break-even derivation above sets the cutoff]
## Avoid
- Using observers for an aggregate that every change touches, such as a global counter; all writers then contend on one row and abort each other. [own: one hot row serialises every transaction]
- Relying on a notification as a delivery guarantee for one specific event; notifications are found by scanning for changed rows and may be collapsed (several changes, one run), so a periodic full pass is still needed to catch changes a scan missed. [own: collapsed notifications carry no per-event guarantee]
## Trade-offs
Freshness improves from the batch period to seconds, at the cost of per-row latency, lock cleanup and a timestamp source that every transaction touches. Reverse to batch when the change share rises above break-even or when a day-late result is acceptable.
## Failure modes
- Timestamp source becomes the bottleneck or goes unreachable. Detect with timestamp request latency and the age of the oldest open transaction.
- Orphaned locks after a client crash stall readers. Detect with lock age per row and the count of lock resolutions per minute.
- Notification backlog grows faster than observers drain it. Detect with the oldest pending notification age against the freshness target.
## Alternatives
- Rerun a full batch over the data, see batch-pipeline-design, with db-postgres or object storage as source.
- Stream the changes through a log and update the derived table from a consumer, built with broker-kafka.
