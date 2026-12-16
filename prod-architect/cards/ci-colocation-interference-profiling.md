---
id: ci-colocation-interference-profiling
cite: paper:paragon-qos-aware-scheduling
evidence: moderate
thresholds: derived
decision: whether to predict the slowdown of jobs that share a host from a short profile, or to isolate them with a feedback controller, when packing CI suites on shared runners
tools: none
alternatives: none
related: ci-shard-packing-under-contention
---
## When
Preconditions: Several suites run at once on one runner, some of them fork many processes, and you can run a short solo profile of each suite and measure the wall of a shard under load. [own: both methods need either a solo profile or a live measurement]
Scale: This repository runs 8 shards of suites per PR and found one suite inflated from 50 s to 141 s in a busy shard. [own: 50 s and 141 s are from notes/papers/2026-12-15-contention-aware-packing.md, measured on CI]
## Choose
- Classify each suite from a short profile by how much it disturbs others and how much it suffers from them, and co-locate only pairs whose predicted slowdown stays under a bound. [cite: paper:paragon-qos-aware-scheduling]
- Learn the profile from a few runs and extend it by comparison with suites already profiled, so a new suite is placed without a full sweep. [cite: paper:quasar-resource-efficient-cluster-management]
- Measure pressure and sensitivity for a shared resource with a probe, and predict the co-run slowdown from the two numbers instead of running every pair. [cite: paper:bubble-up-sensible-colocations]
- Add a feedback controller when predicted slowdown is not enough: it watches a latency-critical job and throttles the batch work next to it; CPU share alone mispredicted latency. [cite: paper:heracles-resource-efficiency-at-scale]
- Put the long suites in their own shard slots before pairing, so the pairing only has to protect the rest. [cite: paper:graphene-packing-dependency-aware-scheduling]
- Take a suite's solo wall from a profile and compare it with the median over runs, which was measured under contention. [own: the median over runs already contains neighbours' interference, so it is not a solo number]
## Avoid
- Assuming CI suites add independently when they share state or cores, because the shared state breaks that. [cite: paper:test-suite-parallelization-open-source]
- Using only the longest-suite-first bound to place jobs whose wall depends on neighbours, since the bound assumes fixed job times. [cite: paper:graham-multiprocessing-timing-anomalies]
## Trade-offs
Profiling and prediction cost extra runs and a table to keep; a feedback loop reacts to real load but adds a control component. For most suites a CPU sum limit may be enough, and the few that fork many processes need the pair model.

Reversal trigger: When a pairwise model does not cut the held-out shard error below the CPU-sum limit's by 10 s, keep the sum limit. [own: 10 s is an assumed margin that pays for the extra profile runs]
## Failure modes
- A profile goes stale after a suite changes. Detect with the age of its profile and drift of its solo wall.
- A pair predicted safe still inflates. Detect with predicted against measured slowdown per co-run, alerted when the gap exceeds the bound.
- The controller oscillates and shard walls become noisy. Detect with the variance of shard wall across reruns of the same head.
## Alternatives
- Isolation by runner is the plain alternative; `monorepo-root` is the nearest module and ships no profiler. [tools: monorepo-root]
- A profiling harness and controller: none in tree.
