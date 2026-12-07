---
id: clock-source-by-use
cite: paper:logical-physical-clocks
evidence: moderate
thresholds: derived
decision: which clock (monotonic, wall, logical or hybrid) each timeout, expiry or timestamp in code may read
tools: service-go
related: ordering-and-clocks, unique-id-generation, fencing-tokens-and-exclusive-ownership, failure-detection-and-timeouts, conflict-resolution-multi-writer
---
## When
Preconditions: Code uses time for durations, for expiry or for stamping events, and you can list each use site with the clock it reads; the theory of why clocks cannot be trusted is in ordering-and-clocks, and this card only assigns a clock per use. [own: the per-use table is the deliverable]
Scale: Time sync can step a wall clock by seconds after a fault, and by up to 1 s at a leap second unless the sync daemon smears it, so any duration computed from wall readings is wrong by that much in the worst case. [own: order of magnitude of a step, depends on the deployment]
## Choose
- Timeouts, retry delays, rate windows and elapsed time use the process's monotonic clock; it does not move when time sync steps the wall clock. [own: a stepped wall clock turns a 1 s timeout into zero or hours] [tools: service-go]
- Lease and lock expiry checked by the holder uses the monotonic clock plus a safety margin, and the resource side still checks a fencing token; see fencing-tokens-and-exclusive-ownership. [own: the holder cannot see its own pause] [tools: service-go]
- Display, audit stamps and human-facing deadlines use wall time, with slack of minutes where an expiry matters. [own: slack absorbs offset between nodes]
- Ordering of events across nodes uses a logical or hybrid timestamp: a physical part joined with a counter, so order respects causality and stays near wall time. [cite: paper:logical-physical-clocks]
- Bound the physical part of a hybrid timestamp against the local wall clock and alarm on messages far ahead of it; the bound a given deployment can promise should be measured, not assumed. [own: one node with a fast clock can drag the others ahead; the paper's bound is not relied on here]
- Run the sync daemon in a mode that smears leap seconds, or step only at boot, and alert when offset leaves its band; apply the same smearing on every host, because mixing smeared and stepped hosts puts up to about half a second between them. [own: a single policy removes mid-run steps]
- Never send a monotonic reading to another machine or keep it across a restart: its zero point is arbitrary, so only the difference of two reads on one node means anything; ship a wall or hybrid stamp when another node must compare. [cite: ddia1:ch08 §Monotonic Versus Time-of-Day Clocks]
## Avoid
- Elapsed time as the difference of two wall readings. [own: a step between readings corrupts the result]
- Ordering writes from different machines by wall timestamp. [cite: paper:logical-physical-clocks]
## Trade-offs
Hybrid timestamps cost a counter per message and give no exact real time. Monotonic readings cannot be compared across processes or restarts. Reverse to a consensus-backed sequence when you need a total order that must not depend on any offset bound.
## Failure modes
- Negative or huge durations in metrics. Detect with an alert on any duration below zero or above its timeout ceiling.
- Hybrid timestamps run ahead of real time. Detect with the gap between the physical part and the local wall clock per node.
- Sync loss or a step on a node. Detect with the sync daemon's offset and its unsynchronized flag.
## Alternatives
- A single sequencer process built with service-go; its failure is then the ordering failure.
- Consensus-backed counters via a coordination service, none in tree.
