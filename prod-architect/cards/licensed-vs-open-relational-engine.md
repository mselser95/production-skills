---
id: licensed-vs-open-relational-engine
cite: ddia2:ch01
edition: 2e
evidence: anecdotal
thresholds: derived
decision: whether the relational engine is a licensed proprietary one (SQL Server) or an open-source one, given what already depends on the vendor, what the licence costs per core, and how development and CI environments stay equal to production
tools: db-sqlserver, db-postgres, db-mysql, db-oracle
related: embedded-vs-server-relational-store
---
## When
Preconditions: A server relational store is already chosen over an embedded one, and you can list the existing systems, drivers, reporting tools and stored procedures that require a specific vendor's dialect or protocol. [own: a hard dependency on one dialect is the only strong reason to pay for a licensed engine]
Scale: Licence cost grows with cores, so at more than 16 licensed cores per environment the licence line can exceed the engineering cost of migrating dialect-specific code. [own: assuming a per-core price, the licence bill scales with the same cores that scale throughput]
## Choose
- Default to an open-source engine when nothing in your estate requires the vendor; the licence then buys no capability you use. [cite: ddia2:ch01] [tools: db-postgres, db-mysql]
- Choose SQL Server when existing applications, reporting tools or stored procedures are written against its dialect and its drivers, and the rewrite costs more than the licence. [own: migration cost against licence cost is the whole decision] [tools: db-sqlserver]
- Read and accept the vendor's licence terms by a named person before any container runs; the module passes the acceptance variable through and never sets it. [own: an unaccepted licence is a legal exposure the pipeline must not create silently] [tools: db-sqlserver]
- Treat the free Developer edition as development and test only, and put the production edition (Standard, Enterprise or a licensed managed service) in the deployment plan from the start. [own: the Developer edition is not licensed for production, so a pipeline that ships it is a defect; the free Express edition is allowed in production only within size and compute caps, so verify the current limits for your version (the module pins 2022) and leave the licence terms to the owner to read] [tools: db-sqlserver]
- Keep one image pinned by digest and the same settings table for local runs and CI, so a version change is a reviewed diff. [own: an unpinned tag lets CI and a laptop run different engine builds] [tools: db-sqlserver]
## Avoid
- Running the Developer edition behind production traffic because it is the one the test setup already uses. [own: the Developer edition is not licensed for production, and the licence terms are the owner's to read]
- Choosing a licensed engine for one feature that an open-source extension also gives; the licence then covers the whole estate for one feature. [own: the price attaches to every core, not to the feature]
## Trade-offs
A licensed engine gives vendor support, tooling and compatibility with existing estate at a recurring cost and a procurement dependency; an open-source engine removes the cost and moves support to your team or a provider. Reverse when the yearly licence exceeds one third of the estimated migration cost. [own: assuming the migration is amortised over 3 years, one third of its cost is the yearly figure to compare with the licence]

Reversal trigger: Revisit the licence when annual cost per core times cores exceeds 20% of the engineering cost of a port, or a vendor-only feature is used in under 3 places. [own: a fifth of the port cost per year makes switching pay in five]

## Failure modes
- A production database runs an edition not licensed for it. Detect with a startup check that reads the engine's edition and fails outside the approved list.
- Test and production differ in engine build. Detect with the digest in CI compared to the production version at deploy time.
- Local runs on an arm laptop are slow under emulation. Detect with the container start time above 2 minutes in the developer setup check.
## Alternatives
- SQL Server, single node for development and CI, built with db-sqlserver; the module is not a production deployment. [tools: db-sqlserver]
- Oracle Database Free, single node, built with db-oracle: the vendor's image under the vendor's free-use terms and inside the Free edition's limits (2 CPU threads, 2 GB RAM, 12 GB of user data per database); read and accept the terms by a named person before any container runs, and CI never pulls it (the live lane is manual). [tools: db-oracle]
- PostgreSQL, built with db-postgres: the open default. [tools: db-postgres]
- MySQL, built with db-mysql: open, when the estate is already on it. [tools: db-mysql]
