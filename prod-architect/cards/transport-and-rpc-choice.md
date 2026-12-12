---
id: transport-and-rpc-choice
cite: paper:quic-transport-protocol
evidence: moderate
thresholds: derived
decision: choose between HTTP request and response, a binary RPC, and asynchronous messaging for a service to service call
tools: service-go, service-node, service-python, service-rust, broker-kafka, broker-nats, broker-sqs
related: tail-latency-and-fanout, log-vs-queue-messaging, encoding-and-schema-evolution, remote-calls-are-not-local-calls, request-reply-over-broker, api-gateway-vs-service-mesh
---
## When
Preconditions: One service calls another, and you can state whether the caller needs the answer to proceed, the payload size, the call rate, and the latency budget at the 99th percentile [own: the tail percentile is the planning target]. Check it by tracing one user request and counting the hops on its critical path.
Scale: Per-call connection setup matters when calls are short and frequent, for example thousands per second per client; at low rates it is noise. [own: planning heuristic, depends on round trip time] Numeric bar: over 1000 calls per second per client. [own: a thousand calls a second makes per-call setup measurable]
## Choose
- Use plain request and response over HTTP for public and cross-team interfaces: easy to inspect, cache and debug. [own: tooling and debuggability dominate at modest rates] [tools: service-go, service-node]
- Use a binary RPC with a typed schema for internal high-volume paths, where encoding cost and schema checking matter more than readability. [own: typed contracts catch breaks at build time] [tools: service-go, service-rust]
- Use messaging when the caller does not need the answer to proceed, or the callee may be down or slow; it decouples availability and absorbs bursts. [own: asynchrony removes the callee from the critical path] [tools: broker-sqs, broker-nats, broker-kafka]
- Reuse connections and multiplex many calls on one, since each new connection pays handshake round trips before any data. [cite: paper:quic-transport-protocol]
- Know where head-of-line blocking lives: on one ordered byte stream a lost packet delays every request behind it, and a newer transport with independent streams removes that coupling. [cite: paper:quic-transport-protocol]
- Put a deadline on every call and propagate the remaining budget downstream, cancelling work whose caller has gone. [own: unbounded calls hold resources after the answer is useless]
- Send retries or hedged requests only when the call is idempotent, with a budget, to cut tail latency without doubling load. [cite: paper:tail-scale]
- Place reliability checks at the endpoints, since a lower layer cannot guarantee the end result. [cite: paper:end-end-arguments-system]
```json
{
  "retryThrottling": {"maxTokens": 10, "tokenRatio": 0.1},
  "methodConfig": [{
    "name": [{"service": "orders.v1.Orders", "method": "GetOrder"}],
    "timeout": "0.8s",
    "retryPolicy": {
      "maxAttempts": 3,
      "initialBackoff": "0.1s",
      "maxBackoff": "1s",
      "backoffMultiplier": 2,
      "retryableStatusCodes": ["UNAVAILABLE"]
    }
  }]
}
```
## Avoid
- A new connection per call. [cite: paper:quic-transport-protocol]
- Synchronous chains of many services on one user path, since latency and failure probabilities compound; and wide fan-out, where the slowest of many calls sets the response time (see tail-latency-and-fanout). [own: compounding is arithmetic; fan-out tail amplification is the cited topic of the tail paper]
- Retries at every layer, which multiply load during an outage. [own: retry amplification grows with depth]
- Adopting a new transport for its own sake when the measured delay is in the application. [own: protocol change helps only transport-bound paths]
## Trade-offs
HTTP is the most inspectable and the least efficient; binary RPC cuts size and adds schema tooling and harder ad hoc debugging; messaging gives decoupling and loses the immediate answer. A newer transport helps lossy or mobile networks most, and little inside a data center.
Reverse to synchronous calls when the asynchronous path forces polling for the answer on a user-facing flow. [own: polling recreates the coupling]

Reversal trigger: Move from HTTP to binary RPC when per-call overhead exceeds 10% of latency at over 1000 calls per second per client; use messaging when the caller can wait more than 1 s. [own: a tenth of latency in framing is worth a binary format]

## Failure modes
- Connection storms after a restart. Detect with new connections per second and handshake latency.
- Deadline not propagated, so work continues for abandoned calls. Detect with server work completed after the client cancelled.
- Retry amplification. Detect with the ratio of requests to first attempts.
- Slow consumer on a queue. Detect with oldest message age.
## Alternatives
- Request and response, built with service-node: wins for public and simple interfaces.
- Typed binary RPC, built with service-go: wins for internal high-volume calls.
- Queue messaging, built with broker-sqs: wins for work that needs no immediate answer.
- Pub-sub fan-out, built with broker-nats: wins for low-latency notifications.
