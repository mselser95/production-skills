---
id: monolith-first-module-boundaries
cite: paper:decomposing-systems-into-modules
evidence: moderate
thresholds: derived
decision: start as one deployable with strong internal module boundaries and split a service out only when a named force demands it
tools: monorepo-root, service-go, service-node, service-python, service-rust
related: single-node-before-distributed, end-to-end-and-layering, essential-state-and-accidental-complexity, modular-monolith-runtime-split, team-structure-and-module-boundaries, architecture-erosion-and-boundary-enforcement
---
## When
Preconditions: One team or a few teams share a codebase, deploys are coupled by one release train today, and no module has a different scaling, availability or compliance need that you can measure. Check it by listing, per module, its peak request rate, its error budget and its data class.
Scale: Fits while about 5 teams [own: coordination cost rises past a handful of teams] share the repository and one process still serves the peak load with headroom of at least 2 times [own: planning figure for burst absorption].
## Choose
- Expect boundaries to erode under deadline pressure unless a check enforces them, and wall off the worst tangle behind one interface before any rewrite. [cite: paper:big-ball-of-mud]
- Cut modules around the decisions most likely to change, so each module hides one such decision behind a small interface, rather than around the steps of the processing flow. [cite: paper:decomposing-systems-into-modules]
- Expect the module map to mirror the communication structure of the teams that build it, and plan for that. [cite: paper:how-do-committees-invent]
- Enforce boundaries in the build: one package per module, imports checked by a linter, no shared database tables across modules, all in one repository. [own: build-time enforcement is what keeps a monolith modular] [tools: monorepo-root, service-go]
- Keep essential state and logic apart from accidental machinery such as caches, retries and ordering, so a module can later move out without dragging its data model along. [cite: paper:out-of-the-tar-pit]
- Hide each module's schema behind its interface, so no other module reads its tables. [cite: paper:decomposing-systems-into-modules]
- Split a module into its own service only when one of these holds: independent scaling beyond 10 times [own: planning figure tuned per workload] the rest, a separate failure domain, a different release cadence, or a team boundary that already exists. [own: each trigger is a measurable force, not taste] [tools: service-go, service-node, service-python, service-rust]
```yaml
linters-settings:
  depguard:
    rules:
      billing-isolated:
        files: ["**/internal/billing/**"]
        deny:
          - pkg: "example.com/app/internal/orders"
            desc: use the orders public interface
```
## Avoid
- Splitting by technical layer or by pipeline step, which spreads every change across all the modules. [cite: paper:decomposing-systems-into-modules]
- Starting with many services before the boundaries are proven, which freezes a guess as a network contract. [own: premature splits turn refactors into cross-team migrations]
- One shared schema that every module reads and writes directly, since it makes the interface the whole table set. [cite: paper:decomposing-systems-into-modules]
## Trade-offs
One deployable gives atomic refactors, one transaction scope and cheap local calls, at the price of a shared release and a shared blast radius. Services buy independent deploys and isolation, and charge you network failures, versioned contracts and distributed tracing.
Reverse the monolith choice when two modules need independent scaling past the 10 times figure above or a separate failure domain, and then extract only that module.

Reversal trigger: Split a service out when more than 2 teams collide on its release weekly, or its scaling profile differs by over 5 times. [own: two teams colliding weekly is a recurring release cost]

## Failure modes
- The modular monolith decays into a ball of mud because imports are not enforced. Detect it with a lint gate counting cross-module imports that bypass the public interface; any increase fails the build.
- A split is made along a unit of code that still shares tables, so every call needs a distributed transaction. Detect it with a count of cross-service joins or two-phase writes per request; above zero means the cut is wrong.
- Service layout mirrors an old org chart and every feature needs 3 or more teams to ship. Detect it with median cross-team pull requests per feature.
## Alternatives
- Single deployable with module boundaries, built in monorepo-root with one of service-go, service-python, service-node or service-rust: wins below the scale line above.
- Independent services per module, built with service-go: wins when one of the listed split triggers is measured, not guessed.
- Event-driven modules over a broker, built with broker-kafka: wins when modules must be decoupled in time and replay matters.
