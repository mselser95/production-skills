---
id: latency-percentiles-and-slo-budgets
cite: ddia2:ch02
edition: 2e
evidence: moderate
thresholds: derived
decision: which latency statistic a service promises, how it is measured and aggregated, and how much error budget the promise leaves
tools: infra-kubernetes
related: tail-latency-and-fanout, rate-limiting-and-admission-control, observability-from-day-one, backpressure-and-overload
---
## When
Preconditions: Requests are timed at the server and at the caller, you can export a histogram per route, and a written promise exists per user-facing route (percentile, threshold, window). [own: the three artifacts are our intake checklist]
Scale: Percentile promises mean little under 100 requests per window; above 1000 requests per minute per route the p99 is stable enough to alert on. [own: sample-size rule of thumb from planning experience]
## Choose
- Promise the median and one tail percentile per route (p50 and p99), because the mean hides the slow users and p99.9 needs far more samples than most windows hold. [own: choice of statistics is a design heuristic]
- Record latency in fixed-bucket histograms and aggregate by summing buckets across instances; never average per-instance percentiles. [own: percentiles do not compose by averaging] [tools: infra-kubernetes]
- Define the objective as a fraction of good requests in a rolling window, for example 99% under 300 ms over 28 days, so the budget (1% of requests) is a number to spend. [own: example figures, tune per route]
- Measure at the caller as well as the server: queueing before the handler is invisible to server timers. [cite: paper:tail-scale]
- Burn-rate alerts: page when the budget is consumed at 14 times the sustainable rate over 1 hour, ticket at 3 times over 1 day. [own: burn-rate pair is a common planning figure, adjust to window]
- Load tests must be open loop (arrival rate fixed), otherwise slow responses slow the generator and the tail disappears. [own: coordinated omission avoidance, a judgement call of this card]
## Avoid
- Alerting on the mean or on the p99 of a one-minute window with under 100 samples. [own: unstable statistic, a judgement call of this card]
- Averaging percentiles across hosts or across time. [own: mathematically meaningless, a judgement call of this card]
- One objective for all routes: a 50 ms read and a 5 s export need separate promises. [own: heterogeneity of routes, a judgement call of this card]
## Trade-offs
A stricter percentile costs capacity: holding p99 means headroom that keeps utilisation under roughly 60 to 70% of the saturation point. [own: queueing headroom planning figure, a judgement call of this card] Looser objectives free budget for releases but let slow users go unnoticed.
Reverse the choice of percentile when traffic per route drops below the sample rule above, or when a downstream fan-out of N calls makes the user-visible tail worse than p99 (see tail-latency-and-fanout).
## Failure modes
- Dashboards show a healthy mean while users complain. Detect by comparing p99 with p50: a ratio above 10 means a tail problem.
- Budget burned silently by retries. Detect with request count per user action rising while goodput stays flat.
- Histogram buckets too coarse around the threshold. Detect when more than 30% of samples fall in the bucket holding the objective.
## Alternatives
- Cluster-level metrics and probes, built with infra-kubernetes.
- Synthetic probes from outside only, none in tree as a module; blind to real traffic mix.
- Tracing-based latency attribution, none in tree.
