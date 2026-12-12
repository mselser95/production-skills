---
id: managed-vs-self-hosted-data-system
cite: ddia2:ch01
edition: 2e
evidence: moderate
thresholds: derived
decision: whether a data store is run by a cloud provider as a managed service or operated by the team on its own machines
tools: db-postgres, infra-terraform
related: deployment-substrate-choice, single-node-before-distributed, oltp-vs-analytics-store, disaster-recovery-and-backup-policy
---
## When
Preconditions: You know the team's on-call capacity in people, the monthly bill of the managed option at your data size, and the features of the engine you must have (extensions, version pinning, access to disk). [own: the three inputs decide the comparison]
Scale: Self-hosting starts to be considered when the managed bill per month exceeds the loaded cost of the 0.5 engineer you would dedicate to operating it. [own: arithmetic with an assumed half-engineer of operating time]
## Choose
- Default to a managed service for stores that are not your product differentiator: the provider carries backups, patching and failover practice. [cite: ddia2:ch01]
- Weigh the lock-in as a price: exit cost is the time to export and reload your data size at the provider's egress rate. [own: lock-in cost equals export time times the staff needed during it] [cite: ddia2:ch01]
- Prefer a store whose compute and storage scale apart when load is bursty, as with cloud-native engines. [cite: paper:aurora]
- Self-host when you need engine control the provider withholds, or a fixed predictable load makes reserved machines cheaper. [own: a flat load removes the elasticity premium] [tools: db-postgres]
- Describe the setup as code whichever side you pick, so a rebuild is a command. [own: undocumented hand setup is the failure that appears on rebuild] [tools: infra-terraform]
## Avoid
- Comparing the managed price with hardware cost alone, which leaves out the people hours. [own: operations time is the dominant hidden term]
- Choosing a managed service without testing a restore into a fresh account. [own: an unrestored backup is a claim and not a recovery]
## Trade-offs
Managed services shift effort and risk to the provider and cost more per unit; self-hosting gives control and low unit cost and needs staff who rehearse failures.

Reversal trigger: Move self-hosted when the managed bill exceeds 3 times the self-run cost including on-call time, or when a needed setting is unavailable. [own: three times the self-run cost covers on-call risk]

## Failure modes
- Provider limit reached during growth. Detect it with quota and connection utilization against the plan limits.
- Cost drift. Detect it with monthly spend per data size against the forecast.
## Alternatives
- Terraform-managed instances in infra-terraform with db-postgres.
- Orchestrated database on infra-kubernetes, with operator ownership.
- Managed service from a provider; none in tree.
