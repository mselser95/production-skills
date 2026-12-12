---
id: infrastructure-as-code-boundaries
cite: paper:hints-computer-system-design
evidence: anecdotal
thresholds: derived
decision: which layer owns which change among provisioning, host configuration and orchestrator manifests, and how state is split
tools: infra-terraform, infra-ansible, infra-kubernetes
related: deployment-substrate-choice, end-to-end-and-layering, configuration-and-safe-rollout, declarative-reconciliation-controllers
---
## When
Preconditions: You have, or are about to have, more than one environment and more than one kind of resource (cloud objects, machines, workloads), and you can name who may apply changes to each. [own: ownership per layer is the input]
Scale: One state per environment and per blast-radius unit; a single state covering every environment grows with every resource and every apply locks all of it. [own: planning rule, not a measured limit] Numeric bar: one state per environment, split at about 500 resources. [own: five hundred resources keeps a plan within minutes]
## Choose
- Put long-lived cloud objects (queues, buckets, networks, clusters, keys) in provisioning code, with one remote state per environment, so a plan shows exactly what an apply will touch. [own: provisioning is where lifecycle and state live] [tools: infra-terraform]
- Put operating-system and service setup on machines you own in host configuration, written idempotent so a second run changes nothing; the in-tree role is checked by running twice. [own: idempotence is the property that makes re-runs safe] [tools: infra-ansible]
- Put workload shape (replicas, resources, probes, network policy, disruption budgets) in the orchestrator's manifests, rendered per environment from a shared base plus overlay. [own: these change at release speed, not at infrastructure speed] [tools: infra-kubernetes]
- Keep each interface between the layers small: a layer exports a few names or identifiers, and the next layer reads only those, so either side can change without a coordinated edit. [cite: paper:hints-computer-system-design]
- Make environments separate states and separate credentials, so a mistake in staging cannot be applied to prod; apply to prod from the main branch through a protected step. [own: blast radius follows the state boundary] [tools: infra-terraform]
- Keep secrets out of all three trees; pass identifiers of a secret store, because state files hold values of anything sensitive. [own: the in-tree terraform README states state still holds secret values] [tools: infra-terraform, infra-ansible]
```hcl
terraform {
  backend "s3" {
    key          = "example/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}
```
## Avoid
- One giant state for everything, where each plan reads every resource and a bad apply can reach all of it. [own: blast radius equals state scope]
- Managing the same object from two layers, such as a cluster object in provisioning and again in a host playbook, since the two will fight over drift. [own: dual ownership produces perpetual diffs]
- Applying from laptops with long-lived credentials. [own: no audit trail and no review of the plan]
- Using host configuration to install what the orchestrator should schedule, or the reverse. [own: two sources of truth for one workload]
## Trade-offs
More layers give smaller blast radius and clearer ownership; they cost cross-layer wiring and more pipelines. Splitting states reduces contention and risk but makes cross-state references explicit work. The in-tree modules gate each layer offline (lint, policy over a plan, schema checks); the terraform README lists what is not provable locally: real apply, drift detection, lock contention and state encryption. Reverse when two layers always change together in one release; merge them into one stack to remove the wiring.

Reversal trigger: Split a state when it passes about 500 resources or an apply takes over 10 minutes; merge states that always change together. [own: counts and time are assumed bars]

## Failure modes
- Drift: someone changes a resource by hand. Detect with a scheduled plan that must show no diff and alert otherwise.
- Stuck lock after a crashed apply. Detect with the lock age in the backend and a pipeline timeout.
- Plan differs from apply because inputs changed between them. Detect by applying only a saved plan file from review.
- A secret appears in state or in a playbook. Detect with a secret scan on the tree and restricted access to state.
## Alternatives
- Provisioning in code, built with infra-terraform: wins for cloud objects with lifecycle.
- Host configuration, built with infra-ansible: wins for machines you operate directly.
- Orchestrator manifests, built with infra-kubernetes: wins for workload shape and rollout.
- Console clicks or ad hoc scripts: none in tree, and they leave no reviewable record.
