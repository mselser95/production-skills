# Capacity math

Run between intake and the decision loop. Every line goes into the ADR Inputs with its source: `intake`, `card <id> Scale` (with its `thresholds:` value) or `[own: reason]`. No bare numbers.

1. Rates. Label every rate from intake PEAK or AVERAGE exactly as given. Never derive a peak by multiplying a peak. THROUGHPUT, CPU and network use the peak as given. STORAGE needs the average: ask for it. If only a peak is given and the human cannot give the average, use the peak as an upper bound, mark it `[own: upper bound, average unknown]` and list "average rate" under numbers to measure. If only an average is given, peak = 3x average, `[own: default peak factor]`.
2. Headroom is an intake answer, applied ONCE, on the peak. If the human gave none, use 2x peak, `[own: default headroom 2x, no intake answer]`, and write the factor. Nothing beyond it.
3. Storage = `avg records/s x 86400 x retention days x bytes/record x copies x index factor`. Copies from the replication decision (primary plus standby = 2). Index factor 1.5 for a relational store, 1.0 for an append log, `[own]` unless a card says otherwise. Do it for now and for 12 months of growth.
4. Throughput = `peak writes/s x headroom`, and reads likewise. Network = `peak QPS x payload x headroom` against a link speed: intake row, else `[own: 1 Gbit/s default]`; flag over 30% of it.
5. Memory: hot set = share of data read in the window x data size; it must fit the RAM of one node for a cache or an in-memory index to count.
6. Recovery = `data size / restore throughput` against the stated recovery time; restore throughput from intake, else `[own: 100 MB/s]`.
7. One-node budget (storage, writes/s, reads/s), in this order: (a) a card's Scale line; (b) limits documented in the chosen module's module.json or README; (c) the planning table PER ENGINE CLASS, each a conservative `[own]` figure:

   | class | data per node | writes/s per node (1 KB) | reads/s per node |
   |-------|---------------|--------------------------|------------------|
   | append log | 4 TB | 20k | 50k |
   | LSM or B-tree OLTP store | 5 TB | 5k | 20k |
   | columnar analytics | 10 TB | 100k rows | 1k queries |
   | cache | 64 GB RAM | 50k ops | 100k ops |

   A class not in the table: "cannot decide: missing per-node budget for <class>", ask the human. Every (c) figure used is listed in the ADR under "numbers to measure before commit", with unit, the measurement (load test of the real schema at the peak, 1 h) and an owner.
8. End in a verdict per resource: fits one node, or does not. Then remedy IN THIS ORDER, by which budget is exceeded:
   (a) only STORAGE over budget, data time-ordered or mostly cold: ask intake "Hot set" (share and age read often). Tier the cold part to cheaper or object storage, or shorten retention; size nodes on the hot set. No hot-set answer: "cannot decide: missing hot-set share"; give the provisional design and what to measure.
   (b) THROUGHPUT over budget: partition by key; nodes = peak x headroom (once) / per-node writes/s, rounded up.
   (c) both: partition for throughput first, then tier the cold part.
   (d) reads over budget: replicas or a cache, per the reads procedure in `decision-loop.md`.
   Name the line that forced each remedy: `number, source, budget, source`. If any other number is missing: "cannot decide: missing <number>"; never guess it.

Check, 40k events/s stated as PEAK, 1 KB, 7 days, append log, average and hot set unknown: throughput 40k x 2 (headroom once, default) = 80k events/s against 20k per node: 4 nodes by throughput, so (b) applies. Storage: peak as upper bound `[own: upper bound, average unknown]`, 3.456 TB/day, 24.2 TB for 7 days, x2 copies x1.0 = 48.4 TB, against 4 TB per node: over, so (c) asks the hot-set question. No answer: "cannot decide: missing hot-set share". Provisional design: 4 nodes partitioned by key plus tiered cold storage; node count for storage stays open until the hot set is known. Numbers to measure before commit, every `[own]` used: average rate (upper bound), 20k writes/s per append-log node, 4 TB per append-log node, 2 copies, 1.0 index factor, default headroom 2x, hot-set share and age.
