# Contention-aware shard packing

2026-12-15. Front: SE papers + CI/CD. Question: shard walls come out far above the model's prediction (one suite went 50 s to 141 s
in a busy shard). Is CPU time per suite the missing input of the packer? Marks: **read** = opened today; **from abstract** = metadata
and abstract only; **secondary** = recalled. No paper body was read; all DOIs and titles were confirmed through Crossref today.

## Mechanisms

- Tetris, Grandl et al., SIGCOMM 2014 (`paper:tetris-multi-resource-packing`). **Secondary.** Tasks are demand vectors over cpu,
  memory, disk and network; pick the task and machine with the best dot product of demand and free capacity, blended with shortest
  remaining job. No single dimension is over-allocated.
- Graphene, Grandl et al., OSDI 2016 (`paper:graphene-packing-dependency-aware-scheduling`). **Secondary** (title confirmed on the
  USENIX page). Place the hard-to-pack and long tasks first, then the rest around them in dependency order.
- Candido et al., ASE 2017 (`paper:test-suite-parallelization-open-source`). **Secondary.** Parallel test execution gives real speedup
  but shared state and interdependence break runs, so suite wall is not additive under co-execution.
- Paragon and Quasar, Delimitrou and Kozyrakis, ASPLOS 2013 and 2014 (`paper:paragon-qos-aware-scheduling`,
  `paper:quasar-resource-efficient-cluster-management`). **Secondary.** Classify a workload's sensitivity to interference from a short
  profile, then co-locate so predicted slowdown stays under a bound.
- Bubble-Up, Mars et al., MICRO 2011 (`paper:bubble-up-sensible-colocations`). **Secondary.** Measure each job's pressure on, and
  sensitivity to, a shared resource with a probe, and predict the co-located slowdown from the two numbers.
- Heracles, Lo et al., ISCA 2015 (`paper:heracles-resource-efficiency-at-scale`). **Secondary.** A feedback controller isolates
  latency-critical work from batch work; CPU share alone mispredicts latency under co-location.
- Graham, "Bounds on Multiprocessing Timing Anomalies", 1969 (`paper:graham-multiprocessing-timing-anomalies`). **Secondary**
  (DOI and title verified). Makespan is at least max(sum/m, longest job); LPT is within 4/3 - 1/(3m) of optimal.
- Bazel `cpu:N` tag and test sharding (bazel.build test-encyclopedia, common-definitions). **Read** today: a declared per-test CPU
  demand that the local scheduler packs against the host's cores.
- No paper on predicting a job's wall from its CPU seconds for CI test sharding was found (Crossref search only).

## What this repo built today

- **c4d718d0**: `run-once.sh` writes per-suite user and sys CPU time to a `cpu.tsv` sidecar beside `results.tsv`. The v3 14-column
  line is untouched because seven strict readers reject a 15th column. This is the measurement phase only; nothing packs on it yet.
- The current shard model (0.064 sum + 0.915 max + 24 s) is a Graham-shaped fit on wall seconds; Graham's bound is the identity
  behind it.
- **4b25c043** (lock preflight) and **3847bfd3** (the merge that brought the `poll-no-liveness` clock rule, ae9c32e1: a bounded poll
  of 10 s or more for a file or line must also check that the emitter is alive) are related in kind. Both remove wall time that the
  suite spends waiting, not computing, which CPU-packing cannot fix.

## Open questions

1. Is cpu/wall near 1 for the outlier suite? If yes, neighbours' CPU explains the 50 to 141 s inflation and a sum-of-CPU constraint
   (Tetris-style) is the fix. If it is far below 1, the suite sleeps or waits on IO and only a wait term helps. This is the falsifier
   and needs at least 10 green master runs with `cpu.tsv`.
2. Does a pairwise pressure and sensitivity pair (Bubble-Up) beat a sum constraint for the few suites that fork many processes?
3. Which holdout error counts as better: the shard-model `fit --holdout` max error must drop and the under-predicted shards fall.
4. Paragon-style profiling from one short solo run: would it replace the median over runs, which is itself measured under contention?
