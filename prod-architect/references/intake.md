# Intake: the numbers to get before designing

Ask all rows in one batch. Record each as `value | source (human / measured / ASSUMED)`.

| Row | What to get | Why it matters |
|-----|-------------|----------------|
| Read/write ratio | reads per write, per main entity | replication, caching, engine family |
| Request rate | average and peak QPS, per operation class | one box or several; queue or not |
| Payload sizes | typical and max request, record and blob | storage engine, network, batch limits |
| Data volume | rows or bytes now, growth per month, retention | partitioning, archival, backup time |
| Latency targets | p50 and p99 per operation, and where the clock stops | caching, async, topology |
| Durability | tolerated loss (none, seconds, hours) and recovery time | replication mode, backup cadence |
| Consistency per operation | which reads may be stale and for how long; which writes must be atomic together | transactions, replica reads |
| Availability | allowed downtime per month; regional needs | topology, failover |
| Team | people, on-call yes/no, languages known | complexity budget, one deployable or several |
| Regulatory | residency, retention, deletion, audit, tenancy isolation | topology, data model, encryption |
| Budget and deadline | monthly infra ceiling, first-release date | cost concern, build vs reuse |
| Tenancy | tenant count, size skew, isolation needed (none, logical, physical) | data model, partition key, cost |
| Ordering | which events must be processed in order, per what key | queues, partitioning, concurrency |
| Freshness | end-to-end lag allowed from write to visible elsewhere (reports, search, replicas) | async path, replica reads |
| Retention and replay | how long raw data is kept; whether events must be replayable | storage volume, log vs state |
| Idempotency | which operations callers retry; who supplies the key | API, queue semantics, dedup store |
| Hot set | share and age of the data read often (for example the last N days, or the top X% of keys) | tiering, node sizing on hot data |
| Reporting load | queries per day that scan a large share of rows; tolerated impact on writes | separate read path |
| Existing state | current stores, contracts, clients that cannot change | migration path, reversibility |

## Pipeline question (merge topology, CI)

Use these rows instead of the service rows, same form: arrival rate (pushes/h, average and burst), verdict mix (green, red, cancelled), red lineage (red heads on a red parent versus originating), red-hours (share of time the newest run is red), time-to-green (p50, p90), push latency (p50, p90), selection recall (first-seen), concurrent pushers, write mask (who may edit workflows).

## When the human cannot answer

1. Write the assumption in one sentence with a number (`ASSUMED: 200 QPS peak`).
2. Pick the cheapest REVERSIBLE option that is correct for the assumption and also survives being 10x wrong in either direction for one release; say which option that is.
3. Write the measurement that would confirm or kill the assumption and who takes it.
4. List it under "Assumptions to confirm" in the ADR. Do not let an ASSUMED row decide an irreversible choice alone: ask at step 5.

## Order of ambiguity

Ask first the rows that move an irreversible choice: consistency per operation, regulatory, tenancy, existing state. Rate, volume and latency can start as ranges.
