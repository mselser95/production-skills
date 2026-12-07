---
id: failure-detection-and-timeouts
cite: paper:impossibility-distributed-consensus-one
evidence: moderate
thresholds: derived
decision: how a node decides a peer is dead, with which timeout and heartbeat, and what the system does when the verdict is wrong
tools: infra-kubernetes, cache-redis
related: leader-failover-and-sync-replication, fencing-tokens-and-exclusive-ownership, consensus-when-you-need-it, idempotency-and-retries
---
## When
Preconditions: You have the measured round trip distribution between peers (p50, p99, p99.99), the longest pause a process can suffer (garbage collection, disk stall, VM freeze) and a defined action on a dead verdict. [own: measurement precondition, a judgement call of this card]
Scale: Set the timeout above the observed p99.99 round trip plus the longest pause; typical values are 5 to 30 seconds for failover decisions. [own: planning band, a judgement call of this card]
## Choose
- Treat failure detection as a guess: a silent peer may be slow, partitioned or paused, and a network cannot distinguish them. [cite: paper:impossibility-distributed-consensus-one]
- Heartbeat at one third of the timeout, require 3 missed beats before suspecting. [own: ratio rule, a judgement call of this card] [tools: infra-kubernetes]
- Use adaptive detection (timeout from the recent distribution) over a fixed constant when latency varies by more than 5 times. [own: planning threshold, a judgement call of this card]
- Make every action on a dead verdict safe if wrong: fence the old owner, make operations idempotent. [own: safe if wrong rule, a judgement call of this card]
- Distinguish liveness (process responds) from readiness (can do useful work); route traffic by readiness. [own: probe design, a judgement call of this card] [tools: infra-kubernetes]
- Give each remote call a deadline propagated downstream, always shorter than the caller's own. [own: deadline budget, a judgement call of this card]
## Avoid
- Infinite waits and default client timeouts. [own: hangs, a judgement call of this card]
- One shared timeout for all dependencies. [own: heterogeneity, a judgement call of this card]
- Declaring death on a single missed probe. [own: flapping, a judgement call of this card]
## Trade-offs
A short timeout detects faults fast and causes false positives, with failovers and duplicated work; a long timeout is stable and extends outages. Reverse to adaptive when false-positive failovers exceed one per month.
## Failure modes
- False positive failover during a pause. Detect with failovers whose old owner later reports healthy.
- Slow detection extends downtime. Detect with time from fault to action in drills.
- Probe passes while the app is stuck. Detect with end-to-end canary requests.
## Alternatives
- Orchestrator probes and restarts, built with infra-kubernetes.
- Lease key with expiry in a store, built with cache-redis.
- Membership via gossip: none in tree.
