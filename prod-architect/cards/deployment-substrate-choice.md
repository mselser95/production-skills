---
id: deployment-substrate-choice
cite: paper:large-scale-cluster-management
evidence: moderate
thresholds: derived
decision: whether the service runs on a few automation-configured hosts, on a container orchestrator, or as functions
tools: infra-kubernetes, infra-ansible, infra-terraform
related: tail-latency-and-fanout, backpressure-and-overload, single-node-before-distributed, cold-start-and-image-distribution, configuration-and-safe-rollout, declarative-reconciliation-controllers, infrastructure-as-code-boundaries, managed-vs-self-hosted-data-system, reliability-and-fault-tolerance-budgeting, autoscaling-and-resource-limits, workload-isolation-boundary, two-level-vs-distributed-scheduling, faas-fit-for-data-heavy-workloads
---
## When
Preconditions: You know how many distinct services you deploy, the p99 latency target, whether traffic is steady or spiky, and whether a platform team exists to run a scheduler. [own: these four inputs decide the substrate]
Scale: Below roughly 10 deployable services on steady traffic, plain hosts usually cost less to operate than a cluster; above that, or with bursty load, a scheduler starts paying for itself. [own: planning heuristic, depends on team size]
## Choose
- Run untrusted or customer-supplied code behind a hardware virtualization boundary such as a minimal virtual machine, not only a container on a shared kernel. [cite: paper:firecracker]
- Start with a few hosts configured by automation when services are few, load is steady and nobody owns a cluster; a rolling restart script plus a load balancer health check is enough. [own: operating a scheduler is a standing cost] [tools: infra-ansible]
- Move to an orchestrator when you run many services and need bin packing, automatic restart of failed tasks and controlled rollouts, since a scheduler places work by declared resource needs and keeps the machines busy. [cite: paper:large-scale-cluster-management] [tools: infra-kubernetes]
- Describe the desired state of each workload declaratively and let controllers converge to it, instead of scripting imperative steps. [cite: paper:borg-omega-kubernetes] [tools: infra-kubernetes]
- Set memory requests equal to memory limits and a CPU request without a CPU limit for latency-sensitive services, so the scheduler reserves what the process needs and throttling does not add pauses. [own: common practice, verify with throttling metrics] [tools: infra-kubernetes]
- Use functions only for spiky or rare work that tolerates a cold start; large images are fetched lazily in chunks and cached, which is how a function platform shortens a start. [cite: paper:demand-container-loading-aws]
- Keep image size small and start paths short, because start time is the cost the scheduler and the function platform both pay on every placement. [own: pulling an uncached image adds start time on every new node]
- Keep data-heavy and state-holding work off function platforms, because functions are short-lived, exchange data through slow storage and ship data to code. [cite: paper:serverless-one-step-forward]
- Test a workload against the four limits the Berkeley view lists for functions (storage for fine-grained operations, fine-grained coordination, standard communication patterns, predictable performance) before choosing them; where one binds, expect a VM-based service beside the functions. [cite: paper:cloud-programming-simplified]
```yaml
# fragment: only the keys that carry the decision
apiVersion: apps/v1
kind: Deployment
spec:
  replicas: 2
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0
      maxSurge: 1
  template:
    spec:
      containers:
        - name: app
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              memory: 128Mi
```
- When several kinds of workload share one machine pool, prefer a shared pool with per-workload placement logic over static partitions per team, which strand idle capacity. [cite: paper:mesos]
## Avoid
- Overcommitting CPU or memory on nodes that host latency-sensitive services; contention for the same cores and cache lines inflates the tail even when averages look fine. [own: shared-resource interference raises p99 first]
- A memory limit below the real peak, which turns a spike into an out-of-memory kill and a restart loop. [own: kill is the kernel's response to exceeding the limit]
- Adopting an orchestrator for two or three services without anyone on call for the cluster itself. [own: control plane upgrades and node pools are ongoing work]
- Functions for steady high-throughput paths, where per-invocation cost and cold starts both exceed a running process. [own: pay-per-call loses to always-on at steady load]
## Trade-offs
A scheduler buys packing density, self-healing and uniform rollouts; you pay with a control plane to upgrade, networking and policy layers to learn, and a new failure domain. Reverse when the operating cost of the cluster exceeds the savings in density, for example a handful of steady services with no platform owner; or reverse to functions only for the bursty tail. Hosts are simple and predictable but each new service repeats manual capacity planning. Functions remove capacity planning and add cold starts and platform limits. The in-tree infra-kubernetes module ships a hardened Deployment, PodDisruptionBudget and HorizontalPodAutoscaler and gates them offline; it does not provision a cluster. infra-ansible ships a hardening role and inventories for hosts; infra-terraform ships a queue module and a state bucket module, not compute.

Reversal trigger: Move from a few hosts to an orchestrator at 10 or more services or 3 teams deploying independently; move to functions only for idle time above 90% of the day. [own: assuming each service keeps a deploy script, health check and port map, ten services mean 30 hand-kept artefacts; count deploy incidents per quarter traced to host drift]

## Failure modes
- CPU throttling lifts p99 while average CPU looks low. Detect with the container throttled-periods ratio.
- Restart loops after memory kills. Detect with restart count and last-state reason on the pod.
- Rollout stalls because new pods never become ready. Detect with the deployment's unavailable replicas and rollout progress deadline.
- Pods packed onto one node or zone lose capacity together. Detect by pod count per node and per zone.
## Alternatives
- Few automation-configured hosts, built with infra-ansible: wins at small service count and steady load.
- Orchestrator manifests, built with infra-kubernetes: wins with many services, bursty load and a platform owner.
- Provision the machines or clusters themselves with infra-terraform; it complements either choice.
- Functions platform: none in tree.
