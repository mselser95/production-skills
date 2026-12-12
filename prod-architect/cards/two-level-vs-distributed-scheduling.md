---
id: two-level-vs-distributed-scheduling
cite: paper:mesos
evidence: moderate
thresholds: derived
decision: whether cluster tasks are placed by one central scheduler, by a two-level split between a resource allocator and per-framework schedulers, or by many stateless schedulers sampling workers
tools: infra-kubernetes
related: deployment-substrate-choice, declarative-reconciliation-controllers, sampled-load-choice-and-stale-signal, load-balancing-strategy
---
## When
Preconditions: Several workload types (long services, batch, short analytics tasks) share one pool of machines, and each has its own placement logic or latency need. [own: one scheduler with one policy fits a single workload class]
Scale: Tasks lasting under 1 s at more than 1000 task launches per second, where a central scheduler's queue becomes the latency floor. [own: assuming one decision loop handles a few thousand placements per second]
## Choose
- Use one central scheduler with a shared cluster state and per-workload policy plugins while the launch rate stays well below one decision loop's limit; this is the default for services and batch jobs. [cite: paper:borg-omega-kubernetes]
- Use a two-level design when frameworks differ strongly: the allocator offers resources to each framework, and the framework accepts or declines offers and places its own tasks. [cite: paper:mesos]
- Use shared-state scheduling when several scheduler implementations must place onto the same machines: each keeps a private copy of cell state, decides in parallel, commits atomically, and on conflict resyncs and retries. In the paper's lightweight simulator (synthetic workloads from empirical distributions), job wait times were comparable to a multi-path monolithic scheduler, and unlike it there was no head-of-line blocking between batch and service jobs; the authors read this as conflicts being relatively rare. [cite: paper:omega]
- Commit placements as incremental transactions (accept all but the conflicting changes) so a conflict cannot starve a job, and reserve all-or-nothing commits for jobs that need every task at once; approximating a gang start by hoarding resources wastes capacity and can deadlock. [cite: paper:omega]
- Use batch sampling for jobs of many very short tasks: for a job of m tasks, probe d x m random workers (d of 2 is a common start) and place the tasks on the m least loaded of them; no shared state, many schedulers in parallel. [cite: paper:sparrow]
- Add late binding: reserve a slot in the queue of every probed worker and hand the task to whichever worker frees up first, cancelling the other reservations, so a stale queue-length reading cannot park a task behind a long one. [cite: paper:sparrow]
- Tune the probe count against your own load rather than copying a constant: in the paper's 110-machine runs, probing only slightly more than one worker per task already beat random placement at high load, while a much higher ratio began to hurt through extra messages. [cite: paper:sparrow]
- Count the price of late binding before adopting it: a worker idles while it asks the scheduler for the task, a share of d x RTT out of service time plus d x RTT per task, so it pays when tasks are long against the round trip and not when the two are comparable. [cite: paper:sparrow]
- Keep long-running and short-task workloads on separate pools or priorities, so short tasks do not wait behind services. [own: a queue behind a long task has no bounded wait]
## Avoid
- A two-level offer scheme with a framework that holds offers while it decides; the allocator starves the others. [cite: paper:mesos]
- Expecting a sampling scheduler to do bin packing, gang placement or inter-job constraints (such as keeping one user's jobs off another's machines); the paper's design omits those on purpose, and supports only per-job and per-task constraints by sampling among eligible machines. [cite: paper:sparrow]
## Trade-offs
The central scheduler places best and scales to a limit; two-level gives policy freedom at the price of partial information; sampling gives launch rate and loses global optimisation and fairness. Shared-state scheduling costs work redone when a commit conflicts and a full copy of cluster state in every scheduler. [cite: paper:omega] Reverse towards central when placement quality (bin packing, constraints) costs more than launch latency.

Reversal trigger: Move from one central scheduler to two-level or distributed when it places under 100 tasks per second at the cluster's peak; stay central below. [own: 100 placements per second is a single scheduler's comfort]

## Failure modes
- Scheduler queue grows. Detect with scheduling latency percentile and pending-task age.
- Offer hoarding or probe herds. Detect with offers held per framework and worker queue length variance.
## Alternatives
- Kubernetes default scheduler with custom schedulers per workload, built with infra-kubernetes.
- none in tree for a distributed sampling scheduler.
