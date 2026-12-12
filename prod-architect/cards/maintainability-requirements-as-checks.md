---
id: maintainability-requirements-as-checks
cite: ddia2:ch02
edition: 2e
evidence: moderate
thresholds: derived
decision: which operability, simplicity and evolvability requirements are written down as measurable checks before a system is built
tools: monorepo-root, design-system, web-react
related: reliability-and-fault-tolerance-budgeting, observability-from-day-one, latency-percentiles-and-slo-budgets, architecture-erosion-and-boundary-enforcement, design-token-and-theme-contract
---
## When
Preconditions: The system will be run by people other than its authors, and you can count the components, deployment steps and teams that touch it. [own: counts turn maintainability into a measurable input]
Scale: Write these checks once the system has more than 3 deployable components or more than 1 owning team. [own: past that point nobody holds the whole design in mind]
## Choose
- State operability as tasks someone can do: restore from backup, roll back a release, add capacity, rotate a secret, each with a time budget. [cite: ddia2:ch02]
- Put the number of moving parts under a budget and require a reason for each new component, since each adds failure modes and upgrades. [own: every component adds its own upgrade and failure surface to operate]
- Treat evolvability as the ability to change a schema or an interface without a stop; list the changes expected in the next year and check each is possible online. [own: assuming a change that needs a stop is found only by listing it before it is due]
- Make each operability task a rehearsed runbook step, run on a schedule, and fail the review if one has not run in 90 days. [own: an unrehearsed procedure fails the first time under pressure]
- Keep one repository layout and one build entry point across services so a newcomer finds the checks. [own: shared layout cuts the search cost per service] [tools: monorepo-root]
## Avoid
- Writing maintainability as adjectives (clean, simple) that no one can test. [own: a requirement without a check cannot fail a review]
- Accepting accidental complexity because the feature is urgent, without a ticket and an owner to remove it. [cite: ddia2:ch02]
## Trade-offs
Explicit checks cost review time and slow early delivery, and they reduce incident time and onboarding time later.

Reversal trigger: Retire a check that has never failed in 4 quarters or add one after any incident class repeating twice. [own: four quarters of silence means the check guards nothing]

## Failure modes
- Runbooks that no longer work. Detect it with the date of the last successful drill per runbook.
- Component count creep. Detect it with deployable units per team trended each quarter.
## Alternatives
- Repository conventions in monorepo-root.
- Architecture review boards; none in tree.
- Service templates in service-go, for consistency of new services.
- Contract checked by the compiler and the test run, built with design-system and web-react: theme keys must name existing tokens at type-check time and equal each theme's keys at test time, and every package and the app carry a type-check and a test script that the root gate runs; the browser tier of the app has its own job and the root type-check does not cover it.
