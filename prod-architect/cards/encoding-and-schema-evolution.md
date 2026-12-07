---
id: encoding-and-schema-evolution
cite: paper:semantic-versioning-breaking-changes
evidence: moderate
thresholds: derived
decision: which serialization format carries data between services and into storage, and which compatibility check and deploy order let old and new code coexist
tools: broker-kafka
related: api-versioning-and-compatibility, online-schema-change, transport-and-rpc-choice, change-data-capture
---
## When
Preconditions: More than one version of a producer or consumer runs at once (rolling deploys, retained logs, mobile clients), and you know the longest-lived reader and the retention period of stored data. [own: the coexistence window is what the rules must cover]
Scale: The window is max(deploy duration, longest client lifetime, retention); with a 10-minute deploy and 7-day retention, a new reader must read data 7 days old and an old reader must tolerate data a new writer produced. [own: definition of the window with example values]
## Choose
- Name the direction you need: backward compatible means a new reader reads old data (needed whenever old data is retained), forward compatible means an old reader reads new data (needed whenever readers upgrade after writers); retained logs with rolling deploys need both, which is called full compatibility. [own: the direction follows from who upgrades first]
- Make the check transitive over everything still in retention: compare the new schema against every retained version, not only the latest, because a field removed two releases ago still sits in old records. [own: retention, not release count, sets the comparison set]
- Binary schema formats differ in how they give the guarantee. Avro resolves writer against reader schema and needs defaults to add or remove a field; Protocol Buffers identify fields by number, keep unknown fields, and require you to reserve numbers and names of removed fields; JSON Schema compatibility depends on whether unknown properties are allowed, since a closed content model makes every added field a break for old validators. [own: summary of the three formats' documented rules]
- Deploy order follows direction: for added fields upgrade readers first when you need forward compatibility through the transition; remove a field only after every reader treats it as optional with a default, then stop writing it. [own: removal is safe only where old readers have a default]
- Check compatibility in CI against every retained schema; the broker module does this for its protobuf definitions with a breaking-change check against a baseline, and has no schema registry (add one only when producers live in several repositories). [cite: paper:semantic-versioning-breaking-changes] [tools: broker-kafka]
- Carry the writer's schema identity with each record when the format needs it to decode; protobuf messages do not, Avro files and registry-framed messages do. [own: formats differ in whether the schema travels]
- For database columns use expand, migrate, contract over three releases, each compatible with its neighbours. [own: each step is reversible and keeps both code versions working]
## Avoid
- Native language serialization across service boundaries. [own: ties readers to one language and can execute data as code]
- Changing a field type in place, even a widening, without a period where both are read. [own: a reader of the old type may truncate or fail]
- Relying on key order or on absent meaning null. [own: formats disagree on both, producing silent bugs]
## Trade-offs
Binary schema formats buy enforced compatibility and usually smaller payloads (measure on your real messages) and cost tooling and payloads unreadable without the schema. Reverse to JSON for a public API where readability and tooling matter more than bytes.
## Failure modes
- Consumers fail on an unknown field. Detect with a decode-error counter per schema version.
- Old records unreadable after a contract step. Detect with a CI job reading the oldest retained message.
- Producer and consumer disagree on defaults. Detect with contract tests per producer-consumer pair.
## Alternatives
- Protobuf topics with a breaking-change check, built with broker-kafka.
- Relational columns with migrations, see online-schema-change; none in tree as a module for the expand-contract steps.
- Plain JSON with versioned endpoints, see api-versioning-and-compatibility; none in tree as a module.
