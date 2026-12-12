---
id: essential-state-and-accidental-complexity
cite: paper:out-of-the-tar-pit
evidence: moderate
thresholds: derived
decision: which state a system must hold and which it can derive, and where to isolate mutable state and control flow so complexity does not spread
tools: db-postgres
related: monolith-first-module-boundaries, derived-data-and-reprocessing, event-sourcing-and-cqrs, architecture-erosion-and-boundary-enforcement
---
## When
Preconditions: A codebase keeps the same fact in more than one place (a cache, a denormalised column, an in-memory copy) and bugs cluster around keeping them in agreement; you can list the stored fields and which are derivable from others. [own: duplicated facts are the checkable symptom]
Scale: More than a handful of derived fields per entity, or more than 2 stores holding the same fact. [own: threshold chosen here, assuming review catches fewer copies than this]
## Choose
- Classify every stored field as essential (users would state it in the problem) or derived (computed from other fields); store the essential ones and mark the derived ones as caches. [cite: paper:out-of-the-tar-pit]
- Treat mutable state as the main source of complexity, since the number of states a reader must consider grows with it; reduce it before adding structure. [cite: paper:out-of-the-tar-pit]
- Keep business rules as declarative or pure functions of the essential state, so they can be tested without any store. [cite: paper:out-of-the-tar-pit]
- Put accidental concerns (caching, retries, performance indexes, ordering) behind the rules in their own layer, and add each one only when a measurement asks for it. [cite: paper:out-of-the-tar-pit]
- Store essential data in a relational schema with constraints, so that integrity rules sit with the data. [own: one place for each constraint beats rechecking in every caller] [tools: db-postgres]
- Rebuild a derived store from the essential one on a schedule or on demand and compare; drift then shows up as a count. [own: a rebuild is the only way to know a copy is right]
## Avoid
- A second writable copy of a fact without a named owner and a rebuild path. [own: two writers disagree and nothing decides which wins]
- Control flow that decides order of updates in many places; scattered order rules make state transitions depend on call order. [cite: paper:out-of-the-tar-pit]
## Trade-offs
Deriving everything keeps one source of truth and costs recomputation or read latency; caches buy latency and bring consistency work. The paper argues from principles, with no measurement on a system; treat it as design pressure. Reverse for a derived value read much more often than its inputs change, when a cache with an owner pays.

Reversal trigger: Re-derive stored state when derived values drift more than once per quarter, or when more than 3 modules mutate the same state. [own: one drift a quarter means derivation is cheaper than synchronising]

## Failure modes
- A derived copy drifts from its source. Detect with a periodic rebuild-and-compare job and its mismatch count.
- Ordering bugs after a refactor. Detect with failing transition tests that fix the order of events.
## Alternatives
- Relational constraints in one database, built with db-postgres.
- Event log as the essential state with derived views, covered in event-sourcing-and-cqrs; none in tree.
