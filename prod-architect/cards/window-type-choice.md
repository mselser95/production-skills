---
id: window-type-choice
cite: paper:dataflow-model
evidence: moderate
thresholds: derived
decision: which window shape (fixed, sliding, or per-activity session) a streaming aggregate uses, given the question the metric answers and its state cost
tools: broker-kafka
related: stream-checkpoints-and-event-time-policy, stream-processing-semantics
---
## When
Preconditions: The metric's question is written in one sentence (count per minute, rate over the last hour, per-visit totals), and you know the event rate, the key cardinality and the out-of-order bound in seconds. [own: the sentence picks the shape]
Scale: A sliding window of length L advancing every S puts each event in L / S windows, so 1 hour sliding every 1 minute writes each event 60 times; a fixed window writes it once. [own: overlap factor equals window length divided by slide, a simple ratio]
## Choose
- Use fixed (tumbling) windows for billing, per-interval counts and anything reported on a calendar boundary; each event lands in exactly one window and state is the smallest. [cite: paper:dataflow-model]
- Use sliding (hopping) windows only when a user-facing number must move smoothly; pick the slide as the coarsest step users tolerate and compute the multiplication L / S before committing. [own: write amplification equals the overlap factor]
- Use session windows when the unit of analysis is a burst of activity separated by quiet gaps; set the gap from the observed inter-event distribution and expect windows to merge when late events bridge two sessions. [cite: paper:dataflow-model]
- Prefer a rate computed from fixed windows plus a query-time rolling sum over materialising many overlapping windows. [own: moves the multiplication from write time to read time]
- Define the lateness bound per window kind: a session can still grow after its gap passes, so keep its state until gap plus lateness bound. [own: a late event can extend a session after its gap passes]
## Avoid
- Windows on processing time when the question is about when things happened. [own: arrival jitter and outages shift the boundaries]
- A session gap shorter than typical producer retry delays; one visit splits into several. [own: retries create gaps of the same size as the cutoff]
- Unbounded sessions with no maximum length; a bot that never pauses holds state forever. [own: state per key never closes]
## Trade-offs
Fixed windows are cheap and jumpy at the edges; sliding windows are smooth and multiply cost; sessions match behaviour and have data-dependent state and output times.

Reversal trigger: Move from sliding to fixed windows when state exceeds 50% of task memory; use session windows when over 30% of events cluster in activity bursts separated by gaps. [own: half of task memory is the state ceiling]

## Failure modes
- State grows with overlap factor beyond plan. Detect with window-state bytes per key against the L / S estimate.
- Sessions merged into a giant one. Detect with a maximum session length gauge.
- Results revised after emission. Detect with a count of retractions or updates per window.
## Alternatives
- Pre-aggregate in the broker pipeline, in broker-kafka.
- Roll up in the metrics or warehouse store at query time, in db-clickhouse.
- Micro-batch windows, see micro-batch-vs-record-streaming, run on broker-kafka.
