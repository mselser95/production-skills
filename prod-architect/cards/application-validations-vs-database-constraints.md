---
id: application-validations-vs-database-constraints
cite: paper:feral-concurrency-control
evidence: strong
thresholds: derived
decision: whether integrity rules (uniqueness, foreign keys, value ranges) are enforced by application code that reads then writes, or declared in the database so concurrent requests cannot break them
tools: db-postgres, db-mysql, service-python, service-node
related: isolation-level-choice, snapshot-isolation-anomaly-handling, idempotency-and-retries, lost-update-prevention-choice, phantom-and-overlap-constraint-choice, global-limits-and-aggregates-across-shards, uniqueness-across-partitions-via-log
---
## When
Preconditions: The application runs more than one concurrent request or more than one instance against one database, and some rule must hold for all rows (no two accounts with one email, no order without its customer). [own: concurrency is what breaks check-then-write]
Scale: Any rule checked in code with more than 1 concurrent writer can be violated; the rate grows with write concurrency on the same key, so retries and double-clicks are enough to hit it. [own: two requests in the gap between read and write suffice]
## Choose
- Declare uniqueness as a unique index or constraint in the database, even when the framework also validates it, because a check-then-insert in application code lets two concurrent requests both pass. [cite: paper:feral-concurrency-control] [tools: db-postgres]
- Declare relationships as foreign keys with an explicit delete rule, since application-level association checks can leave orphans under concurrent deletes. [cite: paper:feral-concurrency-control] [tools: db-mysql]
- Know which rules are safe in application code: a check that depends only on the row being written (format, range) cannot be broken by a concurrent writer. [cite: paper:feral-concurrency-control]
- Keep the application validation for user-facing messages, and map the database's constraint error to the same message, so both layers agree. [own: users get one message whichever layer fired] [tools: service-python, service-node]
- For a rule that spans rows and that no declarative constraint expresses (a sum limit), use a serializable transaction or an explicit row lock on a guard row. [own: only serialization prevents cross-row races]
- Audit existing code for check-then-write validations and count which ones have a matching database constraint. [own: the unmatched ones are the exposure list]
```sql
CREATE UNIQUE INDEX CONCURRENTLY account_email_key ON account (email);
ALTER TABLE account ADD CONSTRAINT account_email_key UNIQUE USING INDEX account_email_key;
ALTER TABLE orders ADD CONSTRAINT orders_customer_fk
  FOREIGN KEY (customer_id) REFERENCES customer (id) ON DELETE RESTRICT NOT VALID;
ALTER TABLE orders VALIDATE CONSTRAINT orders_customer_fk;
```
## Avoid
- Trusting framework uniqueness validation alone; it runs as a separate query before the insert. [own: the window between query and insert is open]
- Raising isolation to serializable everywhere instead of declaring a simple unique index; it costs aborts on every hot table. [own: an index serializes only the conflicting key]
- Adding a constraint to a large live table without validating existing rows first; the migration fails or locks. [own: existing violations block the constraint]
## Trade-offs
Database constraints make integrity hold under any concurrency and any client, at the cost of schema migrations and handling one more error type. Application validations give nicer messages and portability but are not safe under concurrency for rules that span rows. Reverse toward app-only checks only for rules confined to one row; reverse toward constraints the first time a duplicate or orphan is found in production.

Reversal trigger: Move a rule from the database to the application only when the constraint's lock wait or migration cost keeps p99 writes above budget by over 20% and the rule is advisory rather than an invariant. [own: a fifth extra write latency is where teams start to bypass constraints]

## Failure modes
- Duplicate rows that the application believed impossible. Detect with a periodic query counting duplicates per supposedly unique column.
- Orphaned child rows after concurrent deletes. Detect with an anti-join count of children without parents.
- Constraint errors surface as 500s. Detect with error responses by database error code.
## Alternatives
- Declarative constraints in a relational database, built with db-postgres or db-mysql: wins for uniqueness and references.
- Serializable transactions for multi-row rules, built with db-postgres: wins when no constraint expresses the rule.
- Document store with unique indexes only, built with db-mongo: references stay in code there.
