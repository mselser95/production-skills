---
id: ordering-and-clocks
cite: paper:time-clocks-ordering-events
evidence: strong
thresholds: derived
decision: which clock or ordering mechanism to use to order events and take snapshots
tools: db-postgres
related: consensus-when-you-need-it, conflict-resolution-multi-writer, consistent-global-snapshot-for-recovery, leader-follower-read-consistency, multi-region-write-topology, replicated-state-machine-scope, unique-id-generation, clock-source-by-use, stream-partition-key-and-ordering-scope
---
## When
Preconditions: Events from more than one node must be ordered or a consistent view must be read, and you know the worst-case clock offset between nodes in milliseconds. [own: measured offset is the checkable input]
Scale: Wall-clock ordering is safe only when events on one key are further apart than the offset bound; below that, use a logical order. [own: rule of thumb comparing event spacing to clock offset]
## Choose
- Order causally related events with logical clocks: a counter per node merged on receipt gives an order consistent with cause and effect, and nothing more. [cite: paper:time-clocks-ordering-events]
- When you want timestamps that stay close to real time and still respect causality, use a hybrid clock that pairs a physical reading with a logical counter. [cite: paper:logical-physical-clocks]
- When you need external consistency across regions, use bounded-uncertainty time and wait out the uncertainty before exposing a commit. [cite: paper:spanner]
- For a consistent view across running processes, record state with marker messages rather than pausing the system. [cite: paper:distributed-snapshots]
- To consume changes in commit order from one database, read its logical-decoding position (LSN) or use one single-writer sequencer. [own: one commit-ordered authority avoids skew entirely] [tools: db-postgres]
- To detect that two updates were concurrent, use version vectors; logical clocks alone cannot tell concurrent from ordered. [cite: paper:dotted-version-vectors]
- When the time source reports no error bound, treat a reading as a range (tens of milliseconds against a public-internet time server, past 100 ms under congestion) and call two events ordered only when their gap exceeds it. [cite: ddia1:ch08 §Clock readings have a confidence interval]
## Avoid
- Comparing timestamps from different machines to decide which write came last. [cite: paper:time-clocks-ordering-events]
- A cursor of the form id greater than last seen over a sequence or transaction id; rows that commit late are skipped. [own: sequence values are assigned before commit, so they are not commit order]
- Assuming clock sync protocols remove skew; they bound it, and a fault can widen it. [own: the bound must be monitored, not assumed]
- Using wall time for lease expiry checks across machines without a margin. [cite: paper:leases]
## Trade-offs
Reverse when a single node can assign all orders: then a local sequence is simpler than any distributed clock.
Logical clocks are cheap and exact for causality but carry no real time. Hybrid clocks add a small amount of state per timestamp. Bounded-uncertainty time needs a source with a known error bound (cloud bounded-uncertainty clock services now exist) and adds commit latency equal to the uncertainty. Hybrid clocks do not give external consistency.
## Failure modes
- Silent reordering from skew. Detect with a clock offset gauge per node and an alert when offset exceeds the budget.
- Hybrid clock racing ahead of real time after a bad peer. Detect by alerting on the gap between logical and physical components.
- Snapshot that cuts a transaction. Detect with an invariant check, such as a sum of balances, run on each snapshot.
## Alternatives
- A single sequencer, or the database's logical-decoding commit order (LSN), built with db-postgres.
- A log-based broker order per partition, built with broker-kafka.
- Bounded-uncertainty clock services from a cloud provider; none in tree.
