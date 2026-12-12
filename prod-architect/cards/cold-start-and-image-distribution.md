---
id: cold-start-and-image-distribution
cite: paper:demand-container-loading-aws
evidence: moderate
thresholds: derived
decision: how container images reach a host fast enough for an on-demand workload, and whether to pre-warm instead
tools: infra-kubernetes
related: deployment-substrate-choice, cache-sizing-and-admission, autoscaling-and-resource-limits, workload-isolation-boundary, faas-fit-for-data-heavy-workloads, cache-outage-fail-open-and-warmup
---
## When
Preconditions: Workloads start on demand, you know the image size in MB, the share of the image read at start, the pull bandwidth in MB/s and the start-latency target in seconds. [own: the four numbers give the cold start]
Scale: A 1,000 MB image over 125 MB/s takes 8 s to pull whole. [own: arithmetic 1000 MB / 125 MB/s gives 8 s]
## Choose
- Load the image lazily by block as the process reads it, since most image bytes are not read during start. [cite: paper:demand-container-loading-aws]
- Split images into fixed-size chunks and deduplicate chunks across images so shared base layers are stored and moved once. [cite: paper:demand-container-loading-aws]
- Place caches in tiers: local to the host, shared in the zone, and the object store as origin; fetch from the nearest tier that holds the chunk. [cite: paper:demand-container-loading-aws]
- Keep images small and ordered with rarely changing layers first anyway. [own: lazy loading does not help a process that reads everything at start] [tools: infra-kubernetes]
- Hold a pool of warm instances when the start target is below what loading can reach. [own: a pool trades a fixed standing cost for removing the load]
- Make placement prefer hosts that already hold the packages a task needs, and spread the rest through tree- or torrent-style fetches; in a large cluster manager, installing packages is the largest part of task start time. [cite: paper:large-scale-cluster-management]
## Avoid
- Pulling a full image before every start on a fleet that scales out in bursts. [own: N hosts pulling at once multiply the origin load by N]
- Sharing chunk caches across trust boundaries without a deduplication scheme that preserves isolation. [cite: paper:demand-container-loading-aws]
## Trade-offs
Lazy loading cuts start time and moves the cost to first reads, which run slower until caches warm.

Reversal trigger: Pre-warm hosts instead of lazy loading when first-read slowdown keeps the p99 over 5 s for the first minute, or when an image over 1 GB makes start exceed the cold-start budget. [own: 5 s of first-minute p99 breaches most on-demand start budgets]

## Failure modes
- Origin overload on a deploy. Detect with origin request rate at rollout.
- Cache misses dominate start. Detect with tier hit ratio and p99 start latency.
- Corrupt chunk served. Detect with checksum failures per tier.
## Alternatives
- Cluster scheduler with node-local image cache, infra-kubernetes: wins for steady fleets.
- Pre-baked machine images: none in tree.
