---
id: byzantine-vs-crash-fault-tolerance
cite: paper:practical-byzantine-fault-tolerance
evidence: strong
thresholds: derived
decision: whether a replicated service must tolerate lying replicas (Byzantine faults) or only crashed and slow ones, and what to build instead when the threat is a bad actor inside one trust domain
tools: none
related: replicated-state-machine-scope, replication-protocol-fault-model, consensus-when-you-need-it
---
## When
Preconditions: You can list who operates each replica, who holds its keys and binaries, and whether any operator is an adversary of another; you know whether all replicas run the same code build. [own: the trust map decides the fault model]
Scale: One tolerated liar needs 4 replicas against 3 for one crash, and every agreement round costs messages that grow with the square of the replica count, so 7 replicas exchange about 7 x 7 = 49 messages per phase. [own: 3f+1 with f=1 gives 4, and all-to-all broadcast is n squared]
## Choose
- Inside one organisation that runs every replica from one pipeline, choose a crash-fault majority protocol: an insider who can corrupt one replica can usually push the same bad build or key to all of them, which no replica-count bound survives. [own: correlated compromise defeats the f-of-n independence assumption]
- Pay for Byzantine agreement only when the replicas belong to parties with opposed interests, none of whom can audit the others, and the replicated state is worth more than the extra hardware and latency. [own: masking liars only pays when a liar can profit]
- When you do, size the group at 3f+1, make clients wait for f+1 matching replies before trusting a result, and authenticate every message between replicas and clients. [cite: paper:practical-byzantine-fault-tolerance]
- Know that the protocol stays safe without timing assumptions and needs a bounded-delay period only to make progress, so a slow network stalls it but cannot make replicas disagree. [cite: paper:practical-byzantine-fault-tolerance] [cite: paper:consensus-presence-partial-synchrony]
- To catch a misbehaving insider in one trust domain, prefer detection over masking: an append-only, hash-chained audit log whose head is published outside the operator's reach shows tampering after the fact at a fraction of the cost. [own: detection needs one honest verifier, masking needs 2f+1 honest replicas]
- If Byzantine tolerance is truly required, run diverse implementations or at least diverse builds and key custody per replica, otherwise one software bug counts as n faults at once. [own: identical replicas fail identically on the same input]
## Avoid
- Choosing Byzantine replication to survive bugs, disk corruption or bit flips; checksums, end-to-end verification and crash recovery handle those with 2f+1 replicas and one majority round instead of 3f+1 replicas and several all-to-all rounds. [own: for f=1 that is 3 replicas against 4, and a benign corruption is not an adversary that adapts]
- Running 4 replicas that share one cloud account, one deploy role and one signing key, then calling the system Byzantine tolerant. [own: one stolen credential owns all four replicas]
- Building a Byzantine protocol in house; view change, checkpointing and state transfer each need their own proof and their own tests. [own: these paths run rarely, so their bugs surface late]
## Trade-offs
Crash tolerance costs 2f+1 replicas and one majority round; Byzantine tolerance costs 3f+1 replicas, several all-to-all rounds and key management for every pair, and it still assumes at most f replicas fail at once. Reverse toward Byzantine tolerance when a second legal entity starts operating replicas of the same state, when a regulator requires that no single operator can rewrite history, or when a participant gains money by lying to the others. Reverse away from it when all operators merge into one trust domain: an audit log plus a crash-fault cluster then gives the same assurance cheaper.

Reversal trigger: Use Byzantine tolerance only when replicas are run by parties that do not trust each other and at least 4 replicas (3f+1 with f=1) are affordable; otherwise stay with 3 crash-tolerant replicas (2f+1 with f=1). [cite: paper:practical-byzantine-fault-tolerance]

## Failure modes
- More than f replicas compromised through a shared credential or pipeline: the guarantee is void silently. Detect by inventorying distinct key custodians and deploy roles per replica and alerting when two replicas share one.
- Repeated view changes under a faulty or slow primary stall throughput. Detect with view-change rate and commit latency per view.
- Clients trusting the first reply instead of f+1 matching ones, which lets a single liar answer. Detect with a client-side assertion that counts matching replies, exercised by a test replica that answers wrongly.
## Alternatives
- Crash-fault majority replication inside one trust domain, a PostgreSQL technique (the db-postgres module ships one server and no replication topology), with synchronous standbys or a consensus store: wins in almost every single-organisation service.
- Hash-chained audit trail on the existing database, built with db-postgres: wins when the need is to detect insider tampering rather than to keep serving through it.
- Byzantine agreement library across organisations: none in tree.
