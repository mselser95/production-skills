---
id: encoding-and-schema-evolution
cite: paper:semantic-versioning-breaking-changes
evidence: moderate
thresholds: derived
decision: which serialization format carries data between services and into storage, and how old and new code coexist during a rolling upgrade
tools: broker-kafka, db-postgres
related: api-versioning-and-compatibility, online-schema-change, transport-and-rpc-choice, change-data-capture
---
## When
Preconditions: More than one version of the producer or consumer runs at the same time (rolling deploys, retained logs, mobile clients), and you know the longest-lived reader or the retention period of stored data. [own: coexistence precondition, a judgement call of this card]
Scale: Needed as soon as deploy takes over 1 minute with more than 1 replica, or messages are retained over 1 day. [own: planning thresholds, a judgement call of this card]
## Choose
- Use a schema-based binary format with numbered fields for internal traffic and stored events; use JSON for public edges. [own: format split heuristic, a judgement call of this card] [tools: broker-kafka]
- Rule for changes: add optional fields with defaults, never reuse a field number or name for new meaning, never remove a required field. [own: compatibility rules, a judgement call of this card]
- Store the writer schema version with each record or in a registry, so readers can decode old data. [own: self-describing data, a judgement call of this card] [tools: broker-kafka]
- Deploy order: readers first for new fields, writers first for removals, with a waiting period at least as long as the longest retention. [own: ordering rule, a judgement call of this card]
- Check compatibility in CI against the previous released schema, failing the build on a break. [cite: paper:semantic-versioning-breaking-changes]
- For database columns, use expand, migrate, contract in three releases. [own: three step pattern, a judgement call of this card] [tools: db-postgres]
## Avoid
- Native language serialization across service boundaries. [own: language lock-in and unsafe decoding]
- Changing a field type in place, even widening, without a dual-read period. [own: silent corruption, a judgement call of this card]
- Relying on JSON key order or on absent equals null. [own: ambiguity, a judgement call of this card]
## Trade-offs
Binary schemas buy size (often 2 to 5 times smaller than JSON, own estimate) and enforced compatibility; cost tooling and unreadable payloads without the schema. Reverse for a public API where readability and tooling matter more than size.
## Failure modes
- Consumers crash on an unknown field. Detect with decode error counter per schema version.
- Old records unreadable after contract step. Detect with replay of the oldest retained message in CI.
- Producer and consumer disagree on defaults. Detect with contract tests per pair.
## Alternatives
- Log with schema registry conventions, built with broker-kafka.
- Relational columns with migrations, built with db-postgres.
- Plain JSON with versioned endpoints, see api-versioning-and-compatibility; none in tree as a module.
