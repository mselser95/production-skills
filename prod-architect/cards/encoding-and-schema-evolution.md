---
id: encoding-and-schema-evolution
cite: paper:semantic-versioning-breaking-changes
evidence: moderate
thresholds: derived
decision: which serialization format carries data between services and into storage, and which compatibility check and deploy order let old and new code coexist
tools: broker-kafka
related: api-versioning-and-compatibility, online-schema-change, transport-and-rpc-choice, change-data-capture, schema-change-snapshot-versions, schema-on-read-vs-schema-on-write, topic-granularity-and-event-routing, data-contract-ownership-and-quality
---
## When
Preconditions: More than one version of a producer or consumer runs at once (rolling deploys, retained logs, mobile clients), and you know the longest-lived reader and the retention period of stored data. [own: the coexistence window is what the rules must cover]
Scale: The window is max(deploy duration, longest client lifetime, retention); with a 10-minute deploy and 7-day retention, a new reader must read data 7 days old and an old reader must tolerate data a new writer produced. [own: definition of the window with example values]
## Choose
- Name the direction from its definition: backward compatible means a new schema reads data written with an older one, forward compatible means an old schema reads data written with a newer one, full means both. Require per format: Protobuf, backward-transitive, because adding message types is not forward compatible, so requiring forward blocks legitimate changes; Avro, full-transitive when readers and writers upgrade independently, otherwise backward-transitive; JSON Schema, the required direction depends on the content model you choose, and that choice is the decision (see the format bullet below). [own: the direction decides which side must tolerate which change, so it is chosen from who upgrades when]
- Make the check transitive over everything still in retention: compare the new schema against every retained version, not only the latest, because a field removed two releases ago still sits in old records. [own: retention, not release count, sets the comparison set]
- The formats resolve differences by different rules. Avro: a field the reader expects but the writer lacks needs a reader default (otherwise an error), and a field the writer has but the reader lacks is ignored. Protocol Buffers: fields are matched by number, unknown fields are kept, and removed numbers and names must be reserved. JSON Schema: the result depends on the content model. An open model (unknown properties allowed) lets old readers accept an added property, which favours the forward direction; a closed model rejects it in old readers but lets new readers accept old data, which favours the backward direction. Pick open or closed per schema from the direction you need, and confirm with the registry's own compatibility test before relying on it, since checkers differ in how they treat each model (the vendor table did not extract cleanly when checked). [own: the check must run per format because each resolves missing and extra fields differently]
- Deploy order follows the definitions: under backward compatibility upgrade readers (consumers) before writers start the new shape; under forward compatibility upgrade writers (producers) first; under full compatibility either order works. Remove a field only after every reader schema carries a default for it (an Avro reader without one errors on old data), then stop writing it. [own: the side that must understand the new shape has to be upgraded before the side that produces it, or the reverse for forward]
- Check compatibility in CI against every retained schema; the broker module does this for its protobuf definitions with a breaking-change check against a baseline, and has no schema registry (add one only when producers live in several repositories). [cite: paper:semantic-versioning-breaking-changes] [tools: broker-kafka]
- Carry the writer's schema identity with each record when the format needs it to decode; protobuf messages do not, Avro files and registry-framed messages do. [own: formats differ in whether the schema travels]
- For database columns use expand, migrate, contract over three releases, each compatible with its neighbours. [own: each step is reversible and keeps both code versions working]
## Avoid
- Native language serialization across service boundaries. [own: ties readers to one language and can execute data as code]
- Changing a field type in place, even a widening, without a period where both are read. [own: a reader of the old type may truncate or fail]
- Relying on key order or on absent meaning null. [own: formats disagree on both, producing silent bugs]
## Trade-offs
Binary schema formats buy enforced compatibility and usually smaller payloads (measure on your real messages) and cost tooling and payloads unreadable without the schema. Reverse to JSON for a public API where readability and tooling matter more than bytes.

Reversal trigger: Change format when payload size costs over 20% of network time or a compatibility break reaches production more than once per quarter. [own: a fifth of network time spent on payload is worth a compact format]

## Failure modes
- Consumers fail on an unknown field. Detect with a decode-error counter per schema version.
- Old records unreadable after a contract step. Detect with a CI job reading the oldest retained message.
- Producer and consumer disagree on defaults. Detect with contract tests per producer-consumer pair.
## Alternatives
- Protobuf topics with a breaking-change check, built with broker-kafka.
- Relational columns with migrations, see online-schema-change; none in tree as a module for the expand-contract steps.
- Plain JSON with versioned endpoints, see api-versioning-and-compatibility; none in tree as a module.
