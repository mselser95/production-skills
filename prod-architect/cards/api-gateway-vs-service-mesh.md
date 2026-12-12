---
id: api-gateway-vs-service-mesh
cite: paper:overload-control-wechat-microservices
evidence: anecdotal
thresholds: derived
decision: whether cross-cutting traffic concerns (authentication, limits, routing, retries, encryption, telemetry) live in an edge gateway, in sidecar or node proxies for service-to-service calls (a mesh), or in each service's own library
tools: none
related: rate-limiting-and-admission-control, backpressure-and-overload, authorization-model-choice, transport-and-rpc-choice, trace-sampling-and-context-propagation, end-to-end-and-layering, circuit-breaker-and-bulkhead-isolation
---
## When
Preconditions: Several services are written in more than one language or owned by different teams, you can list the traffic concerns that must behave identically everywhere (identity check, limits, mutual encryption, trace propagation), and you know the call-chain depth and the p99 each hop may add. [own: a concern that must be uniform across languages is the case for a shared proxy]
Scale: Each proxy hop adds its own tail: a chain of 5 services with a sidecar on each side of every call crosses 8 internal proxy hops, which at an assumed 1 ms p99 each is 8 ms of the latency budget. [own: 4 internal calls x 2 sidecars = 8 hops, at an assumed 1 ms]
## Choose
- Put edge concerns (client authentication, coarse per-client limits, request size limits, routing by path, TLS from outside) in a gateway at the edge, once, in front of all services. [own: a single entry point is the one place every external request already passes]
- Keep authorization decisions with the service that owns the data, and use the gateway only for identity; see authorization-model-choice. [own: a gateway cannot know a resource's owner]
- Add a mesh only when you need uniform service-to-service identity, encryption and telemetry across several languages and cannot get them from one shared library; budget the proxy hops against the latency target. [cite: paper:dapper-large-scale-distributed]
- Where one language dominates, prefer a library that implements timeouts, limits and trace propagation once; it has no extra hop and is debuggable in process. [own: a library costs a release per fix, a proxy costs a hop per call]
- Keep overload control where the work is: admission by priority at the entry and per-service limits at each service, since a gateway limit cannot see downstream queues. [cite: paper:overload-control-wechat-microservices]
- Give a gateway a pooled worker queue per instance rather than a queue per route, since pooled servers wait less at the same utilisation. [cite: paper:kleinrock-queueing-systems]
- Set retries in exactly one layer, see retry-layering-and-schedule-across-call-chain, and turn off the proxies' own retries when the library retries. [own: layered retries multiply, 3 x 3 = 9 attempts]
## Avoid
- Business logic in the gateway or in proxy filters; it moves domain rules into a layer with its own release cycle and no domain tests. [own: logic outside the service is invisible to its tests]
- A mesh adopted for one feature, such as encryption, that the platform's network layer already offers. [own: every sidecar adds memory, a hop and an upgrade to the fleet]
- A single gateway instance or config as the only path, with no rollout control. [cite: paper:overload-control-wechat-microservices]
## Trade-offs
A gateway centralises the edge and becomes a shared dependency and a hot path. A mesh centralises service-to-service behaviour in every pod and costs a hop, memory and a control plane to run. A library costs nothing at runtime and drifts across languages. Reverse from library to mesh when a third language needs the same behaviour and the libraries have already diverged once.

Reversal trigger: Add a mesh when more than 10 services need uniform mutual TLS and retry policy and a shared library per language costs more than the roughly 5 ms per hop a sidecar adds; drop it if the proxy tier uses over 15% of pod memory. [own: ten services is where per-language libraries outnumber one proxy config]

## Failure modes
- Gateway saturation takes every service down: detect with gateway queue wait and saturation per instance, with its own capacity above the sum of the services.
- Proxy retries stacked on library retries: detect with attempts per request at the dependency against the requests it received.
- Mesh control plane unavailable: detect with the proxies' config age and test that traffic continues on the last good configuration.
## Alternatives
- Cluster network policy with default deny between workloads, built with infra-kubernetes; its README lists ingress and load-balancer behaviour as not proven, and no gateway or mesh ships.
- Library-level limits and propagation in the service templates, see rate-limiting-and-admission-control (none in tree as a module: no service template ships rate counters or limits) and trace-sampling-and-context-propagation.
- Gateway or mesh product: none in tree.
