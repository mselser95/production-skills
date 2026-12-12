---
id: staged-event-driven-concurrency
cite: paper:seda
evidence: moderate
thresholds: derived
decision: how a server structures its concurrency (one thread per request, a single event loop, or stages joined by bounded queues) so it degrades gracefully instead of collapsing under overload
tools: service-go, service-rust, service-node
related: backpressure-and-overload, queue-delay-target-and-drop-policy, actor-isolation-and-supervision
---
## When
Preconditions: Requests pass through phases with different costs or dependencies (parse, cache lookup, disk or remote call, render), and you can measure queue length and service time per phase. [own: stages need per-phase numbers to tune]
Scale: Consider explicit stages when concurrent requests exceed about 1,000 per process or one phase is 10x slower than the others; below that, a bounded worker pool per process is enough. [own: a 10x cost gap starves fast phases]
## Choose
- Split request handling into stages, each with its own incoming queue and its own small pool of workers, so a slow phase backs up its own queue instead of every thread in the process. [cite: paper:seda]
- Put admission control at each stage's queue: reject or degrade when the queue is full, and let the rejection travel back to the client early. [cite: paper:seda]
- Tune each stage with a feedback controller that adjusts its pool size or batch size from observed queue length and throughput, instead of one global thread count. [cite: paper:seda]
- Isolate blocking work (disk, legacy client libraries) in its own stage, so the rest of the pipeline stays non-blocking. [own: one blocking call in an event loop stalls every request]
- In runtimes with cheap lightweight threads, keep the code sequential per request and enforce the stage idea with bounded semaphores per dependency instead of queues and callbacks. [own: the bound gives the isolation, not the queue] [tools: service-go]
- Measure latency per stage, not only end to end, so overload shows where it starts. [own: the first full queue names the bottleneck]
## Avoid
- An unbounded thread or task per request; under overload it trades throughput for memory and context switches until the process stalls. [cite: paper:seda]
- A single event loop for work that includes CPU-heavy steps; one slow handler delays every other connection. [own: one loop means one shared timeline] [tools: service-node]
- Many tiny stages with queue hops between them; each hop adds latency and a place to lose work on crash. [own: queue hops add copy and scheduling cost]
## Trade-offs
Stages give per-phase isolation, visible queues and a natural place to shed load, at the cost of more moving parts, per-stage tuning and extra latency per hop. One thread per request is the simplest code and fine while load stays bounded. Reverse toward stages when overload in one dependency repeatedly takes the whole process down; reverse back when a lightweight-thread runtime plus per-dependency bounds gives the same isolation with sequential code.

Reversal trigger: Add a stage queue bound when any stage queue exceeds 1000 items or wait exceeds 2 times service time; use one event loop below 10000 connections. [own: 1000 items per stage queue is about a second of work at 1 kHz]

## Failure modes
- A stage queue grows without bound because its controller cannot keep up. Detect with queue length and oldest-item age per stage.
- Admission control rejects at the wrong stage, dropping work that already consumed expensive earlier phases. Detect with work discarded per stage weighted by cost already spent.
- Thread pool controller oscillates. Detect with pool size changes per minute per stage.
## Alternatives
- Bounded worker pool with per-dependency semaphores, built with service-go or service-rust: wins for most services.
- Single event loop with offloaded CPU work, built with service-node: wins for I/O-bound gateways.
- Explicit staged pipeline over an in-process queue library: none in tree.
