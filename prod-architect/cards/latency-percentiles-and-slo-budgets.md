---
id: latency-percentiles-and-slo-budgets
cite: ddia2:ch02
edition: 2e
evidence: moderate
thresholds: derived
decision: which latency number a service puts in its promise and its alerts, where that number is measured, and when to change it
tools: db-postgres
related: tail-latency-and-fanout, rate-limiting-and-admission-control, observability-from-day-one, backpressure-and-overload, maintainability-requirements-as-checks, queue-delay-target-and-drop-policy, slo-error-budget-alerting, queueing-utilisation-and-littles-law
---
## When
Preconditions: Each user-facing route has a written promise (percentile, threshold, window), a latency histogram, and a measurement point whose clock starts before any queue. [own: an alert is computed from exactly these three artifacts]
Scale: A percentile q needs about 1/(1-q) samples per window before one sample lies above it; for a stable estimate use 10 times that. So p99 needs 1000 samples per window and p99.9 needs 10000. [own: order-statistics arithmetic, the factor 10 is a stability margin]
## Choose
- Choose the statistic from traffic: with N requests per window use the highest percentile q for which N is at least 10 / (1-q); below that, alert on a lower percentile or a longer window. [own: derived from the sample rule in the Scale line]
- Choose the measurement point by comparing two numbers: p99 at the caller minus p99 at the server is the queueing and network share; if it exceeds your threshold margin, the server-side number alone would pass while users fail. [cite: paper:tail-scale]
- Choose the aggregation: sum fixed-bucket histograms across instances and compute the percentile from the sum; place bucket edges so the objective's threshold sits on an edge. [own: a percentile of a union is not a function of the parts' percentiles]
- Choose the objective form: a fraction of good requests, such as 99% under 300 ms over 28 days, makes the budget (1%) a countable quantity. [own: the budget equals one minus the objective]
- Choose alert pairs by the budget fraction they spend: burn rate b over window w spends b x w / (30 days) of a 30-day budget, so 14.4 over 1 hour spends 2% and 6 over 6 hours spends 5%; page on both, with the long window as a guard against flapping. [own: arithmetic, 720 hours in 30 days]
- Choose the load-test shape by one question: does the real arrival rate depend on response time? If not, drive an open arrival rate; a closed loop slows its own arrivals and under-reports the tail. [own: feedback in the generator hides queueing delay]
- Use the database's per-statement statistics to find which statements dominate total time: they keep aggregates (calls, total, mean, min, max, standard deviation) and no percentiles, and cannot attribute time to one request. Percentiles and per-request splits come from histograms and traces at the service. [own: aggregates cannot be turned into a percentile or tied to a single request] [tools: db-postgres]
- State an objective as a share of events meeting a threshold over a window, and prefer percentiles of the distribution to averages, which hide the slow tail. [cite: paper:site-reliability-engineering]
## Avoid
- Alerting on a percentile whose window holds fewer samples than the Choose rule allows. [own: the estimate is noise below that count]
- Averaging percentiles across hosts or windows. [own: shown wrong by two hosts with different traffic]
- One objective for every route: a 50 ms read and a multi-second export have different achievable tails. [own: the distributions differ in shape and scale]
## Trade-offs
A stricter percentile costs capacity: mean waiting time in a single-server queue with random arrivals and exponential service grows like utilisation / (1 - utilisation) times the service time (higher service-time variance makes it worse, several servers move the knee higher), so find the utilisation at which your p99 doubles in a load test and stay below it. A looser objective frees budget for releases but lets the slowest 1 in 100 users go unseen.
Reverse the percentile when route traffic drops below the sample rule, or when a request fans out to N backends: the chance of avoiding every backend's slowest fraction p is (1-p)^N, so with N = 30 and p = 2% it is 0.98^30, about 0.55, and about 45% of requests meet at least one slow call (see tail-latency-and-fanout).

Reversal trigger: Move the SLO from p99 to p99.9 when fewer than 1000 requests per window make p99 noisy, or change the target when the budget burns out in under 30% of the window twice. [own: 1000 requests per window gives about 10 samples above p99]

## Failure modes
- Healthy mean, unhappy users. Detect with the p99 / p50 ratio against its own baseline times 3.
- Budget burned silently by retries. Detect with requests per user action rising while goodput stays flat.
- Histogram edges too coarse near the threshold. Detect when a large share of samples sits in the single bucket holding the objective.
## Alternatives
- Database-side latency from per-statement statistics, built with db-postgres.
- Synthetic probes from outside only, none in tree; blind to real traffic mix.
- Tracing-based latency attribution, none in tree.
