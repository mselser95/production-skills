---
id: fault-injection-in-production
cite: paper:chaos-engineering
evidence: anecdotal
thresholds: derived
decision: whether resilience is verified by injecting real faults (instance loss, latency, dependency failure) as controlled experiments, and whether those run in production or only in test environments
tools: infra-kubernetes, infra-terraform
related: incident-class-triage-and-prevention, reliability-and-fault-tolerance-budgeting, failfast-and-restart-masking
---
## When
Preconditions: The service has a steady-state business metric you can measure in near real time, automated rollback or abort, and redundancy that is supposed to mask the faults you will inject. [own: without masking there is nothing to verify]
Scale: Start once the system has more than 1 replica per tier and an availability target of 99.9 % or above; an experiment budget of a few minutes of degraded traffic per month fits inside the 43 minute monthly error budget. [own: 30 x 24 x 60 x 0.001 is about 43 minutes]
## Choose
- Frame each experiment as a hypothesis about a steady-state metric that reflects user experience, such as successful starts per second, and test whether it holds while the fault runs. [cite: paper:chaos-engineering]
- Inject faults that mirror real events (instances dying, latency, dependency errors) rather than artificial ones nobody has seen. [cite: paper:chaos-engineering]
- Run experiments in production, because staging differs from it in traffic, data and configuration. [cite: paper:chaos-engineering] [own: start there only after the same experiment passes in staging]
- Automate experiments to run continuously, so resilience is rechecked after every change rather than once. [cite: paper:chaos-engineering]
- Limit each experiment to a small share of traffic or one zone, with an abort that fires automatically when the steady-state metric moves past a threshold. [own: the abort bounds harm to the budget] [tools: infra-kubernetes]
- Turn every experiment that broke the hypothesis into a fixed defect and a regression experiment. [own: findings left unfixed repeat as incidents]
## Avoid
- Injecting faults into a system with known single points of failure; fix those first, the experiment will only confirm them. [own: known gaps need fixes, not experiments]
- Experiments without an owner watching or an automatic abort. [own: an unattended fault becomes an incident]
- Judging success by internal metrics such as CPU alone while user-visible success rate drops. [own: internal metrics can look fine during user harm]
## Trade-offs
Production experiments find weaknesses that only real traffic and configuration expose, at the cost of planned, bounded user impact and the engineering to abort safely. Staging-only fault tests are safe but miss production-only causes. Reverse toward staging-only when the error budget is spent or no automatic abort exists; reverse toward production experiments once staging runs pass and incidents keep coming from untested failure paths.

Reversal trigger: Restrict injection to staging when a production experiment causes customer-visible errors above 0.1% of requests, and stop it at once at the burn rate that pages. [own: a tenth of a percent errors is a typical per-experiment budget]

## Failure modes
- Experiment exceeds its blast radius. Detect with steady-state metric per cell and an abort that fires on a threshold, logged per run.
- Experiments stop running after an infrastructure change. Detect with the date of the last run per experiment.
- Findings pile up unfixed. Detect with open resilience defects and their age.
## Alternatives
- Pod and node disruption on the orchestrator with automated abort, built with infra-kubernetes: wins for service-level faults.
- Zone or dependency failure drills provisioned as code, built with infra-terraform: wins for infrastructure-level faults.
- Hosted fault-injection platform: none in tree.
