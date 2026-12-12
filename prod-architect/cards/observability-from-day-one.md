---
id: observability-from-day-one
cite: paper:dapper-large-scale-distributed
evidence: moderate
thresholds: derived
decision: what to instrument at birth: traces across calls, bounded-cardinality metrics, a time-series store and sampling
tools: infra-kubernetes
related: tail-latency-and-fanout, oltp-vs-analytics-store, incident-class-triage-and-prevention, latency-percentiles-and-slo-budgets, maintainability-requirements-as-checks, metrics-store-availability-over-consistency, time-series-storage, gray-failure-and-differential-observability, operations-friendly-service-design, metrics-cardinality-budget, slo-error-budget-alerting, trace-sampling-and-context-propagation
---
## When
Preconditions: A service makes a call to another process or store [own: any remote call needs a trace], and nobody can yet answer where a slow request spent its time. Checkable state: share of requests with a trace id, and number of distinct label values per metric.
Scale: Plan for at most 10000 active series per service [own: planning figure to keep a store affordable] and a trace sample rate that yields at least 1 stored trace per second per service [own: planning figure tuned per workload].
## Choose
- Create a trace id at the edge and propagate it through every call, queue message and log line from the first release. [cite: paper:dapper-large-scale-distributed] [tools: infra-kubernetes]
- Default: record every trace at the source (parent-based always-on) and decide at the collector with tail sampling, keeping errors, slow traces and a small baseline. [own: tail sampling only sees traces that survived head sampling] [tools: infra-kubernetes]
- Only when the collector cannot hold the volume, sample at the source at a low uniform rate, as Dapper does; this drops most error traces before they can be kept. [cite: paper:dapper-large-scale-distributed]
- Emit counters, gauges and latency histograms with labels from small closed sets such as route, status class and region; never put user ids or free text in a label. [own: label cardinality multiplies stored series]
- Run monitoring so it does not depend on the stack it monitors, since it must work during that stack's outage. [cite: paper:monarch]
- Test the error handlers, and flag empty, to-do or overly broad catch blocks in review or lint, since most catastrophic failures follow from poor handling of non-fatal errors. [cite: paper:simple-testing-can-prevent]
```sh
# head-only variant: parentbased_traceidratio with OTEL_TRACES_SAMPLER_ARG=0.01
export OTEL_TRACES_SAMPLER=parentbased_always_on
```
- Instrument once into a small common event vocabulary and derive the views (per-endpoint latency, critical path, per-feature breakdown) by processing the stored traces, instead of building each view into the instrumentation; compute a few aggregates at emit time only when keeping the traces is too costly. [cite: paper:canopy-performance-tracing]
```yaml
processors:
  tail_sampling:
    decision_wait: 10s
    policies:
      - {name: errors, type: status_code, status_code: {status_codes: [ERROR]}}
      - {name: slow, type: latency, latency: {threshold_ms: 500}}
      - {name: baseline, type: probabilistic, probabilistic: {sampling_percentage: 1}}
```
## Avoid
- Retrofitting tracing after an incident, when propagation must touch every hop. [own: late propagation needs changes in every caller]
- Unbounded label values in metrics. [own: this is the usual cause of store cost blowups]
- Logging full payloads at high rate, which adds cost and leaks personal data. [own: logs are retained and widely readable]
## Trade-offs
Full tracing gives exact causal chains and costs storage and CPU; sampling cuts cost and can miss a rare slow case, which tail-based keeping reduces. Metrics are cheap and aggregate well but say nothing of an individual request. Hosted stores trade money for no operations work.
Reverse the full-trace plan when sampling at the source already costs too much, and rely on metrics plus error-only traces.

Reversal trigger: Start high-volume services at about 1 in 1024 source sampling and never go above 1 in 16, where Dapper measured a 2.12% latency cost against 16.3% at full tracing [cite: paper:dapper-large-scale-distributed §4.3]; raise the 1% baseline when the debug rate of unsampled failures exceeds 1 per week; lower it when trace storage passes 5% of infra cost. [own: one unexplained failure a week signals under-sampling, and a twentieth of infra spend is assumed the most tracing may take before cheaper signals win]

## Failure modes
- The monitoring store itself overloads from cardinality. Detect it with active series count per service and an alert at 80 percent [own: planning figure tuned per workload] of the budget.
- Broken context propagation leaves traces cut into pieces. Detect it with the share of spans with no parent that are not edge spans.
- Swallowed errors hide a failing dependency. Detect it with a lint finding count of empty catch blocks, and an error-handler counter that rises while request errors stay flat.
## Alternatives
- Cluster-level collectors and a metrics stack run on infra-kubernetes: wins when workloads already run on the cluster.
- Metrics inside the service process, built with service-go: wins for the instrumentation hooks themselves.
- Hosted tracing and metrics backend: none in tree; choose it when the team cannot run a time-series store.
