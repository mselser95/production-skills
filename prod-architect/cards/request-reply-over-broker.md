---
id: request-reply-over-broker
cite: paper:note-on-distributed-computing
evidence: moderate
thresholds: derived
decision: whether a caller that needs an answer sends a request through a broker and waits on a reply destination, or calls the service directly
tools: broker-nats
related: transport-and-rpc-choice, remote-calls-are-not-local-calls, idempotency-and-retries, tail-latency-and-fanout
---
## When
Preconditions: A caller needs a result from another service, the answer is wanted within a stated time (under 5 s) or can be delivered later, and a broker already links the two services. [own: no broker in the path means no reason to add one]
Scale: A caller whose latency budget is under 50 ms favours a direct call; two extra broker hops of 2 to 5 ms each take 8% to 20% of it. [own: assuming 2 hops at 2 to 5 ms, 4 to 10 ms of 50 ms]
## Choose
- Default to a direct call when the caller blocks on one answer from one known service; a broker adds a hop and a second place to fail. [own: two hops plus a reply path double the failure surface]
- Use broker request-reply when the responder is any member of a pool the caller should not address, or when the same request fans out to several responders. [own: subject-based discovery replaces service discovery] [tools: broker-nats]
- Carry a correlation id and a reply address in each request, give each caller instance one long-lived reply destination rather than one per request, and match replies in a bounded pending table. [own: per-request destinations cost a create and delete each time]
- Set a timeout on every wait, since a remote wait can fail partway in ways a local call cannot. [cite: paper:note-on-distributed-computing]
- Treat expiry as an unknown outcome and retry only with the same idempotency key. [own: the first attempt may have landed before the timeout]
- When the answer can come minutes later, return an accepted status with a handle and deliver the result as an event or by poll, rather than parking a caller on a reply queue. [own: a reply queue holds a caller slot for the whole wait]
- Have the responder drop requests whose deadline has already passed, using a deadline carried in the message. [own: a late answer to a departed caller is wasted work]
## Avoid
- A durable queue for a reply whose value expires in seconds; a restart then delivers stale answers. [own: persistence is wrong for answers with a short useful life]
- Hiding the remote nature behind a method that looks local while the broker silently retries. [cite: paper:note-on-distributed-computing]
- An unbounded pending table keyed by correlation id. [own: lost replies leak entries forever]
## Trade-offs
Broker request-reply decouples caller from responder placement and gives built-in load spread across a pool, at the price of an added hop, a second timeout to tune and weaker error detail than a direct status code. A direct call is faster and simpler and ties caller to responder's address and availability.

Reversal trigger: Call directly when replies must return in under 100 ms at p99 or over 80% of requests need an answer. [own: 100 ms p99 is under a broker hop's typical cost]

## Failure modes
- Replies lost or late, pending table filling. Detect with pending-table size and the ratio of timeouts to requests.
- Responder pool drained but requests still accepted by the broker. Detect with request age at the responder against the caller timeout.
- Duplicate effects from a retry after timeout. Detect with idempotency-key hit rate at the responder.
## Alternatives
- Request-reply on subjects with a per-instance inbox, available in broker-nats.
- Direct HTTP or RPC with deadlines, see transport-and-rpc-choice; none in tree.
- Asynchronous command plus event, built on broker-kafka or broker-sqs when the answer may arrive later.
