---
id: end-to-end-and-layering
cite: paper:end-end-arguments-system
evidence: strong
thresholds: derived
decision: place a guarantee such as retry, integrity check, dedup or authorization at the endpoints, and keep lower layers as optimizations
tools: service-cpp, service-dotnet, service-elixir, service-go, service-java, service-kotlin, service-node, service-php, service-python, service-ruby, service-rust, service-scala
related: tail-latency-and-fanout, monolith-first-module-boundaries, authorization-model-choice, infrastructure-as-code-boundaries, service-runtime-choice, api-gateway-vs-service-mesh
---
## When
Preconditions: A request crosses at least 2 hops [own: two hops is where lower layers lose sight] (client, gateway, queue, service, store) and a correctness property must hold for the whole path. Check which hop can actually observe success: only the endpoints know whether the operation did what the user meant.
Scale: n/a for throughput; it applies at any scale, and matters most above 3 hops [own: planning figure, each hop adds a failure that lower layers cannot see].
## Choose
- Implement the correctness guarantee at the endpoints: an integrity check over the whole payload, an acknowledgement meaning the application finished, and receiver-side dedup. [cite: paper:end-end-arguments-system] [tools: service-go, service-python]
- Treat guarantees in the middle layers, such as link retries and transport checksums, as performance optimizations that reduce how often the endpoint check fires. [cite: paper:end-end-arguments-system]
- Keep each interface simple, with one clear contract and a fast common path, and give hints that the caller must verify instead of facts it must trust. [cite: paper:hints-computer-system-design]
- Authorize at the resource, by default deny and by least privilege, instead of trusting that an upstream layer already checked. [cite: paper:protection-information-computer-systems] [tools: service-node, service-rust]
- Make every retried operation safe to run twice, with a client-generated id stored by the endpoint in the same transaction that commits the effect. [own: at-least-once delivery needs atomic idempotency records] [tools: service-go]
```sql
CREATE TABLE processed_request (
  idempotency_key text PRIMARY KEY,
  result jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
-- in the effect's transaction; no row means duplicate, skip
INSERT INTO processed_request (idempotency_key, result)
VALUES ($1, '{}')
ON CONFLICT (idempotency_key) DO NOTHING
RETURNING idempotency_key;
```
## Avoid
- Relying on a broker or transport delivery guarantee as proof the business operation happened. [cite: paper:end-end-arguments-system]
- Hiding the power of the underlying layer behind a thin, slow wrapper, which pushes callers to work around it. [cite: paper:hints-computer-system-design]
- A wide interface that exposes internals, which couples callers to implementation. [cite: paper:decomposing-systems-into-modules]
- Security checks only at the edge gateway with open trust inside. [cite: paper:protection-information-computer-systems]
## Trade-offs
Endpoint checks cost duplicated logic in every client and a stored dedup record per operation. Lower-layer help can still be worth it when it cuts retries sharply, for example a lossy link, but it never replaces the endpoint rule. Cheap hints trade occasional wasted work for speed; this only works when a wrong hint is detected and harmless.
Reverse when the path is one process and one store, where a local transaction already is the endpoint.

Reversal trigger: Keep a lower-layer guarantee as an optimization only when it cuts retries by more than 10 times at the endpoint; otherwise remove it and rely on the end check. [own: a tenfold retry reduction justifies a lower-layer feature's complexity]

## Failure modes
- Duplicate side effects after a retry, such as a double charge. Detect them with a count of operations sharing one idempotency key whose effects exceed one.
- A hint goes stale and is trusted. Detect it with the rate of hint verification failures; a rising rate means the cache or route table lags.
- A confused-deputy call passes an inner service that never checks. Detect it with audit logs showing calls whose caller identity was never evaluated at the resource.
## Alternatives
- Endpoint-owned idempotency inside the service, built with service-go, service-python, service-node, service-php, service-ruby, service-rust, service-java, service-kotlin, service-elixir, service-scala, service-cpp or service-dotnet: wins whenever the effect is not purely reads, since the endpoint sees the key and the write in one place.
- Broker-level dedup, built with broker-sqs: wins only as a cost saver in front of an idempotent consumer, never alone.
- Exactly-once claims from a streaming layer, built with broker-kafka: win inside one pipeline whose sink is also transactional.
