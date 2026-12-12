---
id: webhook-delivery-to-third-parties
cite: paper:idempotence-not-medical-condition
evidence: moderate
thresholds: derived
decision: how events are delivered over HTTP to receivers you do not run: guarantee, retry schedule, signing, ordering, per-receiver isolation, and when a receiver is disabled
tools: db-postgres, broker-sqs
related: idempotency-and-retries, outbox-relay-delivery-contract, retry-layering-and-schedule-across-call-chain, delayed-and-scheduled-delivery, rate-limiting-and-admission-control, circuit-breaker-and-bulkhead-isolation, dead-letter-and-poison-message-policy
---
## When
Preconditions: Receivers are run by others, answer over HTTP with their own availability, and you know the event rate, the largest acceptable delay, whether receivers can dedupe on an event id, and whether order matters to them. [own: the guarantee you can state depends on what the receiver can dedupe]
Scale: Planning figures: 1000 events per second, a 10 s response timeout and one receiver that hangs hold 1000 x 10 = 10000 connections unless that receiver is capped. [own: 1000 x 10 = 10000, the in-flight product]
## Choose
- Promise at-least-once with a stable event id, never exactly-once, and tell receivers to dedupe on the id; a response lost after the receiver acted makes a repeat unavoidable. [cite: paper:idempotence-not-medical-condition]
- Record the event in the same transaction as the state change and deliver from that record, so a crash cannot lose it and a dual write cannot diverge. [own: see outbox-relay-delivery-contract for what the shipped relay promises] [tools: db-postgres]
- Retry with growing gaps and a ceiling on total time: 1, 5, 30 minutes, 2, 6, 12 and 24 hours is about 45 hours across 7 retries, then park the event and stop. [own: 1 + 5 + 30 + 120 + 360 + 720 + 1440 = 2676 minutes]
- Isolate receivers: one queue and one concurrency cap per receiver, so a slow one holds only its own share, accepting that separate queues wait longer than one pooled queue at the same total utilisation. [cite: paper:release-it-stability-patterns]
- Size each receiver's cap from its rate x response time, and pool the delivery workers across healthy receivers behind those caps. [cite: paper:kleinrock-queueing-systems]
- Sign every request with a keyed hash over the timestamp and body, send the timestamp, and let receivers reject a timestamp older than 5 minutes. [own: a bounded window limits replay of a captured request]
- Treat a 2xx as delivered, 408, 429, 5xx and a connection timeout as retryable honouring a retry-after header, a 410 as the receiver's statement that it is gone (disable it and stop), and any other 4xx as a permanent refusal to park. [own: permanent refusals repeated forever only add load]
- Disable a receiver after a stated period of continuous failure (for example 3 days) and notify its owner, keeping the events for replay. [own: planning figure to replace with the contract you offer]
## Avoid
- Promising order across events; retries and parallel workers reorder them, so give each event a sequence per entity and let receivers ignore older ones. [own: delivery order is lost the moment two attempts overlap]
- Following redirects or resolving private addresses for receiver URLs without a check, which turns the sender into a request forger toward your own network. [own: the sender runs inside the trust boundary]
- Sharing the retry queue with first attempts, which lets a failing receiver delay healthy ones. [own: retries are a different priority class]
## Trade-offs
Per-receiver queues cost state and operations and keep failures local. A long retry schedule helps receivers that are down for hours and delays the verdict that a receiver is gone. Reverse to a shorter schedule and earlier disabling when parked-event volume costs more than the occasional late receiver.

Reversal trigger: Disable a receiver after 3 days of consecutive failures and cap retries at about 10 attempts with exponential delay; add a per-receiver queue when one receiver exceeds 20% of delivery volume. [own: three days matches weekend receiver outages]

## Failure modes
- A receiver slows and its connections pile up: detect with in-flight deliveries per receiver and alert at its cap.
- Events lost between commit and send: detect by reconciling committed event rows against delivery attempts and alarming on any unsent row older than the first retry gap.
- A signing secret leaks or rotates badly: detect with signature-failure counts per receiver and support two secrets during rotation.
## Alternatives
- Transactional outbox with a relay and an HTTP sink, built with db-postgres (the outbox overlay ships file and test sinks only, so an HTTP sink with per-receiver caps is yours to write): wins when the event must commit with the state.
- Managed queue per receiver with a redrive policy, built with broker-sqs: wins for retry and parking without writing a scheduler; the module's redrive and encryption settings are checked statically, and only a real account proves them.
- Subscription through a broker the receiver reads, built with broker-kafka, see log-vs-queue-messaging: wins when the receiver can pull; webhooks win when it cannot be asked to hold credentials for your broker.
