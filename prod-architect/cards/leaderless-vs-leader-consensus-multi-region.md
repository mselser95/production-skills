---
id: leaderless-vs-leader-consensus-multi-region
cite: paper:epaxos
evidence: moderate
thresholds: derived
decision: whether a replicated log spread over several regions uses one stable leader, a leaderless protocol where any replica commits non-conflicting commands, or asymmetric quorums
tools: none
related: multi-region-write-topology, consensus-when-you-need-it, replication-protocol-fault-model, replicated-state-machine-scope
---
## When
Preconditions: A consensus-replicated log spans at least three regions, you know the round-trip time between each pair, the share of commands that interfere (touch the same key), and whether clients are spread over regions or sit near one. [own: all three inputs decide the latency of each design]
Scale: With round trips of 40 ms to the nearest replica and 120 ms to the second nearest, a leader in a far region adds up to 120 ms to every client in the other regions. [own: assuming 40 ms and 120 ms measured pair latencies]
## Choose
- Use one stable leader, placed in the region with most writers, while clients cluster in one place or the command stream is mostly conflicting; it is the simplest design to operate and verify. [own: a single ordering point costs one extra hop only for remote clients]
- Use a leaderless protocol where commands carry a conflict relation and most pairs do not interfere: the replica nearest the client commits in one round trip to a fast-path quorum when no dependent command is in flight, and falls back to a second round only when interfering commands race. [cite: paper:epaxos]
- Size the fast-path quorum from the fault budget: with N = 2F + 1 replicas it is F plus half of F + 1 (rounded down) replicas including the leader, which equals a classic majority at 3 and 5 replicas and exceeds it from 7 replicas (three tolerated failures) upward, so the leaderless path tolerates fewer slow replicas before it falls back to the slow path. [cite: paper:epaxos]
- Treat a leaderless log as an ordering by dependency graph, not a total order: execution must walk dependency cycles, so state-machine code needs a deterministic tie-break. [cite: paper:epaxos]
- Where the quorum rule is the cost, let the replication phase use a small quorum and the leader-election phase a large one, because only quorums of different phases must intersect, not two quorums of the same phase. [cite: paper:flexible-paxos]
- Measure the fraction of commands on the slow path before moving from a leader to leaderless; adopt it when that fraction stays low enough to beat the leader's extra hop. [own: the fast path pays off only when interference is rare]
## Avoid
- Leaderless commit on a workload where most commands touch a few hot keys: nearly every command falls to the slow path and the extra bookkeeping buys nothing. [own: conflict rate decides the gain]
- Shrinking the replication quorum without growing the election quorum to match: the two phases would no longer intersect and two leaders could each commit different values. [cite: paper:flexible-paxos]
## Trade-offs
A leader gives a total order, simple recovery and one place to rate-limit; leaderless removes the far-leader penalty and the leader bottleneck at the price of dependency tracking and harder recovery. Asymmetric quorums buy faster commits and make failover and leader election slower. Reverse to a leader when the slow-path share exceeds your latency budget or when recovery logic cannot be verified in your test harness.

Reversal trigger: Stay with one stable leader when over 50% of commands conflict or the leader region sits within 50 ms of most writers. [own: half of commands conflicting removes the leaderless fast path]

## Failure modes
- Slow-path share climbs. Detect with the ratio of slow-path to total commits per region pair.
- Dependency graph grows and execution lags. Detect with commit-to-execute delay and the longest dependency chain.
- Election cannot complete after a quorum change. Detect with election duration and a startup check that the replication and election quorums intersect.
## Alternatives
- One Raft group with a stable leader, bought as an etcd or Kafka-controller style coordination service rather than built, none in tree.
- Per-record home region with asynchronous replication, as decided in multi-region-write-topology; infra-kubernetes runs an etcd-backed control plane but is not a general log.
