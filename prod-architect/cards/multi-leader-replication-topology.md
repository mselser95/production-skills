---
id: multi-leader-replication-topology
cite: paper:dotted-version-vectors
evidence: moderate
thresholds: derived
decision: how leaders exchange writes (all-to-all, star, ring) and what ordering metadata each choice needs
tools: none
related: multi-region-write-topology, conflict-resolution-multi-writer, causal-consistency-across-regions, disconnected-writes-and-merge-procedures, leaderless-quorum-stores
---
## When
Preconditions: More than one site accepts writes for the same data, you know how many leaders there are, how often the same key is written at two sites inside one replication delay, and whether causally related writes cross sites. [own: the same-key overlap rate decides conflict load]
Scale: All-to-all with 5 leaders has 5 x 4 / 2 = 10 undirected links, or 5 x 4 = 20 directed replication streams to monitor; a ring has 5 links (5 or 10 streams); a star has 4 links (4 or 8 streams) and one hub. [own: n x (n-1) / 2 undirected, n x (n-1) directed]
## Choose
- Use all-to-all when you need the shortest propagation path and can pay for per-link monitoring; each write reaches every leader in one hop. [own: one hop bounds delay at the slowest link]
- Use a ring or star only for few leaders or a hub that is already a reliable shared service, and accept that in a ring any failed node breaks propagation and in a star a failed hub does (a failed leaf stops only itself). [own: the topology has fewer links and so fewer redundant paths]
- With any topology, tag each write with the id of every leader that has seen it so a node can drop its own writes coming back and never loop. [own: loops need a termination rule]
- Track causality with version vectors per key, in the compact dotted form so that the metadata stays bounded by the number of leaders rather than by the number of clients. [cite: paper:dotted-version-vectors]
- Where one write depends on another (reply after post, update after insert), ship the dependency with it and apply it only when the dependency is present at the receiver. [own: otherwise the receiver can see an effect without its cause]
- Define the conflict rule before launch (last write by a tie-break rule, merge, or reject), per field not per record where fields are independent. [own: per-field merge loses fewer updates]
- Pick the per-write version metadata by who may write: with a small fixed set of leaders a vector with one entry per leader is enough to tell ordered writes from concurrent ones, but per-client entries grow without bound, so attribute each entry to the leader that coordinated the write; reconsider when leaders join and leave often enough that the vector must be pruned. [cite: paper:dotted-version-vectors] [cite: paper:dynamo]
## Avoid
- Multi-leader for data with global uniqueness or balance invariants. [own: no leader can check an invariant against writes it has not received]
- Letting auto-increment keys, triggers or constraints cross sites without a coordination plan. [own: each leader will accept values the others reject]
- Multi-leader inside one datacenter, or with every write held until all leaders confirm: the first adds complexity for little gain and the second removes the local-write latency that justified the design, so use a single leader in both cases. [cite: ddia1:ch05]

## Trade-offs
Multi-leader buys local write latency and survival of a site loss, and costs conflict handling plus ordering metadata. Reverse to single leader per key range, with leaders spread across sites by ownership, when the same-key overlap rate is above a few percent of writes or conflicts need human resolution.

Reversal trigger: Use a star or ring only under 4 leaders; use all-to-all above that and add version vectors when conflicting writes exceed 1 per 1000. [own: four leaders is where ring latency exceeds the all-to-all fanout]

## Failure modes
- Replication loop or storm. Detect with write-origin tags seen more than once and the outbound queue growing.
- Hidden conflict loss. Detect with a count of discarded concurrent writes per rule.
- One link stalls and its site diverges. Detect with replication lag per link and alert on any link above its budget.
## Alternatives
- Single leader per key range, built with db-postgres and routing by ownership.
- Leaderless quorum on db-cassandra, trading the topology question for repair work.
