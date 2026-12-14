# The decision loop, per concern

For every concern the workload touches, fill one block. Skipped concerns get one line with the reason.

```
Concern: <name>
Options: A <one line> | B <one line> | C <one line>
Card: <card id(s)> (evidence, thresholds as printed) | [own: reasoning] + card missing: <topic>
Rule applied: <the card's Choose/Avoid bullet, in your words>
Numbers: <intake rows and the values that make it apply>
Decision: <option>   Reversal cost: R0 | R1 | R2 | R3 | R4 (scale below; the ADR carries it per option)
Reversal trigger: <metric, threshold, window at which you would choose differently>
Tool: <module ids> | no module: gap | none (process)
```

## Concerns and the question each answers

- Data model and storage engine: what are the entities, keys and access paths; relational, document or log-shaped. Default: one relational database, normalised, until an access path or volume number refuses it.
- Replication and partitioning: is one primary enough for the write rate and the recovery time; if not, which key splits the data evenly. Default: single primary, a standby for durability, no partitioning.
- Consistency and transactions: per operation, what may be stale and for how long; what must commit atomically. Default: transactions inside the one database; stale reads only where the human gave a staleness budget.
- Caching: only for a read-heavy path whose latency target the store cannot meet. Name the staleness budget and the invalidation rule, or do not cache.
- Async, queues, streams: only for work that must outlive the request, absorb bursts, or fan out. Name delivery semantics and who deduplicates.
- API style: pick by client needs (who calls, how often, how large); name the versioning rule.
- Deployment topology: one deployable by default; split along an ownership or scaling number, never along a diagram.
- Observability: for each risk in `risks.md`, the signal that shows it. Design the signal with the feature.
- Failure modes: for each dependency, what happens when it is slow, down or wrong; timeouts, retries with limits, idempotency.
- Security boundaries: trust boundaries, who may read what, tenancy isolation, secrets, audit trail.
- Cost: the monthly figure at the stated numbers, and the line that dominates it.

## Extra procedures

- Multi-tenancy: pick the isolation level from intake (logical: tenant key on every row plus an enforced filter; physical: schema or database per tenant, only if regulation or a noisy-neighbour number demands). Write the test that proves no query escapes the filter. Trigger: one tenant above a stated share of load.
- Schema evolution: every change is expand, migrate, contract; each step deployable alone; the old and new code both run during the step. Write the rollback of each migration, or mark it one-way and ask the human.
- Transactional versus reporting storage: if reports scan a large share of the rows (intake: reporting load) or must not slow the write path, give them a separate read path (replica or copy) with the freshness bound from intake; otherwise same store.
- Idempotency and backpressure: every retried operation gets a key and a dedup window; every queue gets a bound and a rule when full (reject, shed or slow the producer). Name which.
- Partition key, skew and ordering: pick the key from the access path; compute the share of the hottest key against an even split; ordering holds only inside one key, say so; write the number at which the hot key is split.

## Rules of the loop

1. Options come first, at least two real ones, the boring one always among them.
2. The card decides, not preference. If two cards disagree, say so and let the numbers choose.
3. A number must appear in "Numbers" for any option that adds a moving part. No number, no added part.
4. The reversal trigger is measurable and has a window; "if it gets slow" is not a trigger.
5. Reversal cost R3 or R4 makes the decision a step-5 checkpoint; R0 to R2 is cheap to try: short trigger window, no checkpoint.
6. Decisions that depend on each other (consistency and replication, topology and tenancy) are written side by side and checked for contradiction before the ADR is final.

## Reversal cost scale

Level = the HIGHEST of: people-hours to undo after the trigger window (steps x people x hours, review and deploy waits included), data at risk (records written in the new shape by then), blast radius (who must act). No tested undo path: R4.

| Level | Decision kind | Undo cost | Data at risk |
|---|---|---|---|
| R0 | config flag, env var, threshold | under 1 person-hour | none |
| R1 | code or deploy change, no new state shape | up to 1 person-day | none |
| R2 | process or topology: CI merge policy, team workflow, a queue, an ownership split | 1-5 person-days, grows with headcount | in-flight work |
| R3 | contract or schema with a way back: API version, expand-contract step, new replica | 1-4 person-weeks | recoverable |
| R4 | data migration with backfill, key change, destructive step | over 4 person-weeks or none | lost or rewritten |

R0-R2 is a two-way door: try it, measure. R3-R4 is near a one-way door: long window, human checkpoint. A heavy-feeling process change is still R2 (only time is lost). Sources (paraphrased, checked 2026-12-14, rows in `references/sources.tsv`, see notes/fronts/2026-12-14-reversal-scale-sources.md): the one-way versus two-way door split, with a light process for the reversible kind and slow deliberate review for the near-irreversible kind [cite: paper:amazon-2015-letter-one-way-two-way-doors]; a decision record names its context, the decision and ALL its consequences, not only the good ones [cite: paper:nygard-documenting-architecture-decisions]; the options considered, each with its pros and cons, belong in the record [cite: paper:madr-markdown-architectural-decision-records]; an option has value and an expiry, so commit late unless you know why, and the expiry is set by conditions, not a contract [cite: paper:matts-maassen-real-options-underlie-agile]. Reinertsen's cost-of-delay framing is NOT cited: only the book's bibliographic record was confirmed, its chapter was not read.
