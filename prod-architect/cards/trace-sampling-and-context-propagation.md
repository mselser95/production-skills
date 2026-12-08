---
id: trace-sampling-and-context-propagation
cite: paper:dapper-large-scale-distributed
evidence: strong
thresholds: derived
decision: what share of requests is traced, where the sampling decision is made, and how trace context crosses every thread, queue and service boundary
tools: service-go
related: observability-from-day-one, tail-latency-and-fanout, metrics-cardinality-budget, gray-failure-and-differential-observability
---
## When
Preconditions: A request crosses several services or queues, a latency or error question needs the path of one request, and a trace store has a fixed ingest and storage budget. [own: storage per trace times request rate must fit the budget]
Scale: More than 1000 requests per second per service, where tracing every request is costly. [own: assuming a few kilobytes per trace at that rate is gigabytes per hour]
## Choose
- Make the sampling decision once at the entry point and propagate it with the context, so a trace is whole or absent, never partial. [cite: paper:dapper-large-scale-distributed]
- Start with a low fixed sampling rate for high-volume paths and a higher one for rare paths, and adjust it from the traffic rate. [cite: paper:dapper-large-scale-distributed]
- Instrument the shared libraries (HTTP client and server, RPC, queue producer and consumer, thread pool) once, so application code carries context without per-call edits. [cite: paper:dapper-large-scale-distributed]
- Always keep traces of failed or slow requests by deciding after completion (tail-based) in a collector, accepting the buffering cost. [own: head sampling cannot know a request will be slow]
- Pass context through message queues as a header or field, and link, not parent, a batch consumer's span to each producer. [own: one consumer span serves many producers]
- Let each question have its own sampling policy set at the entry point, so a rare path can be traced fully without raising the rate of the high-volume path, and record on each kept trace which policy chose it so counts can be re-weighted afterwards. [cite: paper:canopy-performance-tracing]
## Avoid
- Starting a new trace in each service. [own: the path of a request then cannot be joined]
- Putting personal data or full payloads into span attributes. [own: trace stores usually have longer retention and wider access than the source]
## Trade-offs
A low rate keeps overhead and cost small and can miss rare behaviour; tail-based sampling catches it and needs collector memory and a complete-trace wait window. Reverse to a higher rate for a path during an investigation.
## Failure modes
- Broken traces from a hop that drops context. Detect with the share of traces whose root spans have no children and spans with unknown parents.
- Tracing overhead visible in latency. Detect with latency compared with tracing disabled on a canary.
## Alternatives
- OpenTelemetry-style instrumentation in service-go with a collector; see observability-from-day-one.
- none in tree for a hosted trace backend.
