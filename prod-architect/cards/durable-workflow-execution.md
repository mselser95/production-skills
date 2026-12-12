---
id: durable-workflow-execution
cite: paper:durable-functions
evidence: moderate
thresholds: derived
decision: how to run a long multi-step process that must survive crashes - durable workflow engine, hand-coded saga, or state table plus queue
tools: db-postgres, broker-sqs, broker-kafka
related: cross-service-transactions, idempotency-and-retries, job-queue-priority-lanes-and-leases, faas-fit-for-data-heavy-workloads, delayed-and-scheduled-delivery
---
## When
Preconditions: A business process spans several steps or services, lasts longer than one request (minutes to days, with waits for people or timers), and a crash midway must resume rather than restart. Check it by listing the steps, which ones have side effects outside your database, and the longest wait.
Scale: At least three steps with external side effects, or any wait longer than one request timeout, is where ad hoc code starts to leak half-done states. [own: planning heuristic, below that a single transaction or one retry loop is simpler] Numeric bar: 3 or more steps with side effects. [own: three side-effecting steps is where partial failure states multiply]
## Choose
- For the compensation design of a cross-service process (reverse-order compensations, outbox), follow the cross-service-transactions card; this card adds only how the process is executed and resumed. [own: pointer to the card that owns the saga rules]
- When the process has few steps and one owner, build it as a state table plus a queue: one row per instance holding the current step and its inputs, advanced by a worker that claims the row and writes the next state in one transaction. [own: the cheapest durable form when volume is modest] [tools: db-postgres, broker-sqs]
- When many processes, long timers or fan-out and fan-in exist, use a durable workflow engine whose orchestration code is replayed from a recorded history of completed steps. No engine ships in the tree, so adopting one is a new dependency to run and upgrade. [cite: paper:durable-functions]
- Keep orchestration code deterministic: no wall clock, random numbers, direct I/O or iteration over unordered maps inside it; side effects live only in activities that the orchestrator calls. [cite: paper:durable-functions]
- Make every activity idempotent with a key derived from instance id and step, because an activity can run twice when a result is lost before it is recorded. [cite: paper:durable-functions]
- Version running instances: either pin an instance to the code version that started it, or branch on a recorded version marker, since changed code replayed against old history diverges. [own: follows from replay needing identical decisions]
- Use durable timers recorded in the state, not sleeping threads, so a restart does not lose or restart the wait. [own: a sleeping thread dies with the process]
```sql
CREATE TABLE workflow_instance (
  id uuid PRIMARY KEY,
  step text NOT NULL,
  state jsonb NOT NULL,
  code_version int NOT NULL,
  wake_at timestamptz,
  claimed_until timestamptz
);
CREATE INDEX workflow_due ON workflow_instance (wake_at) WHERE step <> 'done';
```
## Avoid
- Holding a database transaction or lock open across the whole process; it cannot span services or waits. [cite: paper:sagas]
- Compensations that are not themselves retryable and idempotent. [own: a failed compensation leaves a stuck instance]
- Deploying changed orchestration logic while instances are in flight without a versioning plan. [own: replay divergence corrupts in-flight instances]
- Building a general workflow engine inside the service when a state table and a queue meet the need. [own: the engine is a product with its own failure modes]
## Trade-offs
An engine gives timers, history and replay for free, and costs a runtime to operate plus the determinism discipline on every author. The state table is transparent and queryable but you write the claim, retry and timer logic yourself. A saga gives up isolation, so other readers see intermediate states; design for them.
Reverse to a lighter form when only one or two instances ever run in parallel and no waits exist; reverse to an engine when the hand-built table starts to need timers, fan-in and versioning together. [own: signals that the table has become an engine]

Reversal trigger: Drop the workflow engine when fewer than 3 steps carry side effects and no wait exceeds the request timeout; move to it when over 1 manual repair of half-done state occurs per month. [own: one manual repair a month is the cost of an engine's upkeep]

## Failure modes
- Non-deterministic orchestration code causes replay divergence after a deploy. Detect with a replay test over recorded histories in CI and an engine error counter.
- Stuck instances from a lost wake-up or a dead worker. Detect with the age of the oldest instance per step.
- Duplicate side effects from activity retries. Detect with duplicate idempotency keys at the downstream service.
- Compensation fails repeatedly. Detect with the count of instances parked in a compensating state.
## Alternatives
- State table plus claim loop, built with db-postgres: wins for a handful of steps and one team.
- Queue-driven steps, built with broker-sqs: wins when each step is an independent worker with its own retry policy.
- Event log driven choreography, built with broker-kafka: wins when many consumers react to the same facts and replay matters.
- Durable workflow engine, none in tree: wins for long timers and large fan-out once you accept running it.
