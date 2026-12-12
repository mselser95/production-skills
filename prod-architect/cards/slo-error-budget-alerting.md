---
id: slo-error-budget-alerting
cite: paper:site-reliability-engineering
evidence: moderate
thresholds: derived
decision: how a service turns its availability or latency objective into an error budget, and which burn-rate conditions page a person versus open a ticket
tools: infra-kubernetes
related: latency-percentiles-and-slo-budgets, reliability-and-fault-tolerance-budgeting, observability-from-day-one, operations-friendly-service-design
---
## When
Preconditions: The service has a user-visible objective (a share of good requests over a window), a counter of good and total events, and an owner who can pause releases when the budget is spent. [own: a budget with no consequence is a dashboard]
Scale: Objective of 99.9 percent over 30 days leaves 0.1 percent of requests as budget, about 43 minutes of full outage in 30 days. [own: 30 x 24 x 60 x 0.001 = 43.2 minutes]
## Choose
- Define the objective on a measurement users feel (successful responses within a latency threshold, counted at the edge or load balancer), not on a host metric. [cite: paper:site-reliability-engineering]
- Set the objective below what users would notice and above what the dependencies can deliver; a target above its dependencies' availability is not achievable. [cite: paper:site-reliability-engineering]
- Page on budget burn rate over two windows together (a long one for significance, a short one so the alert clears quickly), for example 14 times the budget rate sustained over 1 hour with a 5 minute window also above 14. [own: a 30 day window is 720 hours, so 14 x 1 / 720 = 1.94 percent of the budget spent in that hour]
- Open a ticket, not a page, for a slow burn (a rate of 1 to 3 times budget over days). [own: a slow burn spends the budget over days, so a person can act in working hours]
- When the budget is spent, freeze risky releases until the window recovers, and record that as the policy before the first incident. [cite: paper:site-reliability-engineering]
## Avoid
- Alerting on a single instantaneous error rate; short blips page people without threatening the objective. [own: a 1 minute blip uses a tiny fraction of the budget]
- An objective of 100 percent; any change then violates it. [cite: paper:site-reliability-engineering]
## Trade-offs
Burn-rate alerts page less and sooner for real problems, and need good-event and total-event counters and a long retention. Reverse to simple threshold alerts for a service too small to produce enough events in the short window.

Reversal trigger: Page when 2% of a 30 day budget burns in 1 hour (burn rate 14.4); ticket at 5% in 6 hours; change the objective when the budget is unused for 2 quarters. [own: 14.4 times burn spends 2 percent of a month in one hour]

## Failure modes
- Too few events so the short window is noisy. Detect with events per window against a minimum count, and alert flapping rate.
- Budget measured at a layer that hides failures (retries inside the client). Detect with a comparison of edge and backend error ratios.
## Alternatives
- Prometheus recording and alert rules on Kubernetes, built with infra-kubernetes, see latency-percentiles-and-slo-budgets for the latency measure.
- none in tree for a hosted SLO product.
