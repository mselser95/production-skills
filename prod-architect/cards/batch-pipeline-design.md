---
id: batch-pipeline-design
cite: paper:mapreduce
evidence: strong
thresholds: derived
decision: whether a recurring data job runs as a batch pipeline, how it is partitioned and made rerunnable, and when a single machine is enough
tools: db-postgres, infra-kubernetes
related: derived-data-and-reprocessing, stream-processing-semantics, columnar-storage-layout, idempotency-and-retries
---
## When
Preconditions: Input is bounded (a partition of a day or an hour), the result is allowed to be late by minutes to hours, and you know input volume in GB and the deadline. [own: bounded-input precondition, a judgement call of this card]
Scale: Under about 100 GB per run a single large machine with a columnar engine beats a cluster; above 1 TB per run or when many independent partitions run in parallel, a cluster pays. [own: planning thresholds, see scalability-but-cost reasoning]
## Choose
- First measure a single-node implementation; a cluster must beat it by more than the coordination cost. [cite: paper:scalability-but-cost]
- Make every job a pure function of its input partitions, writing to a new output location, then atomically publish by swapping a pointer. [own: rerun safety, a judgement call of this card] [tools: db-postgres]
- Partition input by event date; process each date independently so a failure reruns one partition. [own: unit of rerun, a judgement call of this card]
- Make outputs idempotent: rerunning the same input overwrites the same output and never appends. [own: idempotent output rule, a judgement call of this card]
- Run on elastic compute and cap parallel tasks to avoid starving serving systems. [own: isolation rule, a judgement call of this card] [tools: infra-kubernetes]
- Keep raw input immutable and retained for at least the longest backfill window (for example 90 days). [own: retention figure, a judgement call of this card]
- Join large inputs by partitioning both sides on the join key; broadcast a side only under about 100 MB. [own: join strategy threshold, a judgement call of this card]
## Avoid
- Jobs that write directly into serving tables in place. [own: partial results visible, a judgement call of this card]
- Skew-blind partitioning on a key where one value has over 5% of the rows. [own: straggler, a judgement call of this card]
- Scheduling by clock time without checking that inputs have arrived. [own: late data, a judgement call of this card]
## Trade-offs
Batch buys simplicity, reprocessing and cheap throughput; costs latency. Reverse to streaming when the freshness requirement drops under the batch interval and cannot be met by running batch more often.
## Failure modes
- Straggler task dominates runtime. Detect with max task time over median above 5.
- Partial output published. Detect with output row count against input count check before the pointer swap.
- Late data missed. Detect with arrival lag per partition and a daily completeness check.
## Alternatives
- SQL transformations in a relational store, built with db-postgres.
- Containerised job runner, built with infra-kubernetes.
- Distributed dataflow engine: none in tree.
