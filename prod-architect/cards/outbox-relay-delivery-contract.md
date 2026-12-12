---
id: outbox-relay-delivery-contract
cite: paper:queues-databases
evidence: moderate
thresholds: derived
decision: whether a state change and its outgoing event leave one database through a transactional outbox with a polling relay, through log-based change capture, or as a dual write, and what delivery promise the outbox gives
tools: db-postgres
related: queue-in-the-database, change-data-capture, cross-service-transactions, idempotency-and-retries, webhook-delivery-to-third-parties
---
## When
Preconditions: The event is a business message that must leave with the change (not a mirror of rows), you know the events per second, the number of consumers, the longest transaction the application runs, and whether a consumer can dedupe on a key. [own: the outbox promises at-least-once per key, so the consumer's dedupe is part of the design]
Scale: One polling relay is the fit while a claim of 100 rows stays cheap: the module measured 108 buffers and 0.3 ms whether the table held 200000 one-row keys or one key of 50000 rows, with a bound asserted at under 5000 buffers and 500 ms. [own: figures measured on one pinned PostgreSQL image, re-measure on yours]
## Choose
- Write the event as a row in the same transaction as the business change, so both commit or neither does; never write to the database and the broker as two requests. [cite: paper:queues-databases]
- Run the relay with a row lock and skip-locked claiming so two relays never take the same row, and mark a row only after the sink acknowledged it, inside the transaction that holds the lock. [own: a mark before the acknowledgement loses an event on a crash, a mark after it only repeats one]
- Give every event a key and a dedup key, accept order per key only, and make the consumer dedupe on the dedup key. [own: a crash between the sink's acknowledgement and the mark delivers the row again]
- Keep every transaction that writes outbox rows short: one open WRITING transaction (one that holds a transaction id) holds back the publishing of newer rows until it ends, and set the sink's own timeout well below the relay role's 60 s idle-in-transaction limit. [own: the server ends a longer batch and the mark is lost]
- Move to log-based capture when events exceed what one polling relay can drain, when several consumers want the table's changes, or when commit order across keys matters; plan its replication slot and log retention cap. [own: polling cost and per-key order stop being enough at that point]
## Avoid
- A dual write from the application to the database and a broker, since one of the two fails alone and they diverge. [cite: paper:queues-databases]
- Promising exactly-once or global order from the outbox; it offers neither, and one hot key publishes only one row per batch. [own: head-of-line ordering per key trades throughput for order]
- Deleting rows that were never published, or treating the relay role as a service role: it can read every payload and mark any row. [own: payloads can hold personal data and the role is a pipeline role]
## Trade-offs
The outbox costs one extra insert per event and a relay to operate, and gives atomicity and per-key order without a replication slot. Log capture removes the polling and the extra insert and costs an operated reader and a slot that retains log files until consumed. Reverse to log capture when the relay's backlog age exceeds the freshness promise at the relay's own batch size.

Reversal trigger: Move from a polling relay to log-based capture when polling adds over 1 s of delay or relay load passes 5% of database CPU. [own: one second of polling delay is visible in user flows]

## Failure modes
- A poisoned event parks its key while other keys flow: detect with the poison-state count and alert on any non-zero value held for the paging window.
- A long transaction stalls publishing: detect with oldest-unpublished-row age against the longest allowed transaction.
- A relay down or too slow: detect with unpublished backlog count and age, alerting before the age reaches the consumer's freshness promise.
- Not proven by the module: the shipped sinks are a file, standard output and test doubles, so a broker sink, a relay image, a metrics scrape and the log-capture variant are not delivered, and the duplicate bound is per key and per relay process.
## Alternatives
- Outbox overlay of the database module, built with db-postgres (the `db/outbox` directory, started with its own compose file): wins for business events at one relay's volume.
- Log-based change capture, built with db-postgres logical decoding feeding broker-kafka, see change-data-capture: wins for several consumers or high volume; the outbox overlay does not ship this variant.
- A queue table inside the same database, built with db-postgres, see queue-in-the-database: wins when the work happens in that database and no broker is involved.
- Saga steps over a broker, built with broker-kafka, see cross-service-transactions: the outbox is how each step publishes safely.
