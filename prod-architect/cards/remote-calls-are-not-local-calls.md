---
id: remote-calls-are-not-local-calls
cite: paper:note-on-distributed-computing
evidence: strong
thresholds: derived
decision: whether an interface that may cross a process or network boundary is designed as if it were a local call, or exposes latency, partial failure and separate memory in its signature
tools: service-go, service-rust, service-python, service-node, resilience-patterns
related: transport-and-rpc-choice, modular-monolith-runtime-split, idempotency-and-retries, request-reply-over-broker
---
## When
Preconditions: An interface is called across processes today, or might be after a planned split, and you can name for each call its timeout, its retry rule and whether a second execution is harmless. [own: unnamed retry rules mean the caller guesses]
Scale: A local call costs well under 1 microsecond and a same-zone network call roughly 0.5 ms, so a loop of 100 calls moves from negligible to about 50 ms once remote. [own: 100 x 0.5 ms is 50 ms]
## Choose
- Design remote interfaces knowing that latency, separate address spaces, partial failure and concurrency differ in kind from a local call, and that hiding them behind a uniform object model does not make them go away. [cite: paper:note-on-distributed-computing]
- Make the possibility of an unknown outcome explicit: every remote call returns success, a definite failure, or an indeterminate result the caller must resolve. [cite: paper:note-on-distributed-computing] [own: the third outcome is where retries double effects]
- Do not hand out pointers or references into one address space as if they were valid in another; a local address means nothing to a remote process. [cite: paper:note-on-distributed-computing]
- Send data by value in coarse messages, one per user action, rather than references to remote objects. [own: each remote dereference costs a full round trip]
- Put a deadline on every remote call and propagate it to downstream calls, so a caller never waits on a peer that has already given up; resilience-patterns ships this (resilience/docs/deadline.md). [own: an expired caller wastes the callee's work] [tools: resilience-patterns]
- Make writes idempotent with a request key so the indeterminate outcome can be resolved by retrying. [own: a key turns maybe-twice into exactly one effect] [tools: service-go]
- Keep calls inside one process as plain function calls until a measured reason to split appears; the boundary is cheap to keep honest and costly to cross. [own: in-process calls cannot partially fail]
## Avoid
- Frameworks that make a remote call look identical to a local method call, so partial failure never appears in the interface. [cite: paper:note-on-distributed-computing]
- Remote signatures with no deadline, error type or retry policy. [own: callers then improvise each policy separately]
- Chatty interfaces that issue one call per field or per row; batch them into one request per user action. [own: round trips dominate latency once remote]
- Assuming the callee's state is unchanged after a timeout; it may have completed, failed, or still be running. [own: a timeout reports the caller's patience only]
## Trade-offs
Explicit remote interfaces are more verbose and force callers to handle three outcomes, but they keep failure handling where the decision belongs. Transparent remoting is convenient until the first partial failure, when every caller discovers it lacked a policy. Reverse toward fine-grained calls only inside one process; reverse toward coarse explicit messages the moment a call crosses a machine.

Reversal trigger: Collapse a remote interface into a local call when two services have over 50 calls per request path; batch when per-call cost exceeds 5 ms. [own: 50 calls at 1 ms each cost the whole latency budget]

## Failure modes
- Retry after an indeterminate result duplicates a side effect. Detect with duplicate request-key hits on the callee and a reconciliation count of double effects.
- N+1 remote calls per request after a module is split out. Detect with calls-per-request histogram per route from tracing.
- Missing deadline lets threads pile up behind a slow peer. Detect with in-flight request count per dependency and requests without a deadline header.
## Alternatives
- Typed RPC with explicit deadlines and status codes, built with service-go or service-rust: wins for synchronous calls between services.
- Asynchronous message with idempotent consumer, built with service-python or service-node over a broker: wins when the caller need not wait.
- Distributed object system with transparent references: none in tree; rarely wins.
