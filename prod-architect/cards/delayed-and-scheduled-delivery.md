---
id: delayed-and-scheduled-delivery
cite: paper:durable-functions
evidence: moderate
thresholds: derived
decision: where a "do this later" message waits: a broker delay, a due-time table swept into a queue, or a durable timer inside a workflow engine
tools: none
related: queue-in-the-database, durable-workflow-execution, job-queue-priority-lanes-and-leases, poison-message-and-dead-letter-policy, webhook-delivery-to-third-parties
---
## When
Preconditions: Work must run at a stated future time (reminder, expiry, retry after a day), the delay is known when the message is created, and a missed or doubled firing has a business cost you can name. [own: lateness tolerance decides the sweep interval]
Scale: Delays from seconds to months, more than 1000 pending timers, or any delay above 15 minutes, which is past the per-message delay limit of SQS (other brokers differ; check yours). [own: that limit is the vendor's documented figure, not a paper's]
## Choose
- For a delay under 15 minutes with no need to cancel, on a standard SQS queue use the per-message delay (FIFO queues only offer a queue-wide delay, and the shipped orders queue is FIFO with none declared). [own: vendor-documented limit; cheapest option with no new storage]
- For longer delays or any cancel, keep a timer table (id, due_at as an absolute UTC instant, payload, state) with an index on due_at, and a sweeper that claims due rows in small batches with skip-locked and enqueues them. [own: a due-time index turns the scan into a range read]
- Write the timer row in the same transaction as the business change, so a committed change never loses its timer and a rolled-back one leaves none. [cite: paper:queues-databases]
- When the wait is one step inside a longer multi-step process, use the workflow engine's own durable timer, which survives restarts without a worker holding a slot. [cite: paper:durable-functions]
- Size the sweep interval at one fifth of the lateness you accept (30 s of tolerance means a 6 s tick), and keep the batch size so one tick finishes well inside the interval. [own: 30 / 5 = 6 s]
- Store absolute due times, never "in N seconds", and let the consumer re-check the state when the message fires. [own: a cancelled or changed timer must not act on stale intent]
## Avoid
- A handler that sleeps until the due time while holding its lease. [own: it occupies a worker for the whole delay and the lease expires first]
- Cancelling by deleting from a broker you cannot address by id; mark the timer row cancelled and let the check at fire time drop it. [own: most queues cannot remove one in-flight delayed message]
- One sweeper instance with no claim step; a second replica then fires every timer twice. [own: two scanners see the same due rows]
## Trade-offs
The table costs a sweeper and a small polling load but gives cancel, query and exact audit of what is pending. Broker delay costs nothing to run and cannot be listed or cancelled. A workflow timer is the simplest for one process and wasteful as a general timer service for millions of unrelated reminders.

Reversal trigger: Move from a due-time table to a workflow timer when delays exceed 24 hours or more than 1 million pending items exist; use a broker delay only for delays under 1 hour. [own: a day is the longest delay a table sweep stays cheap]

## Failure modes
- Timers fire late or in a burst after sweeper downtime. Detect with the age of the oldest row whose due_at is in the past.
- A timer fires twice. Detect with count of fired events per timer id above one; the consumer's state re-check should make it harmless.
- Pending table grows without bound. Detect with row count by state and the age of the oldest fired row not yet deleted.
## Alternatives
- Broker per-message delay on a standard managed queue; broker-sqs declares no delay today.
- Timer table plus sweeper hosted in the primary database (db-postgres hosts it; the module ships no timer table, sweeper or skip-locked claim).
- Workflow-engine timer, see durable-workflow-execution; none in tree.
