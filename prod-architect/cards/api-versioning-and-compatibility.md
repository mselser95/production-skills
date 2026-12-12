---
id: api-versioning-and-compatibility
cite: paper:semantic-versioning-breaking-changes
evidence: moderate
thresholds: derived
decision: how to evolve an API, an event schema or a database schema without breaking consumers you do not deploy together with
tools: service-go, service-node, service-python, service-rust
related: online-schema-change, idempotency-and-retries, encoding-and-schema-evolution, schema-change-snapshot-versions, data-contract-ownership-and-quality
---
## When
Preconditions: The interface has consumers that deploy on a different schedule than the producer (other teams, mobile clients, stored events, a database read by several services). Check it by listing consumers per interface and the oldest version still seen in traffic.
Scale: Once any consumer lags the producer by more than one release, additive-only change is the safe default. [own: lagging consumers are what turns a change into a break] Numeric bar: a consumer 2 or more releases behind. [own: two releases is a typical lag of a slow mobile client]
## Choose
- Make additive change the default: new optional fields, new endpoints, new event types; never repurpose or remove in place. [own: additive change cannot break a tolerant reader]
- Count as breaking: removing or renaming a field, changing its type or meaning, tightening validation, adding a required input, and changing error semantics. Studies of a public library repository found breaking changes in releases that did not signal them, so judge by behaviour, not by the version label. [cite: paper:semantic-versioning-breaking-changes]
- Write consumers as tolerant readers: ignore unknown fields, accept unknown enum values with a safe default, and read only what they need. [own: this is what makes additive change safe]
- Introduce a new version in the path or a header only when a break is unavoidable, run both side by side, and set a deprecation window with a date and a usage metric per old version. [own: removal is safe only when measured traffic reaches zero]
- Check compatibility mechanically: consumer-driven contract tests or a schema compatibility check in CI that fails on a breaking diff. [own: human review misses subtle breaks] [tools: service-go, service-node, service-python, service-rust]
- Apply the same rule to events: add fields, never change the meaning of an existing one, and carry a schema version in the payload. [own: stored events outlive code versions]
- For database schemas follow the online-schema-change card (expand, migrate, contract; compatible adjacent states); the same rule holds there. On snapshot-isolation engines such a change need not block readers. [cite: paper:online-schema-evolution-almost-free]
```proto
message Order {
  string id = 1;
  string status = 2;
  reserved 3;
  reserved "legacy_flag";
  optional string note = 4;
}
```
## Avoid
- Reusing a field number, name or meaning after removal. [own: old data and old clients still carry the previous meaning]
- Versioning every change in the path, which multiplies code paths nobody retires. [own: each live version is a maintenance cost]
- Deploying producer and consumer in one lockstep change and calling it compatible. [own: a rollback of one side then breaks the other]
- Dropping a column or field in the same release that stops writing it. [own: old code still reads it during rollout]
## Trade-offs
Additive-only keeps clients working and slowly accumulates deprecated fields. Parallel versions buy time and cost double testing. Contract tests add CI time and catch the break before consumers do.
Reverse to a major version when the accumulated deprecated surface makes the model misleading, and then give the old one a dated end. [own: debt eventually outweighs the cost of a version]

Reversal trigger: Cut a new major version when deprecated fields exceed 20% of a payload or a breaking change cannot be expressed additively; retire the old version when its traffic falls under 1% of calls for 30 days. [own: one fifth of a payload deprecated makes every client parse mostly dead fields]

## Failure modes
- A silent break reaches a consumer. Detect with contract test failures and a rise in client decode errors.
- An old version never dies. Detect with request count per version and per client after the deprecation date.
- Rollback fails because new data is unreadable by old code. Detect with a rollback rehearsal in staging.
- Unknown enum value crashes a reader. Detect with a fuzzed fixture of unknown values in consumer tests.
## Alternatives
- Backward-compatible evolution, built with service-go: wins as the default for most interfaces.
- Expand and contract schema change, built with db-postgres: wins for shared tables.
- Versioned parallel endpoint, built with service-node: wins when a break is unavoidable.
- Schema registry with compatibility checks, none in tree: wins when many teams publish events.
- Typed client with a strict response schema, built with web-react (its api-client unit): a response is either a value that passed the schema or a typed error, which catches a renamed field or a number sent as a string, and also means an added field breaks the client until its schema is widened, so an additive server change needs the client schema updated in the same release train.
