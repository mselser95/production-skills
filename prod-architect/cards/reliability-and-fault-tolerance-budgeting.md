---
id: reliability-and-fault-tolerance-budgeting
cite: ddia2:ch02
edition: 2e
evidence: moderate
thresholds: derived
decision: which faults the design must tolerate, with what redundancy, and what availability figure it can honestly promise
tools: infra-kubernetes, infra-terraform
related: durability-and-recovery, backpressure-and-overload, deployment-substrate-choice, configuration-and-safe-rollout
---
## When
Preconditions: You have a list of dependencies with their own availability, the failure domains (process, host, zone, region) and the recovery time you can demonstrate in a drill. [own: demonstrated recovery, not assumed, a judgement call of this card]
Scale: A 99.9% promise allows about 43 minutes of downtime per 30 days; 99.99% allows about 4.3 minutes, which only automated recovery meets. [own: arithmetic on a 30-day month]
## Choose
- Compute the ceiling: a chain of serial dependencies multiplies their availabilities, so ten dependencies at 99.9% give about 99.0%. [own: arithmetic, independence assumed, a judgement call of this card]
- Give each failure domain one redundant copy of every stateful and stateless component before adding a second layer of protection elsewhere. [own: redundancy-first ordering, a judgement call of this card] [tools: infra-kubernetes]
- Spread replicas over at least 3 zones for anything that needs a majority, so one zone loss keeps quorum. [own: majority arithmetic, a judgement call of this card] [tools: infra-terraform]
- Treat operator and configuration mistakes as the main fault source and make rollback one command. [cite: paper:what-bugs-cause-production-cloud-incidents]
- Inject faults on purpose in a staging environment quarterly: kill a node, drop a zone, slow a dependency by 10 times. [own: cadence is a planning figure]
- Degrade rather than fail: name per dependency what the product does without it. [own: graceful degradation rule, a judgement call of this card]
## Avoid
- Quoting the vendor's availability figure as your own. [own: dependency chain multiplies, a judgement call of this card]
- Redundancy that shares a failure domain, such as two replicas on one host or one shared control plane. [own: correlated failure, a judgement call of this card]
- A recovery procedure nobody has run. [own: untested recovery is an assumption]
## Trade-offs
Each additional nine roughly multiplies cost by 2 to 3 for the same workload, because it requires another failure domain and automation. [own: rule of thumb, varies widely] Reverse the target when measured incidents show the budget is consumed by deploys rather than hardware: then invest in rollout safety, not replicas.
## Failure modes
- Correlated failure: all replicas fail together. Detect by checking that replica placement spreads over zones and watching simultaneous restarts.
- Failover works on paper only. Detect with drill results: time to recover versus promise, tracked per quarter.
- Retry storms amplify a partial outage. Detect with request rate to the dependency exceeding client rate by more than 2 times.
## Alternatives
- Cluster scheduler restarts and spreads pods, built with infra-kubernetes.
- Provisioned multi-zone infrastructure as code, built with infra-terraform.
- Manual runbooks on fixed hosts, built with infra-ansible.
