---
id: lineage-recompute-vs-replicate
cite: paper:resilient-distributed-datasets
evidence: strong
thresholds: derived
decision: whether a batch or iterative computation survives failure by recomputing lost partitions from recorded lineage, by checkpointing, or by replicating intermediate data
tools: broker-kafka
related: batch-pipeline-design, derived-data-and-reprocessing, stream-processing-semantics, micro-batch-vs-record-streaming, vertex-centric-graph-processing
---
## When
Preconditions: The computation is a pipeline of deterministic, coarse-grained transformations over immutable inputs, partitioned across workers, and reruns the same data several times (iteration, interactive exploration). [own: lineage works only for deterministic steps over immutable inputs]
Scale: Jobs lasting more than a few minutes on more than 10 workers, where a worker loss during a run is likely. [own: planning range, assuming one failure per few hundred worker-hours]
## Choose
- For a stream, structuring work as small deterministic batches lets lost state be rebuilt by recomputing recent batches in parallel across the cluster instead of replicating every operator. [cite: paper:discretized-streams]
- Record, for each dataset, the transformation and the parent datasets it came from, and rebuild only the lost partitions after a failure instead of rerunning the job. [cite: paper:resilient-distributed-datasets]
- Distinguish a transformation where each output partition reads one parent partition from one where it reads many: the first recomputes locally, the second needs data from all parents. [cite: paper:resilient-distributed-datasets]
- Checkpoint to stable storage at a dataset reached through the many-parent kind of step, or when lineage grows long, so a failure does not replay the whole chain. [cite: paper:resilient-distributed-datasets]
- Keep a dataset in memory only when it is reused; choose which datasets to keep rather than keeping everything. [cite: paper:resilient-distributed-datasets]
- Read inputs from a replayable source (an object store file, a log with retention) so the root of the lineage exists. [own: lineage ends at an input that can be read again] [tools: broker-kafka]
- With file-backed intermediate results, re-run only the vertex that produced an unreadable input; that is safe only because vertices are deterministic, and vertices joined by pipes or in-memory channels fail together as a unit, so pipe only stages you accept re-running together. [cite: paper:dryad]
- Make every transformation deterministic and side-effect free, or tag it, as a retried task must give the same output. [own: a non-deterministic task changes output between attempts]
- Expect recompute to reach past the failed step when intermediate output lives on worker local disk: a lost worker reruns even its completed tasks; and launch backup copies of the last running tasks so one slow machine does not set the job's finish time. [cite: paper:mapreduce]
- Pick the recovery unit from the preemption odds when batch tasks share capacity with higher-priority work: with per-task loss probability q and n tasks, the chance that some task is lost is 1 - (1 - q)^n, so q = 1% and n = 200 gives about 87%; restart a whole job only when that figure is small, otherwise retry per task. [cite: ddia1:ch10] [own: 1 - 0.99^200 is about 0.87; q is an assumed figure to measure]
## Avoid
- Using lineage for fine-grained updates of shared state, such as a counter updated by many tasks; no coarse recorded transformation describes them. [cite: paper:resilient-distributed-datasets]
- Writing results to an external system from inside a transformation; a recomputation repeats the write. [own: recompute turns each side effect into a duplicate]
## Trade-offs
Lineage costs nothing in the steady state and costs recomputation time at a failure; replicating or checkpointing every stage costs storage and write time all the time. Reverse to checkpointing every stage when a failure costs more than the added write time, as with expensive inputs that cannot be read again.

Reversal trigger: Checkpoint instead of recomputing when lineage chains exceed 10 stages or recompute takes over 25% of the job time per failure. [own: ten stages of lineage compound a failure into long recompute]

## Failure modes
- Cascading recompute after a late failure. Detect with recomputed-partition count and task attempt count per stage.
- Input changed under a lineage. Detect with an input version check at job start and end.
## Alternatives
- Replay from a retained log, built with broker-kafka.
- Database materialised views for small derived data, built with db-postgres.
