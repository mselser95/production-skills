---
id: dataframe-and-array-data-model
cite: paper:duckdb
evidence: moderate
thresholds: derived
decision: whether analysis of tabular or n-dimensional data runs in an in-memory dataframe or array library, or in a SQL engine over columnar files
tools: db-postgres
related: columnar-storage-layout, analytical-query-execution, oltp-vs-analytics-store, batch-pipeline-design
---
## When
Preconditions: The analysis is exploratory or numeric (reshape, window, matrix operations), one analyst or job reads a bounded dataset, and you know its size in GB and the machine's memory. [own: size against memory decides in-memory versus out-of-core]
Scale: Memory needed is rows x columns x bytes per cell, times the number of simultaneous copies an operation makes (often 2 to 3, measure it): 100 million rows of 20 eight-byte columns is 16 GB per copy. [own: arithmetic, the copy factor is operation dependent]
## Choose
- Use an in-memory dataframe or array when peak memory (size x copy factor) fits the machine with margin and the work is interactive or numeric. [own: avoids a query layer where data fits in RAM]
- Use a SQL engine over columnar files when the data exceeds memory, is shared by several users, or is queried repeatedly with filters and aggregates; an embeddable engine reads only needed columns and spills to disk. [cite: paper:duckdb]
- Use a relational store when the data is also written transactionally or must be governed by constraints and access control. [own: a dataframe provides neither of those]
- Use arrays with named dimensions for gridded data (time x location x variable), and tables for sparse or ragged records; converting a sparse table to a dense array multiplies memory by the inverse of its density. [own: dense storage pays for every empty cell]
- Persist intermediate results as columnar files partitioned like the source, so a rerun reads only what changed. [own: ties to the layout rules in the columnar card]
- Pin library and file-format versions in the job definition. [own: numeric and datetime behaviour changes across versions]
- When data outgrows one machine but analysts want the same table-style calls, use a dataframe API that compiles to an optimized distributed plan rather than rewriting the logic as hand-written map and reduce steps; expect execution to be deferred, so measure and debug at the plan level. [cite: paper:spark-sql]
## Avoid
- Production pipelines whose correctness depends on an interactive notebook's cell order. [own: hidden state makes reruns differ]
- Row-by-row loops over a dataframe where a vectorised operation exists. [own: interpreter overhead per row dominates the arithmetic]
- Chained copies on data near the memory limit. [own: each step can double peak memory and trigger swapping]
## Trade-offs
In-memory libraries give the fastest iteration and the richest numeric operations, and cost memory and reproducibility; a SQL engine gives declarative, optimisable, shareable queries and costs expressiveness for matrix-style work. Reverse to a SQL engine when peak memory approaches the machine's, or the same analysis is rerun by several people.

Reversal trigger: Move from in-memory frames to a SQL engine when the data exceeds 50% of one machine's RAM or more than 2 people share the pipeline. [own: half of memory leaves room for intermediate copies a frame makes]

## Failure modes
- Out-of-memory kill mid-job. Detect with peak resident memory against the limit in the previous runs; alert above 70% of it.
- Silent type coercion (integers to floats, time zones dropped). Detect with schema assertions on every load and a row-count and checksum comparison against the source.
- Results differ between runs. Detect by rerunning on a fixed sample and diffing outputs in CI.
## Alternatives
- SQL over a relational store, built with db-postgres.
- Embedded file-based SQL for single-host analysis, built with db-sqlite (row-oriented; large scans are slow).
- Embedded columnar engine over files: none in tree.
