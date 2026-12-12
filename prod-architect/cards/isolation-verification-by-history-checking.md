---
id: isolation-verification-by-history-checking
cite: paper:elle
evidence: moderate
thresholds: derived
decision: whether to trust a datastore's documented isolation level or verify it by recording concurrent transaction histories under faults and checking them for anomalies
tools: db-postgres, db-mysql, db-mongo
related: isolation-level-choice, linearizability-scope-and-verification, snapshot-isolation-anomaly-handling
---
## When
Preconditions: Correctness depends on a specific isolation level (no lost updates, no write skew), the store is new to the team, distributed, recently upgraded, or configured away from defaults, and you can run it in a test cluster with fault injection. [own: those are when documentation drifts from behaviour]
Scale: Worth a check when an anomaly costs money or a regulatory finding, or when you run more than 1 replica with failover; start with a 10 minute run per fault type and lengthen it while new anomalies keep appearing. [own: 4 fault types x 10 minutes fits a 40 minute CI job]
## Choose
- Generate workloads whose values reveal the order of versions, such as appending unique elements to lists, so a checker can recover which write came after which from reads alone. [cite: paper:elle]
- Build a dependency graph from the history (write after write, read after write, read before a later write) and search it for cycles; each cycle type maps to a named isolation anomaly. [cite: paper:elle]
- Check the history as a black box, from client observations only, so the same harness tests any store without access to its internals. [cite: paper:elle]
- Run the workload while killing nodes, cutting the network and failing over, since many anomalies appear only during recovery. [own: steady-state runs rarely exercise failover paths]
- Record indeterminate outcomes (timeouts) as possibly committed rather than failed, or the checker reports false anomalies. [own: a timed-out write may still have landed]
- Keep the harness in the repository and rerun it on every store upgrade or isolation setting change. [own: guarantees change with versions and flags] [tools: db-postgres]
## Avoid
- Assuming two stores mean the same thing by the same isolation name; vendors differ, and some default to weaker levels than their name suggests. [own: names follow marketing, not one definition]
- Testing with read-modify-write of a single counter only; it hides anomalies across several keys such as write skew. [own: single-key workloads cannot form multi-key cycles]
- Treating a clean run as proof; it shows only that the anomalies you exercised did not appear in that run. [own: absence in a sample is not a guarantee]
## Trade-offs
A history checker costs a test cluster, a fault injector and engineering time, and it gives evidence of the guarantee you actually get. Trusting documentation is free until a lost update in production. Reverse toward a recurring check whenever the store, its version, or its replication settings change; reverse away for a single-node store at its default setting that a team already verified.

Reversal trigger: Run history checking before each major datastore upgrade and monthly while any anomaly was ever found; stop when 12 consecutive runs show none. [own: twelve clean monthly runs cover a year of releases]

## Failure modes
- Harness reports anomalies that are artifacts of client retries. Detect by tagging every attempt with a unique id and checking for duplicates before blaming the store.
- Harness goes stale and silently stops running. Detect with the date of the last completed history check per store version, alerting when older than the deployed version.
- Real anomaly found but only under one fault type that nobody reruns. Detect with a fault-type coverage matrix per run.
## Alternatives
- Single-node relational store at its documented serializable level, built with db-postgres or db-mysql: still verify after upgrades.
- Document store with majority read and write concerns, built with db-mongo: verify the specific concern pair you use.
- Formal model of the store's protocol: none in tree.
