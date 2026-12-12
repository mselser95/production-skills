---
id: modular-monolith-runtime-split
cite: paper:towards-modern-development-cloud-applications
evidence: anecdotal
thresholds: derived
decision: write the application as logical components with explicit interfaces and decide separately which are co-located in one process
tools: monorepo-root, service-go, service-rust
related: monolith-first-module-boundaries, cross-service-transactions, team-structure-and-module-boundaries, remote-calls-are-not-local-calls
---
## When
Preconditions: The code already has, or can get, components with narrow interfaces, and the question is which run in one process and which in separate ones. Check it by listing, for each component pair, call rate, payload size and whether one needs to scale or fail independently of the other.
Scale: Cross-process calls cost orders of magnitude more than local calls, so a pair with a high call rate should stay local unless scaling forces a split. [own: network round trip versus function call] Numeric bar: calls over 1000 per second between a pair keep them local. [own: a thousand calls a second makes a network hop a real cost]
## Choose
- Before moving a module out of process, review its interface for what a network adds: latency per call, partial failure with an unknown outcome, and no shared memory. [cite: paper:note-on-distributed-computing]
- Define components by explicit interfaces and keep the interface the same whether the call is local or remote, so placement is a deployment choice. [cite: paper:towards-modern-development-cloud-applications]
- Pick component boundaries by the decisions each hides, so that a change stays inside one component. [cite: paper:decomposing-systems-into-modules]
- Choose the boundaries and the first split by the monolith-first-module-boundaries card; this card covers only the later runtime decision of which components share a process. [own: pointer to avoid restating that card]
- Release all components of one application together as one versioned unit, so no caller meets a callee of another version. [cite: paper:towards-modern-development-cloud-applications]
- Generate serialization for the remote case from the interface, not by hand at each boundary. [cite: paper:towards-modern-development-cloud-applications]
- Keep a single repository and a single build for the components so an interface change and its callers land in one change. [own: atomic changes need one tree] [tools: monorepo-root]
- Make remote calls explicit in failure handling even when local-looking: every interface method can fail, time out and be retried. [own: a hidden network is the usual trap] [tools: service-go, service-rust]
## Avoid
- Shared mutable state between components that may be split, such as a package-level cache or a shared table both write. [own: a split then turns hidden sharing into inconsistency]
- Rolling components independently while they share an unversioned internal interface. [cite: paper:towards-modern-development-cloud-applications]
- Components cut along processing steps, so that one change touches all of them. [cite: paper:decomposing-systems-into-modules]
- Treating the runtime split as free: transactions that were local become distributed after it. [own: atomicity ends at the process boundary]
## Trade-offs
You remove version skew between services and per-boundary hand-written serialization, and you gain placement flexibility. You require atomic rollouts of the whole application and discipline about state; a rollout bug now affects every component at once, so use staged rollout.
Reverse to independent services when teams need separate release cadences that a single versioned release blocks. [own: coordination cost of one release unit]

Reversal trigger: Split a module into its own process when its CPU or memory needs differ by over 5 times from its neighbours, or deploys of other modules are blocked more than weekly by it. [own: five times different resource needs prevents sharing one runtime]

## Failure modes
- Hidden shared state breaks after a split. Detect with a test that runs each component in its own process.
- A local call becomes remote and exceeds its latency budget. Detect with per-call latency by placement.
- A partial rollout leaves two versions talking. Detect with a version label on every request and an alert on mixed versions.
- Retried remote call duplicates an effect. Detect with duplicate idempotency keys.
## Alternatives
- Single process with module boundaries, built with service-go: wins while no force demands a split.
- Separate services with independent releases, built with service-node: wins when cadences differ.
- One repository for all components, built with monorepo-root: wins for atomic interface changes.
- Component framework with generated placement, none in tree: wins at large scale once adopted.
