---
id: batch-join-and-skew-strategy
cite: paper:mapreduce
evidence: moderate
thresholds: derived
decision: which join form a batch job uses (broadcast of the small side, partitioned by key, or pre-sorted merge) and how a few very frequent keys are kept from stalling it
tools: db-clickhouse, db-postgres
related: batch-pipeline-design, hot-key-and-skew-mitigation
---
## When
Preconditions: You know the byte size of each input after filtering, the join key's distinct count, and the share of rows held by the most frequent key (from a one-off group-by). [own: all three drive the choice]
Scale: Shuffling a side moves nearly all of its bytes across the network once; 500 GB shuffled over 10 workers at 1 GB/s each takes about 50 s of pure transfer, so a broadcast of a 1 GB side (10 GB total sent) is cheaper by far. [own: 500 / (10 x 1) arithmetic on an assumed link speed]
## Choose
- If one side fits in worker memory (rule of thumb: below about a quarter of it, after filtering, where the size that counts is the in-memory hash table, several times the raw bytes), broadcast it and join locally with a hash table; no shuffle of the large side happens. [own: leaves memory for the large side's working set]
- If both sides are large, partition both by the join key with the same partition count so equal keys meet in one task, then hash or merge inside the task. [cite: paper:mapreduce]
- If both inputs are already stored sorted and partitioned by the join key (a previous job wrote them so), do a merge join with no shuffle at all; paying the sort once amortises over every later join. [own: the sort is a sunk cost across jobs]
- When one key holds more than about 1 / partitions of all rows, split that key: spread the large side's hot rows over several salted sub-keys and replicate the other side's matching rows to each. [own: one task would otherwise hold more than its fair share] [tools: db-clickhouse]
- For failure handling of long join pipelines see lineage-recompute-vs-replicate; for skewed keys beyond salting see hot-key-and-skew-mitigation. [own: those cards own the recovery and skew rules]
- On one multi-core machine, partition both join inputs with the same hash function through an exchange step so equal keys meet in one worker; this inherits the skew weakness of fixed partitions, so check the largest partition against the average before trusting the speedup. [cite: paper:volcano-exchange-parallelism]
## Avoid
- Joining before filtering; the shuffle cost is on rows you throw away. [own: shuffled bytes scale with rows kept before the join]
- Broadcasting a side that grows with the data; it works until the day it does not fit. [own: the failure is a sudden out-of-memory, not a slow decay]
- Reading the dimension table row by row from the operational database inside the job. [own: the job turns into a load test of that database]
## Trade-offs
Broadcast is fastest and bounded by memory; partitioned joins scale with data and cost a shuffle; pre-sorted storage moves the cost to write time. Salting fixes skew and costs a replication of the small side.

Reversal trigger: Switch from broadcast to a partitioned join when the small side exceeds 25% of executor memory, and salt a key when it holds more than 10% of rows or its task runs over 3 times the median. [own: a quarter of executor memory leaves room for the build table's overhead]

## Failure modes
- One task runs several times longer than its siblings. Detect with the ratio of the slowest task duration to the median, alert above 3.
- Out-of-memory on a broadcast side after growth. Detect with broadcast side bytes as a fraction of worker memory per run.
- Shuffle spill dominating run time. Detect with spilled bytes per stage.
## Alternatives
- Push the join into a columnar store, in db-clickhouse.
- Do the join in the database when inputs fit one node, in db-postgres; see single-node-before-distributed.
- Distributed dataflow engine: none in tree as a module.
