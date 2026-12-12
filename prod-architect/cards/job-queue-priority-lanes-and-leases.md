---
id: job-queue-priority-lanes-and-leases
cite: paper:queues-databases
evidence: moderate
thresholds: derived
decision: how a shared background job queue keeps urgent work and small tenants from being starved, how long a worker may hold a job, and which signal says the queue is unhealthy
tools: broker-sqs, db-postgres, queue-postgres-jobs
related: queue-in-the-database, idempotency-and-retries, queue-delay-target-and-drop-policy, durable-workflow-execution, poison-message-and-dead-letter-policy, delayed-and-scheduled-delivery, consumer-fetch-batching-and-inflight-cap, queue-backlog-based-worker-scaling
---
## When
Preconditions: Several job classes and tenants share one worker pool, jobs are idempotent or can be made so, and classes differ in urgency (a receipt email versus a nightly report). [own: handing a job to a second worker is safe only for repeatable jobs]
Scale: More than 10 jobs per second at peak, or any job class whose p99 runtime exceeds the visibility timeout. [own: a job longer than the lease is handed to a second worker]
## Choose
- Use a separate queue or priority lane per urgency class, with a guaranteed worker share for each, so a flood in one lane cannot starve another. [own: a single FIFO makes the slowest class set everyone's wait]
- Cap in-flight jobs per tenant, or pick the next job round-robin across tenants, so one large submitter cannot occupy the whole pool. [own: without a cap one tenant's backlog is every tenant's wait]
- Age low-priority jobs upward after a bounded wait, so strict priority cannot starve them forever. [own: a steady high-priority stream otherwise never lets the lowest lane run]
- Set the lease or visibility timeout above the p99 runtime, and have long jobs extend it with a heartbeat; a job whose worker stops heartbeating returns to the queue. [own: a lease below runtime duplicates a running job]
- Enqueue in the same transaction as the business write when both live in one database, so a committed change never loses its job. [cite: paper:queues-databases] [tools: db-postgres, queue-postgres-jobs]
- Alert on the age of the oldest waiting job per lane, not on queue length. [own: length hides slow jobs; age measures the promise to the user]
## Avoid
- One shared lane for all classes with only a priority number and no worker share; the high lane then holds every worker. [own: strict priority starves everything below it]
- A heartbeat extension with no maximum; a stuck job then holds its slot forever. [own: a bounded total lease limits one hung worker]
## Trade-offs
Lanes and caps give predictable waits per class and tenant, and cost idle capacity when a lane is empty and more settings to tune. Reverse to one queue when classes and tenants are few and runtimes similar.

Reversal trigger: Add a lane when the oldest job in any class waits over 5 times its target, and set a lease at 3 times the p99 job time. [own: five times the target age means the lane is starving]

## Failure modes
- A lane starves while others run. Detect with oldest-job age per lane against its target.
- Duplicate execution after lease expiry. Detect with count of jobs started more than once per job id.
- One tenant dominates the pool. Detect with in-flight jobs per tenant as a share of workers.
## Alternatives
- Managed queue per lane with visibility timeouts, built with broker-sqs.
- Table with skip-locked polling and a lane column, see queue-in-the-database, built with db-postgres.
