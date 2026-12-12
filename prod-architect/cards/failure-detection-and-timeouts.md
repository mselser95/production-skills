---
id: failure-detection-and-timeouts
cite: paper:impossibility-distributed-consensus-one
evidence: moderate
thresholds: derived
decision: how a node decides a peer is dead, with which timeout and heartbeat, and what the system does when the verdict is wrong
tools: infra-kubernetes, cache-redis
related: leader-failover-and-sync-replication, fencing-tokens-and-exclusive-ownership, consensus-when-you-need-it, idempotency-and-retries, consensus-timeouts-leases-and-coordination-service, gray-failure-and-differential-observability, clock-source-by-use, consumer-group-timeouts-and-rebalance-policy
---
## When
Preconditions: You have the measured round-trip distribution between peers (p50, p99, p99.99), the longest pause a process can suffer (garbage collection, disk stall, VM freeze) and a defined action on a dead verdict. [own: the timeout must exceed both the delay tail and the pause]
Scale: A safe timeout T satisfies T > longest pause + p99.99 round trip; with heartbeat interval T/k, a verdict needs k consecutive misses, so with per-beat loss l the false-verdict chance from loss alone is about l^k (1% loss, k = 3 gives one in a million). [own: arithmetic, loss assumed independent between beats]
## Choose
- Do not rely on a node's own heartbeat alone: a gray failure looks healthy to the detector while callers see errors, so feed caller-side error rate and latency per peer into the verdict. [cite: paper:gray-failure]
- Treat failure detection as a guess: a silent peer may be slow, partitioned or paused, and no peer can tell which from silence. [cite: paper:impossibility-distributed-consensus-one]
- Set heartbeat interval to T/k with k = 3 or more, requiring k misses before suspecting. [own: from the l^k formula, each extra beat multiplies the false rate by l] [tools: infra-kubernetes]
- Use an adaptive timeout derived from the recent round-trip distribution when that distribution moves by large factors over the day. [own: a fixed constant is then too long off-peak or too short at peak]
- Make every action on a dead verdict safe if wrong: fence the old owner and make operations idempotent. [own: a wrong verdict becomes a harmless duplicate]
- Separate liveness (process answers) from readiness (can do useful work) and route by readiness. [own: a live process can still be unable to serve] [tools: infra-kubernetes]
- Give each remote call a deadline propagated downstream, each shorter than its caller's remaining time. [own: a downstream call that outlives its caller wastes capacity]
- Use quick negative signals (a refused connection, a supervisor announcing a crash) to skip the wait, but count only a reply from the application as proof of success: a transport-level acknowledgement can arrive and the process still crash before it handled the request. [cite: ddia1:ch08 §Detecting Faults]
- Lengthen or damp the dead-peer verdict while the fleet is loaded: handing a slow node's work to its peers loads nodes already near their limit, and when every node wrongly declares the others dead the whole group stops. [cite: ddia1:ch08 §Timeouts and Unbounded Delays]
- Give the detector a third state between alive and dead: a component whose measured rate or latency falls below a threshold set under its dead-timeout is demoted (it gets less work) while it keeps answering, so a slow component is handled before it is declared dead and its work is dumped on its peers. [cite: paper:fail-stutter-fault-tolerance]
## Avoid
- Infinite waits and library default timeouts. [own: an unbounded wait turns a peer fault into a local hang]
- One shared timeout for every dependency. [own: dependencies differ in latency distribution]
- Declaring death on one missed probe. [own: a single loss is common and the verdict triggers expensive actions]
## Trade-offs
A short T detects faults fast and causes false positives (failovers and duplicated work); a long T is stable and lengthens every outage by the difference. Move to adaptive timeouts when false-positive failovers recur.

Reversal trigger: Lengthen the failure timeout when false suspicions exceed 1 per day per cluster, and shorten it when detection time passes 20% of the availability budget. [own: one false suspicion a day wears down operator trust]

## Failure modes
- False-positive failover during a pause. Detect with failovers where the old owner later reports healthy.
- Slow detection extends downtime. Detect with time from fault to action in drills.
- Probe passes while the app is stuck. Detect with end-to-end canary requests.
## Alternatives
- Orchestrator probes and restarts, built with infra-kubernetes.
- Lease key with expiry in a store, built with cache-redis.
- Membership via gossip: none in tree.
