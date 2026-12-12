---
id: metrics-store-availability-over-consistency
cite: paper:monarch
evidence: moderate
thresholds: derived
decision: how a monitoring time-series store trades consistency, locality and global views, so alerts keep working when parts fail
tools: db-clickhouse
related: observability-from-day-one, time-series-storage, metrics-cardinality-budget
---
## When
Preconditions: You run in more than one region, alerts must fire during partial outages, and you know series count, ingest rate and the retention in days of hot data. [own: partial outage behaviour is the design input]
Scale: Above about 10 million active series, or more than one region, local aggregation before global query pays. [own: assuming roughly 1 KB of index per series, 10 million series is 10 GB]
## Choose
- Keep recent data in memory inside each zone, with a regional layer above, and query globally by fan-out from a root. [cite: paper:monarch]
- Prefer availability over consistency for monitoring: return a partial answer marked as incomplete when a zone is down rather than fail the query. [cite: paper:monarch]
- Aggregate at collection to cut series cardinality before storage. [cite: paper:monarch]
- Evaluate alert rules in the zone that holds the data, so a global link failure does not silence them. [own: a rule needing the global link fails exactly when partitions occur]
- Use a columnar store for long-term series beyond the in-memory window. [own: memory retention is bounded by RAM per zone] [tools: db-clickhouse]
- Write each point to two independent in-memory copies in different regions with no consistency protocol between them, and accept losing a short window on failover rather than blocking writers; recent data matters more to readers than complete data. [cite: paper:gorilla]
## Avoid
- Hosting the monitoring on the system it watches. [own: one outage then blinds the people debugging it]
- Labelling series with user or request ids. [own: cardinality grows with traffic, and the index cost grows with it]
- Treating a partial result as complete in a dashboard or alert. [cite: paper:monarch]
## Trade-offs
Zonal memory gives fast reads and loses data on zone loss unless replicated; global queries show partial truth during incidents.

Reversal trigger: Add a global query tier when over 3 regions or clusters need one view, and keep alerts local when a global tier outage would silence them. [own: three regions is where one local store stops being enough]

## Failure modes
- Cardinality explosion. Detect with active series per metric alert.
- Silent partial results. Detect with completeness ratio on every query.
- Ingest lag. Detect with age of newest point per zone.
## Alternatives
- Columnar store db-clickhouse for retained series: wins on long retention.
- In-memory cache db for recent points, cache-redis: wins for a single zone.
