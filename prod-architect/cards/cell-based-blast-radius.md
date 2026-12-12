---
id: cell-based-blast-radius
cite: paper:millions-of-tiny-databases
evidence: moderate
thresholds: derived
decision: whether a control or data plane runs as one large shared cluster, or as many small independent cells, each owning a slice of keys or customers, placed near the clients that depend on it
tools: infra-terraform, infra-kubernetes, db-postgres
related: reliability-and-fault-tolerance-budgeting, multi-tenancy-data-isolation, configuration-and-safe-rollout, disaster-recovery-and-backup-policy
---
## When
Preconditions: Work can be divided by a key (customer, volume, account) with little cross-key coordination, and the business cost of an outage grows with the share of customers affected. [own: a divisible key is what makes cells possible]
Scale: Cells pay once one shared cluster serves more than a few thousand customers or once a single failure would breach SLA for more than 10 % of them; a cell count of N caps one cell's loss at 100/N percent. [own: 20 cells give a 5 % blast radius]
## Choose
- Give each key its own small replicated group instead of one big shared one, so a failure or bad state in one group touches only its keys. [cite: paper:millions-of-tiny-databases]
- Place each cell's replicas close, in network terms, to the clients that need it, so the partitions that cut a client off from its cell are also the ones that cut it off from everything else. [cite: paper:millions-of-tiny-databases]
- Choose availability per key over availability of the system as a whole: what matters is whether the clients of this key can reach its cell. [cite: paper:millions-of-tiny-databases]
- Back the cell's protocol with a formal specification and model checking before running it in many copies. [cite: paper:millions-of-tiny-databases] [own: many small groups give a rare protocol bug many chances to fire]
- Deploy changes one cell at a time with a bake period between waves, so a bad change stops at one cell. [own: waves turn a global outage into a cell outage] [tools: infra-terraform]
- Keep a thin routing layer that maps keys to cells and can move a key, and keep it simpler and more static than the cells themselves. [own: the router is the shared fate left] [tools: infra-kubernetes]
## Avoid
- Shared dependencies across cells (one database, one cache, one config store) that silently rebuild a global blast radius. [own: shared state recouples the cells] [tools: db-postgres]
- Cells so small that fixed overhead per cell (monitoring, capacity headroom, deploy time) dominates cost. [own: per-cell overhead times cell count]
- Cross-cell transactions on the hot path; they reintroduce coordination and correlated failure. [own: a cross-cell call shares both cells' fate]
## Trade-offs
Cells bound the share of customers hit by any one failure or bad deploy and keep each cluster small enough to reason about, at the cost of more units to run, a routing layer, and harder cross-key features. One shared cluster is simpler and uses capacity better. Reverse toward cells after the first incident that took down all customers at once, or when a single cluster nears a size you cannot test; reverse toward fewer, larger cells when per-cell overhead exceeds the outage cost avoided.

Reversal trigger: Merge cells when a cell serves under 1% of keys yet costs a fixed minimum of 3 nodes, or when over 20% of requests need a cross-cell call. [own: a cell under 1 percent of keys but with 3 nodes wastes more than it isolates]

## Failure modes
- Hidden shared dependency takes every cell down together. Detect with a dependency inventory per cell and a game day that fails each shared component.
- Uneven cells: one grows far larger than the rest. Detect with keys and load per cell against the target.
- Router failure blocks all cells. Detect with router availability as its own SLO, alerting separately from cell health.
## Alternatives
- One cluster per region with per-tenant schemas, built with db-postgres (one server, no replicas; a cell is one server): wins below a few hundred tenants.
- Cell stamps provisioned from one module, built with infra-terraform: wins when cells are whole stacks.
- Per-key consensus groups as a managed service: none in tree.
