---
id: team-structure-and-module-boundaries
cite: paper:how-do-committees-invent
evidence: moderate
thresholds: derived
decision: how team ownership and communication paths set where module and service boundaries go
tools: monorepo-root, service-go
related: monolith-first-module-boundaries, modular-monolith-runtime-split
---
## When
Preconditions: You know the teams, who owns each module, which modules change together in pull requests, and the lead time to land a cross-team change in days. [own: change coupling is the measurable symptom]
Scale: Communication paths grow as n(n-1)/2: 6 teams have 15, 12 teams have 66. [own: arithmetic 6 x 5 / 2 gives 15, 12 x 11 / 2 gives 66]
## Choose
- Expect the architecture to mirror the communication structure of the organisation, and draw module boundaries and team boundaries together. [cite: paper:how-do-committees-invent]
- Give each module a single owning team and a written interface, and keep the path between consumer and owner short. [own: a change needing two teams' approval waits on both calendars]
- Keep team boundaries movable; expect the first decomposition to be revised. [cite: paper:how-do-committees-invent]
- Split a service only when a team boundary already exists along it. [own: a split without a team creates a network call with no owner] [tools: service-go]
- If the target design needs a boundary, reorganise ownership before cutting code. [own: assuming the code follows the owners, a boundary without an owner is not kept]
- Track pull requests touching more than 2 modules per month as the coupling signal. [own: assuming pull requests above that count signal shared change, tune per repo] [tools: monorepo-root]
- Do not turn every team boundary into a process boundary: logical modules owned by separate teams can ship in one binary, keeping ownership apart without paying for remote calls and cross-version compatibility. [cite: paper:towards-modern-development-cloud-applications]
## Avoid
- One module owned by two teams without a contract. [own: no one can approve a change alone and reviews stall]
- Designing for a team layout the company is about to change. [own: the boundaries would be redrawn right after they are built]
## Trade-offs
Aligning boundaries to teams speeds delivery now and freezes the design to the current org chart; re-orgs then force refactors.

Reversal trigger: Redraw a boundary when over 30% of changes need cross-team coordination for 2 quarters or a team owns more than 5 modules. [own: a third of changes crossing teams shows a misdrawn line]

## Failure modes
- Cross-team changes dominate. Detect with the share of PRs touching modules of two teams.
- Orphan module. Detect with modules lacking an owner in the ownership file.
- Interface churn. Detect with breaking-change count per quarter.
## Alternatives
- Monorepo with module boundaries, monorepo-root: wins for few teams.
- Separate services per team, service-go: wins when teams deploy on their own cadence.
