---
id: load-balancing-strategy
cite: paper:maglev
evidence: moderate
thresholds: derived
decision: which layer balances traffic, by connection or by request, and which backend-choice algorithm and health logic it uses
tools: infra-kubernetes
related: tail-latency-and-fanout, backpressure-and-overload, partitioning-and-rebalancing, hot-key-and-skew-mitigation, sampled-load-choice-and-stale-signal, sharded-secondary-indexes-and-routing, gray-failure-and-differential-observability, two-level-vs-distributed-scheduling
---
## When
Preconditions: More than one backend serves the same traffic, and you know whether clients hold long-lived connections (gRPC, HTTP/2, WebSocket), whether any backend keeps per-key state worth keeping warm, and how long a new instance needs before it serves at full speed (warm-up seconds). [own: these three facts decide the layer and the algorithm]
Scale: Below a few hundred requests per second per backend, the default of the platform balancer is enough; the choices here matter once the busiest backend takes more than twice the median backend's request rate, or when connections last longer than a deploy. [own: planning condition, not a count from a source] Numeric bar: a busiest backend at over 1.5 times the mean. [own: one and a half times the mean is where queueing becomes visible]
## Choose
- Balance at L4 (per connection or packet flow) when the service is a plain TCP or UDP service, or when you only need to spread connections to a fleet of L7 proxies; keep that tier stateless apart from a connection table. [cite: paper:maglev]
- Balance at L7 (per request) whenever clients reuse one connection for many requests, which is every HTTP/2 or gRPC client; a per-connection balancer pins all of that client's requests to one backend. [own: connection multiplexing defeats connection-level spreading] [tools: infra-kubernetes]
- Use consistent hashing only where the backend choice must be sticky (a warm per-key cache, a session) or where backend churn must move little traffic; hash a stable key, and keep a small flow table so existing connections survive a backend change. [cite: paper:maglev]
- For stateless backends pick two backends at random and send the request to the less loaded of the two, rather than strict round robin or a global least-loaded scan. [cite: paper:power-two-choices-randomized-load]
- Feed that load comparison with a cheap local signal (in-flight requests counted by this balancer), not a periodically polled remote number that is stale by the time it is used. [own: stale load data makes every balancer choose the same backend at once]
- Remove a backend that is slow, not only one that is dead: probation on observed latency, then re-admit it, and cap retries on another backend with a hedge delay. [cite: paper:tail-scale]
- Ramp a fresh backend up gradually (weight or share rising over its warm-up time) and gate readiness only on dependencies that this instance alone owns (its local cache or warm-up), never on a dependency shared by the whole fleet, so a cold instance is not handed a full share. [own: a cold cache or JIT makes the newest instance the slowest]
```yaml
apiVersion: v1
kind: Service
metadata: {name: api}
spec:
  selector: {app: api}
  ports: [{port: 80, targetPort: 8080}]
  sessionAffinity: ClientIP   # pins by client address, not consistent hashing
  sessionAffinityConfig: {clientIP: {timeoutSeconds: 600}}
---
# container fragment of the matching Deployment
readinessProbe:
  httpGet: {path: /ready, port: 8080}
  periodSeconds: 5
  failureThreshold: 2
  successThreshold: 3
```
- For very short tasks, probe a small random sample of workers per task and bind the task to a worker only when it is free, so one stale load reading cannot queue it behind a long task. [own: at very short task durations the load reading ages faster than the task runs, so binding at free time beats choosing by a measured load] [cite: paper:sparrow]
## Avoid
- Per-connection balancing in front of gRPC or HTTP/2 clients without an L7 proxy or client-side balancing; one backend takes most requests. [own: the Service above is L4, so it shows the sticky case, not the gRPC case]
- Sticky hashing as a reflex: it concentrates a hot key on one backend; use it only for state worth keeping. [own: stickiness trades even load for locality]
- A liveness-style check that restarts a backend which is merely overloaded, which removes capacity during the overload. [own: restarts shrink the pool when it is already short]
- Health checks that call the backend's own dependencies deeply, so one shared dependency failing removes every backend at once. [own: correlated removal empties the pool]
## Trade-offs
Hashing buys locality and minimal disruption but costs even spread; two-choice buys even spread without state but needs a per-balancer load signal; L7 buys per-request control and costs a proxy hop and its CPU. The Service fragment is the nearest built-in stickiness, and it is NOT consistent hashing: the proxy pins each client address until a timeout, with no minimal-disruption guarantee, and behind NAT or an ingress every client shares one address and lands on one pod. Consistent hashing needs a proxy or client library; for stateless backends drop the affinity line. Reverse when the sticky key skews load (one backend's request rate stays above twice the median) or when the backends become stateless: move to two-choice. [own: reverse condition from observed skew]

Reversal trigger: Move from round robin to least-loaded when the busiest backend exceeds 1.5 times the mean load; platform defaults suffice under 100 requests per second per backend. [own: 1.5 times the mean is the onset of visible queueing on the hot one]

## Failure modes
- One backend takes a disproportionate share because connections are long-lived. Detect with per-backend request rate spread (max over median).
- A herd of balancers all pick the same just-recovered backend. Detect with a spike in that backend's in-flight count right after it turns ready.
- All backends marked unready at once by a shared dependency. Detect with the ready-endpoint count dropping to zero while the process stays up.
- Connection table loss on a balancer restart resets sticky flows. Detect with a burst of connection resets after a balancer deploy.
## Alternatives
- Cluster ingress and Service routing, built with infra-kubernetes: wins when the fleet already runs there and per-request balancing comes from a proxy tier.
- Client-side balancing in the service library, built with service-go: wins when the client already knows the fleet and you want to skip a hop.
- Hardware or managed balancer: none in tree.
