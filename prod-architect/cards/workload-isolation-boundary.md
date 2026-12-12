---
id: workload-isolation-boundary
cite: paper:firecracker
evidence: moderate
thresholds: derived
decision: which isolation boundary separates workloads that share hardware: plain containers on a shared kernel, sandboxed containers, lightweight virtual machines, or dedicated hosts
tools: infra-kubernetes, infra-terraform
related: deployment-substrate-choice, multi-tenancy-data-isolation, cold-start-and-image-distribution
---
## When
Preconditions: You know whether the code you run is your own, a customer's, or arbitrary uploaded code, and whether a kernel escape by one workload would expose another party's data. [own: the threat is who wrote the code]
Scale: The boundary matters once more than 1 party's code shares a host, or once you pack more than about 10 short-lived workloads per host where a VM per workload would waste memory. [own: density is what makes full VMs costly]
## Choose
- Run only your own trusted services as ordinary containers on a shared kernel; the namespace and cgroup boundary is enough when every workload has the same owner. [own: same owner means no cross-tenant attacker] [tools: infra-kubernetes]
- For code written by customers or strangers, put each tenant behind a hardware virtualization boundary, because a shared kernel exposes a large system-call surface to every tenant. [cite: paper:firecracker]
- Prefer a minimal virtual machine monitor that emulates few devices, which keeps both the attack surface and the per-VM memory and boot cost small enough for dense, short-lived workloads. [cite: paper:firecracker]
- Defend in depth around the VM: run the monitor process itself in a restricted, unprivileged jail with a narrow system-call filter. [cite: paper:firecracker]
- Never place two tenants in the same lightweight VM to save memory; the VM is the tenant boundary, and packing breaks it. [own: shared VM means a shared kernel again]
- When legal or contractual terms require physical separation, use dedicated hosts per tenant provisioned as code, and price it accordingly. [own: physical separation is a contract term] [tools: infra-terraform]
## Avoid
- Treating container image signing or scanning as isolation; it says who built the code, not what it can reach at runtime. [own: provenance does not limit runtime reach]
- Privileged containers or host-path mounts for any multi-tenant workload. [own: either one hands the host to the tenant]
- A full general-purpose VM per short function invocation when density and start time matter; boot time and memory overhead then dominate cost. [cite: paper:firecracker]
## Trade-offs
Shared-kernel containers are the densest and fastest to start, with the weakest boundary. Lightweight VMs cost some memory and start latency per workload but give a hardware boundary. Dedicated hosts give the strongest separation and the worst utilisation. Reverse toward stronger isolation the first time untrusted code enters the platform or a kernel escape is published for your kernel; reverse toward containers when every workload on the host is your own again.

Reversal trigger: Move to sandboxed or virtual machine isolation when tenants run untrusted code; stay on containers only for code from one trust domain, with the extra start time above 500 ms as the cost. [own: 500 ms of start is the typical sandbox cost]

## Failure modes
- A multi-tenant pool quietly admits untrusted workloads onto the shared-kernel node group. Detect with an admission policy that rejects tenant workloads lacking the sandbox runtime class, and alert on rejects.
- Noisy neighbour through shared caches, disk or network even across VMs. Detect with per-tenant latency percentiles against host saturation.
- Snapshot-restored VMs share random seeds or identifiers. Detect by checking uniqueness of generated ids and entropy reseed on restore.
## Alternatives
- Containers on a shared kernel with namespaces and cgroups, built with infra-kubernetes: wins for single-owner workloads.
- Dedicated hosts per tenant, built with infra-terraform: wins when contracts require physical separation.
- Lightweight virtual machine runtime: none in tree.
