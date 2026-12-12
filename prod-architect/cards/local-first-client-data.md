---
id: local-first-client-data
cite: paper:local-first-software
evidence: moderate
thresholds: derived
decision: whether an application's primary copy of user data lives on the user's devices with sync between them, or on a server with the client as a cache
tools: web-react, web-vue, db-postgres, mobile-react-native
related: conflict-resolution-multi-writer, disconnected-writes-and-merge-procedures, embedded-vs-server-relational-store, crdt-state-vs-operation-and-invariant-limits, ui-rendering-model-choice
---
## When
Preconditions: Users edit their own or a small group's data (documents, notes, plans), work offline or on poor networks, and the data per user fits on a device. [own: these are the conditions where local primary copies work]
Scale: Fits when one user's working set is under about 1 GB and a shared document has fewer than about 100 concurrent editors; beyond that, sync metadata and merge cost dominate. [own: merge history grows with editors and edits]
## Choose
- Keep the primary copy on the device so reads and writes never wait for the network, and treat servers as sync and backup peers. [cite: paper:local-first-software]
- Merge concurrent edits with convergent replicated data types, so devices that saw the same edits reach the same state without a central arbiter. [cite: paper:local-first-software] [cite: paper:comprehensive-study-convergent-commutative]
- Judge the design against ideals such as the user's ability to work offline, collaborate, keep data long term and control it, and say which of those you give up. [cite: paper:local-first-software]
- Store the local copy in an embedded database on the device and sync a change log, not whole snapshots. [own: change logs keep sync cost proportional to edits]
- Keep a server-side copy for backup, sharing links and search across users, even when the device holds the primary. [own: lost devices otherwise mean lost data] [tools: db-postgres]
- Where an edit must respect a rule that merging cannot preserve (a seat booked once), route that one operation through a server and show its result as pending. [cite: paper:bayou] [own: convergence does not enforce global invariants]
## Avoid
- Local-first for data with global invariants such as inventory, payments or unique names; merge rules cannot prevent two devices from both using the last unit. [own: merging cannot undo an oversold item]
- Unbounded edit history on the device; compact it once all known peers have acknowledged it. [own: history grows with every keystroke]
- Assuming a convergent merge is the merge the user wanted; two people editing one sentence still need a review view. [own: convergence is not semantic agreement]
## Trade-offs
Local-first gives instant interaction, offline work and data the user keeps, at the cost of sync infrastructure, merge semantics per data type, and weak support for global invariants and server-side queries. A server-primary design is simpler to secure, query and migrate. Reverse toward server-primary when most valuable features need cross-user queries or invariants; reverse toward local-first when offline use or latency is the top complaint.

Reversal trigger: Return to server-primary when conflicts exceed 1% of syncs or devices must hold over 1 GB of user data. [own: one percent conflicting syncs is where merge UX needs design]

## Failure modes
- Devices diverge after a merge bug. Detect by exchanging state hashes after sync and alerting on mismatch.
- Sync backlog on a device that was offline for weeks. Detect with pending change count and age per device.
- Schema change breaks old clients that still hold data. Detect with sync errors by client version.
## Alternatives
- Client-side store with sync of a change log: none in tree; wins for single-user and small-group editing, and the tree has no device storage or sync module.
- Server-primary web application, built with web-react (or web-vue) over its typed API client and db-postgres on the server: wins when cross-user queries and invariants dominate.
- Server-primary native mobile client (React Native with Expo) over the same typed API client, built with mobile-react-native: the device holds nothing but secrets in its secure store and no copy of the user's data, so it sits on the server-primary side of this choice; the template has no offline store or sync. [tools: mobile-react-native]
- Hosted sync engine for convergent types: none in tree.
