---
id: time-series-storage
cite: paper:gorilla
evidence: moderate
thresholds: derived
decision: how to store metrics and events over time: a partitioned relational table, a time-series extension, or a dedicated in-memory plus long-term store
tools: db-postgres
related: observability-from-day-one, partitioning-and-rebalancing, oltp-vs-analytics-store, columnar-storage-layout, metrics-store-availability-over-consistency, approximate-distinct-counting, metrics-cardinality-budget
---
## When
Preconditions: Data arrives mostly in time order and is rarely updated, queries ask for recent windows and for rollups, and you can state the retention per resolution (raw, hourly, daily) and the number of distinct series. [own: retention and series count drive every choice below]
Scale: A partitioned relational table is enough while the active series count and the ingest rate leave the primary's write path under its capacity, which you check by write latency; beyond that, add compression or move to a dedicated store. [own: planning condition, measure on your hardware] Numeric bar: 50000 points per second or 1 million active series. [own: fifty thousand points a second is one primary's write comfort]
## Choose
- Keep distinct-count metrics as mergeable cardinality sketches per bucket rather than raw id sets, so any range is answered by merging its buckets. [cite: paper:hyperloglog]
- Keep the recent window in memory or on fast storage and push older data to a cheaper long-term tier; most reads ask for the newest data. [cite: paper:gorilla]
- Compress timestamps by storing differences of differences, and values by their bitwise change from the previous value, since neighbouring points are close; this is the main saving for regular series. [cite: paper:gorilla]
- Treat the number of distinct series (label combinations), not the number of points, as the cost driver; cap label cardinality at the producer. [own: series count sets index size and memory]
- Downsample on a schedule into coarser tiers and drop raw points after their retention, so storage is bounded by policy. [own: common retention practice for bounded storage]
- Use declarative range partitions by time in the primary when the load fits there: dropping an old partition removes data without row-by-row deletes, and queries on recent windows touch few partitions. [own: dropping a partition is a metadata operation] [tools: db-postgres]
- Use the time-series image the module pins, for a service that has time-series data and needs chunked compression and continuous rollups in the database. [own: the module ships a Timescale override for this case] [tools: db-postgres]
- Store a point as time, series key and value, and index by series key then time; a block-range index on time suits an append-ordered table. [own: matches the query shape of window by series] [tools: db-postgres]
```sql
CREATE TABLE metric_point (
  series_id bigint           NOT NULL,
  ts        timestamptz      NOT NULL,
  value     double precision NOT NULL,
  PRIMARY KEY (series_id, ts)
) PARTITION BY RANGE (ts);
CREATE TABLE metric_point_2026_12 PARTITION OF metric_point
  FOR VALUES FROM ('2026-12-01') TO ('2027-01-01');
CREATE INDEX metric_point_ts_brin ON metric_point USING brin (ts);
ALTER TABLE metric_point DETACH PARTITION metric_point_2026_12;
DROP TABLE metric_point_2026_12;
```
## Avoid
- Unbounded labels such as user id or request id as a series dimension; each new value creates a series. [own: every label value adds a series to track]
- A single un-partitioned table that is deleted from by date; the deletes bloat it and vacuum cannot keep up. [own: row deletes leave dead tuples]
- Forgetting to create future partitions; inserts then fail at the boundary. [own: no default partition means an error at the first missing range]
- Keeping raw resolution forever by default; decide retention per tier up front. [own: unbounded data always outgrows the budget]
## Trade-offs
A partitioned table in the primary is easy to query with the rest of your data and needs no new system, but compression is weak and heavy ingest competes with transactions. An extension adds compression and rollups inside the database at the cost of a pinned, different image. A dedicated store scales ingest and compresses far better but loses joins with relational data and becomes a system to run. Reverse when ingest or retention cost pushes the primary beyond its write or storage budget: move the raw tier out and keep rollups in the database. [own: the budget is the trigger]

Reversal trigger: Move from a partitioned table to a time-series store when ingest exceeds 50000 points per second or active series pass 1 million. [own: 50000 points per second is a single primary's write comfort]

## Failure modes
- Series explosion from a new label. Detect with active series count per metric and an alert on growth rate.
- Missing future partition. Detect with a check that the next partition exists and an alert on insert errors.
- Rollup lag or gaps. Detect with the age of the newest rollup point per tier against its schedule.
- Storage outgrows retention. Detect with size per partition and bytes per day against the plan.
## Alternatives
- Partitioned table or the pinned time-series image, built with db-postgres: wins for moderate ingest next to relational data. [tools: db-postgres]
- Event log as the buffer in front of the store, built with broker-kafka: wins for bursty ingest. [tools: broker-kafka]
- A dedicated time-series database: none in tree; the module README pins an extension image only, so follow SCHEMA.md and design the tiering yourself.
