---
id: data-contract-ownership-and-quality
cite: ddia1:ch12
edition: 1e
evidence: anecdotal
thresholds: derived
decision: what a team that publishes data to others promises beyond its encoding: owner, schema, meaning, freshness, completeness and notice before a breaking change, and where that promise is checked
tools: broker-kafka
related: encoding-and-schema-evolution, api-versioning-and-compatibility, derived-data-reconciliation-audit, change-data-capture, derived-data-and-reprocessing
---
## When
Preconditions: Data leaves one team's store for consumers in other teams (an event topic, a table export, a feed), consumers have their own deploys, and you can name for each published dataset an owner, its consumers and what each needs (fields, freshness, completeness). [own: an unowned dataset has nobody to promise anything]
Scale: Worth writing down once a dataset has more than 2 consuming teams or feeds anything money or compliance depends on; below that, a compatibility check in CI is enough. [own: planning threshold, the cost of a written contract is one review per change]
## Choose
- Write the contract next to the schema in the producer's repository: owner and escalation, field meanings and units, which fields are required, the freshness promise (for example 99 percent of events visible within 15 minutes), and the notice period for a breaking change (for example 30 days). [own: the figures are placeholders to agree with the consumers]
- Enforce what a machine can: a schema linter and a breaking-change check against the last released schema in the producer's CI, failing the build on a removed or retyped field. [cite: ddia1:ch12] [tools: broker-kafka]
- Add semantic checks the schema cannot say: null rate per field, value ranges, row counts within 0.5 percent of the source over the same window, and uniqueness of the key. [own: 0.5 percent is a starting tolerance to tune per dataset]
- Run the contract checks where the data is produced and where it is consumed: the producer rejects a violation and the consumer counts and quarantines one. [cite: ddia1:ch12]
- Version a breaking change as a new dataset or version running beside the old for the notice period, with a dated removal. [own: the old and new must overlap so consumers migrate on their schedule]
## Avoid
- A contract that lives only in a wiki; nothing fails when it is broken. [own: an unchecked promise decays at the first deadline]
- Shipping a breaking change with notice shorter than the slowest consumer's release cycle. [own: the consumer cannot respond in time]
- Quality checks run only by the consumer that noticed; the producer then fixes one report at a time. [own: the defect is upstream and recurs]
## Trade-offs
A strict contract slows the producer, because a change needs consumers' agreement, and protects every consumer from silent breaks. A loose one is fast until the first quiet corruption. Tighten the contract after the first incident in which a consumer found a break before the producer did.

Reversal trigger: Tighten a contract to a hard gate when over 2 breaking changes per quarter reach consumers unannounced; require at least 14 days of notice before a break. [own: two weeks of notice covers one sprint plus consumer deploy lag]

## Failure modes
- A silent semantic change (a unit or meaning shifts, the schema stays): detect with distribution checks against the previous day and a reconciliation of totals.
- A freshness promise broken without notice: detect with the age of the newest record against the promise, alerting before the promise is missed.
- The contract file and the real schema diverge: detect by generating the contract's field list from the schema in CI and failing on a difference.
## Alternatives
- Protobuf schemas with lint, format and a breaking-change check against the default branch in CI, built with broker-kafka; the module ships no schema registry and says to add one only when needed, and no semantic or freshness checks.
- Consumer-driven contract tests, see api-versioning-and-compatibility: wins for request and reply interfaces; none in tree as a module.
- Reconciliation of derived data against its source, see derived-data-reconciliation-audit; none in tree as a module.
