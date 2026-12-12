---
id: batch-pipeline-design
cite: paper:mapreduce
evidence: strong
thresholds: derived
decision: whether a recurring data job runs as a batch pipeline, how it is partitioned and made rerunnable, and when a single machine is enough
tools: db-postgres, infra-kubernetes
related: derived-data-and-reprocessing, stream-processing-semantics, columnar-storage-layout, idempotency-and-retries, dataframe-and-array-data-model, lineage-recompute-vs-replicate, stream-checkpoints-and-event-time-policy, micro-batch-vs-record-streaming, batch-join-and-skew-strategy, materialised-view-refresh-strategy, incremental-processing-with-notifications, vertex-centric-graph-processing, lambda-vs-kappa-reprocessing
---
## When
Preconditions: Input is bounded (a partition such as one day), the result may be late by minutes to hours, and you know input size in GB and the deadline. [own: bounded input and a tolerated delay are what make a batch design valid]
Scale: One machine scans size / (cores x per-core scan rate): 100 GB at 2 GB/s of aggregate scan throughput takes 50 s, so a cluster only pays when that time exceeds your deadline or the input outgrows one node's disk and memory. [own: arithmetic, the throughput is an assumed figure to measure]
## Choose
- Measure a single-node implementation first; a cluster must beat it by more than its coordination cost. [cite: paper:scalability-but-cost]
- Make each job a pure function of its input partitions that writes to a new output location, then publishes by atomically swapping a pointer. [own: readers never see a half-written result] [tools: db-postgres]
- Partition input by event date and process each date independently, so a failure reruns one partition. [own: the partition is the unit of rerun]
- Make outputs idempotent: rerunning the same input overwrites the same output and never appends. [own: duplicates after a retry are then impossible]
- When a job is several stages of different shapes, express it as one acyclic graph of deterministic vertices joined by channels (files by default, or in-process shared-memory FIFOs where vertices fit one machine) rather than a chain of separate two-phase jobs; with only temporary-file or in-process shared-memory channels, an acyclic graph cannot deadlock the scheduler. [cite: paper:dryad]
- Run on elastic compute with a cap on parallel tasks so batch cannot starve serving systems. [own: shared capacity needs an explicit limit]
- Keep raw input immutable and retained at least as long as the longest backfill you may need. [own: a rebuild is impossible if the input has expired]
- For join strategy and the broadcast-versus-partitioned threshold, follow batch-join-and-skew-strategy. [own: that card owns the join choice and its threshold]
- Serve a batch result by building the store's files inside the job, bulk-loading them and flipping serving to the new files in one step, with the previous files kept for rollback; tasks writing row by row into the live database pay a network round trip per row, can saturate it together, and repeat visible writes when a task is retried. [cite: ddia1:ch10]
- Read sources through an interface that accepts column selection and filters, so a job fetches only the columns and partitions it needs, and confirm in the job's plan that the filters were in fact pushed to the source. [cite: paper:spark-sql]
- Write the pipeline as deferred operations on distributed collections and let the framework build the plan: adjacent element-wise steps are fused into one pass and consecutive map-reduce stages are merged where possible, so the code does not choose the number of stages and no intermediate dataset is written between fused steps. Keep an explicit materialised intermediate where a downstream step is reused or you need a restart point. [cite: paper:flumejava]
## Avoid
- Jobs that write into serving tables in place. [own: readers would see partial results mid-run]
- Partitioning on a key where one value holds a share s of the rows: that task does s of the work, capping speedup at 1/s. [own: Amdahl-style bound on the largest task]
- Scheduling by clock time without checking that inputs have arrived. [own: late input yields a silently incomplete output]
## Trade-offs
Batch buys simplicity, easy reprocessing and cheap throughput, and costs latency. Reverse to streaming when the freshness requirement is shorter than the batch interval and running batch more often cannot meet it.

Reversal trigger: Move to streaming when the freshness requirement is under the batch interval and running the batch every 5 minutes still cannot meet it, or batch runtime exceeds 50% of its interval. [own: assuming about 1 minute of scheduler and warm-up overhead, a 5 minute interval keeps 80 percent useful run time; measure your own startup time to move the floor]

## Failure modes
- A straggler dominates runtime. Detect with maximum task time over median task time.
- Partial output published. Detect with an output-versus-input row count check before the pointer swap.
- Late data missed. Detect with arrival lag per partition and a completeness check per run.
## Alternatives
- SQL transformations in a relational store, built with db-postgres.
- Containerised job runner, built with infra-kubernetes (the module ships a service deployment, no job or schedule objects: no module yet).
- Distributed dataflow engine: none in tree.
