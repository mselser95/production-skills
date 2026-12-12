---
id: architecture-erosion-and-boundary-enforcement
cite: paper:big-ball-of-mud
evidence: anecdotal
thresholds: derived
decision: when to accept expedient, loosely structured code and when to spend on enforcing module boundaries, quarantining the mess, or rebuilding
tools: monorepo-root, service-go, design-system, service-cpp, service-dotnet, service-elixir, service-java, service-kotlin, service-php, service-ruby, service-scala
related: monolith-first-module-boundaries, maintainability-requirements-as-checks, essential-state-and-accidental-complexity
---
## When
Preconditions: You can measure how often a change touches more than one module and how many dependency edges cross module lines, and you know whether the code is a short-lived experiment or a product that will live for years. [own: lifetime decides if structure repays itself]
Scale: Enforce boundaries once more than 2 teams or more than about 50,000 lines share one codebase, or once a typical change touches more than 3 modules. [own: past that, one person cannot hold the dependency graph]
## Choose
- Admit that unstructured systems usually arise from deadlines, turnover and growth that nobody planned, not from incompetence, and budget for structure the way you budget for features. [cite: paper:big-ball-of-mud]
- Allow throwaway code for a real experiment, but write down its expiry and delete it or rebuild it before it becomes load-bearing. [cite: paper:big-ball-of-mud] [own: the expiry date is what stops the prototype shipping]
- Grow the system in small steps and keep it working after each one, refactoring as understanding improves rather than designing every module up front. [cite: paper:big-ball-of-mud]
- Separate the parts that change at different rates (domain rules, adapters, configuration) so each can be replaced without touching the others. [cite: paper:big-ball-of-mud]
- Turn the intended module graph into a build-time check that fails on a forbidden import, so erosion is caught in review instead of discovered years later. [own: a rule nobody runs decays with the first deadline] [tools: monorepo-root]
- Quarantine the worst region behind one narrow interface before rewriting it, so callers stop depending on its internals while you work. [cite: paper:big-ball-of-mud]
## Avoid
- A full rewrite as the first response to a messy codebase; it freezes features and usually recreates the old mess under new deadlines. [own: the forces that made the mess are still present]
- Boundary rules that exist only in a diagram; without an automated check they stop matching the code within months. [own: diagrams are never on the merge path]
- Splitting a tangled monolith into services to fix structure; the tangle becomes network calls with partial failure added. [own: distribution amplifies coupling instead of removing it] [tools: service-go]
## Trade-offs
Expedient structure ships the first version fastest and is right for code with a short life. Enforced boundaries cost review friction and some duplication but keep change cost flat as the codebase grows. Reverse toward enforcement when change lead time or cross-module change ratio rises two quarters in a row; reverse toward tolerance for code you will delete within a quarter.

Reversal trigger: Start enforcing boundaries when a module is touched by more than 3 teams or the median change touches more than 5 files across modules; relax them if enforcement review time exceeds 15% of change time. [own: three teams on one module is where merge conflicts become weekly]

## Failure modes
- Erosion: forbidden dependency edges accumulate. Detect with a count of cross-module imports per release, failing the build on any new forbidden edge.
- Prototype goes to production unchanged. Detect with an expiry tag on experimental modules and a build check that fails after the date.
- Quarantine interface leaks internals. Detect by counting callers that import the quarantined package directly.
## Alternatives
- One repository with enforced module graph, built with monorepo-root: wins for most teams below a few hundred engineers.
- Separate deployable services per bounded area, built with service-go: wins only once module boundaries have held for a while and teams need independent release.
- Full rewrite: none in tree; wins rarely, when the platform itself is end of life.
- Zone rules the build itself enforces, in each service template: service-dotnet (the compiler is the boundary), service-java (ArchUnit rules that fail the build when the core reaches the shell), service-kotlin and service-scala (core purity judged on bytecode), service-cpp (include tree and object symbols of the core, 26 planted-violation fixtures), service-elixir (compiled modules), service-php (a zone-graph check) and service-ruby (a parser gate plus runtime architecture tests); pick the runtime by service-runtime-choice first, since the rule set differs per template and none of them replaces review of the ports.
- The design-system unit applies the same idea to styling: a theme-contract key that names no token fails the type check.
