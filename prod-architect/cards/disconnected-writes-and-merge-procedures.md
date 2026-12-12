---
id: disconnected-writes-and-merge-procedures
cite: paper:bayou
evidence: strong
thresholds: derived
decision: how to accept writes on a replica that may be cut off for minutes to days, and how each write detects and resolves its own conflict when it finally meets the others
tools: db-sqlite, db-postgres
related: conflict-resolution-multi-writer, local-first-client-data, leader-follower-read-consistency, multi-leader-replication-topology
---
## When
Preconditions: Writers must keep working while disconnected (field devices, branch offices, mobile clients), the domain can say what a conflict means for each kind of write, and users can tolerate a result that is tentative until confirmed. [own: these three conditions make deferred resolution acceptable]
Scale: Worth it when disconnections last longer than about 60 s or happen more than once per user per day; for shorter gaps, queueing writes and retrying against one leader is simpler. [own: a 60 s queue still feels online to most users]
## Choose
- Ship each write as a small program rather than a value: a check that says whether the state it assumed still holds, and a fallback that says what to do if it does not. [cite: paper:bayou]
- Show two layers of state to the user: committed writes, whose order is final, and tentative writes, which may still be reordered or rewritten by their fallback. [cite: paper:bayou]
- Let one designated replica fix the final order of writes, so every replica converges on the same committed prefix without a global vote. [cite: paper:bayou]
- Keep a write log, not only the current state, on each replica, because a late write with an earlier position forces undo and redo of tentative writes after it. [cite: paper:bayou] [tools: db-sqlite]
- Express conflicts in domain terms (two bookings for one room-hour) rather than byte-level overlaps, so a fallback can pick an alternative slot instead of discarding work. [own: byte overlap flags harmless edits and misses semantic clashes]
- Pair this with client session guarantees so one user never sees their own write vanish when they switch replicas. [cite: paper:session-guarantees-weakly-consistent]
## Avoid
- Fallback procedures with side effects outside the store (emails, payments), since tentative execution may run them several times before the final order settles. [own: re-execution on reorder repeats every external effect]
- Letting the write log grow forever; truncate the committed prefix once every replica has it, and accept that a replica offline past that point needs a full state transfer. [own: log size grows with disconnection time]
- Using this design where an invariant must never be broken even briefly, such as overdrawing a balance. [own: tentative state can violate it before resolution]
## Trade-offs
You gain writes that never block on the network and conflict handling that knows the domain; you pay with application code for every write type, a visible tentative state, and replay work proportional to how far back late writes land. Reverse to a single leader with queued client writes when disconnections are short and rare, or when developers cannot write and test a fallback per operation.

Reversal trigger: Move to a single-owner model when manual conflict resolution exceeds 1 per 1000 writes or devices stay offline more than 7 days. [own: one hand-resolved conflict per 1000 writes is a support load threshold]

## Failure modes
- A fallback that is not deterministic makes replicas diverge. Detect by hashing committed state at the same log position on each replica and comparing.
- The ordering replica is unreachable, so tentative writes pile up and never commit. Detect with the age of the oldest tentative write per replica.
- Users act on tentative results that later change. Detect with a count of tentative writes rewritten by their fallback, per write type.
## Alternatives
- Embedded store and write-log table on each small replica server (a branch-office or field server), built with db-sqlite: wins when replicas are small sites; storage on end-user devices has no module in tree.
- Server-side ordering point with an outbox of client writes, built with db-postgres: wins when disconnections are short.
- Convergent data types that need no fallback code: none in tree.
