---
id: metrics-cardinality-budget
cite: paper:monarch
evidence: moderate
thresholds: derived
decision: which labels a metric may carry, and how the number of distinct series is budgeted and enforced before the metrics store runs out of memory or money
tools: infra-kubernetes
related: observability-from-day-one, metrics-store-availability-over-consistency, time-series-storage, per-tenant-capacity-and-admission, trace-sampling-and-context-propagation
---
## When
Preconditions: Services emit metrics with labels, a store keeps one series per distinct label combination, and the store's memory, query cost or bill grows with series count. [own: each new label value multiplies series]
Scale: More than 100000 active series per service, or any label whose values are unbounded (user id, request id, URL path with ids). [own: planning limit; one series costs memory per sample stream]
## Choose
- Multiply the label value counts per metric to get its worst-case series and set a per-service series budget; reject the design review when a metric exceeds it. [own: worst case is the product of label cardinalities]
- Allow only labels with a small fixed set of values (route template, status class, region); put user or request identity in logs and traces instead. [own: bounded label values keep the product bounded]
- Aggregate at write time or in the collector for dimensions queries never use, so the store receives fewer series. [cite: paper:monarch]
- Enforce the budget in the collector with a per-job series limit that drops or fails the scrape loudly, not silently. [own: silent drops hide the regression that caused them]
- Use histograms with fixed buckets for latency instead of one series per percentile per label set. [own: buckets aggregate across instances, percentiles do not]
- Take high-cardinality breakdowns (build version, customer cohort, feature flag) from sampled traces by extracting them as features of the stored trace and aggregating there, so the metrics store keeps only the bounded labels. [cite: paper:canopy-performance-tracing]
## Avoid
- Labels built from free text, error messages, or ids. [own: each distinct value creates a series that never receives samples again]
- Recording every route variant including path parameters. [own: ids in paths make the label unbounded]
## Trade-offs
A tight budget keeps queries fast and bills predictable, and removes drill-down by high-cardinality fields. Reverse to a trace or log store for the drill-down need, not to a bigger metrics store.
```promql
topk(10, count by (__name__) ({__name__=~".+"}))
```

Reversal trigger: Remove or cap a label when a metric holds over 10000 series or one label has over 100 distinct values; raise the budget only with a memory number. [own: 10000 series per metric is a common memory ceiling]

## Failure modes
- Series count growth after a deploy. Detect with active series per job and its rate of change, alerting on a step increase.
- Query timeouts on wide selects. Detect with query duration percentiles and rejected-query counts.
## Alternatives
- Kubernetes-hosted metrics with relabelling limits, built with infra-kubernetes.
- none in tree for a managed metrics store.
