# System-design cards: sourcing the reversal triggers (p36)

dd1d4ab6 made every `prod-architect` card carry a `Reversal trigger:` with a number and a `[cite:]` or `[own: reason]`.
215 of 216 were written as `[own:]`. This pass takes the 25 most-routed cards and sources what a source states.

## Ranking
The skill finds cards by grepping header keys (SKILL.md step 2), so the templates and eval tasks name almost no card id
(18 mentions of one id, 0 for most). The rank is therefore a proxy: in-degree of the `related:` graph, plus 3 for a card
id named in SKILL.md or `references/`. Top 25 below, in rank order.

## Source library
`index.tsv` holds only DDIA chapters and papers, and `CITE_RE` accepts nothing else. Vendor documentation (Postgres, Kafka,
Redis limits) cannot be cited without a new index row, and a new row must be covered by 2 cards' decision bullets or take a
ledger row (a `max-rows` raise). A Reversal-trigger line never counts toward coverage. So no vendor source was added:
every `[cite:]` below is a paper already in the index. Numbers were read from the PDFs of those papers.

## The 25 cards (own -> cite where a source states the number)
| # | card | before | after |
|---|------|--------|-------|
| 1 | idempotency-and-retries | own | own, reason now says assumption + how to calibrate (retry-gap p99.9 x 2) |
| 2 | hot-key-and-skew-mitigation | own | own, 70% = 1.4x burst headroom; calibrate by knee load test |
| 3 | backpressure-and-overload | own (2x service time) | CITE wechat §4.1 (20 ms queue wait, 500 ms timeout) + own for the 1 min window |
| 4 | partitioning-and-rebalancing | own (2x mean) | CITE dynamo §6.2 (15% deviation from mean = out of balance); 30% scan share stays own |
| 5 | cache-aside-and-invalidation | own | own, break-even stated as arithmetic |
| 6 | durability-and-recovery | own | own, names the sign-off and the measurement |
| 7 | derived-data-and-reprocessing | own | own, 0.1% = 1 in 1000 sample floor |
| 8 | change-data-capture | own | own, fit to bytes retained in longest stall |
| 9 | tail-latency-and-fanout | own | CITE tail-scale (hedge after p95, ~5% extra load); fan-out 100 stays own |
| 10 | oltp-vs-analytics-store | own | own, 1 TB / 5 GB/s = 200 s |
| 11 | consensus-when-you-need-it | own | own, row-lease renewal assumption |
| 12 | multi-region-write-topology | own | own, 0.2 x 150 = 30 ms |
| 13 | index-and-access-path-choice | own | own, write amplification mechanism |
| 14 | deployment-substrate-choice | own | own, 10 services x 3 artefacts = 30 |
| 15 | batch-pipeline-design | own | own, 1/5 min startup = 80% useful |
| 16 | observability-from-day-one | own (1%) | CITE dapper §4.3 (1/1024 adequate; 1/16 = 2.12% latency, 1/1 = 16.3%); 1%/5% parts stay own |
| 17 | log-vs-queue-messaging | own | own, copy-per-reader mechanism |
| 18 | leader-follower-read-consistency | own | own, calibrate by own-write misses |
| 19 | leader-failover-and-sync-replication | own | own, 1/5 ms = 20% |
| 20 | isolation-level-choice | own | own, abort = one retry = +5% load |
| 21 | cross-service-transactions | own | own, 1 in 5 undo path |
| 22 | cache-sizing-and-admission | own | own, 5% memory = ~5% more items |
| 23 | cache-consistency-at-scale | own | own, reload-time assumption |
| 24 | rate-limiting-and-admission-control | own (2x service time) | CITE wechat §4.1 for the shed rule; per-instance overshoot stays own |
| 25 | stream-processing-semantics | own | own, 1/5 min startup = 20% |

Result: 5 of 25 triggers now carry a `[cite:]` (cards 3, 4, 9, 16, 24); 4 papers: WeChat overload control, Dynamo,
The Tail at Scale, Dapper. The other 20 stay `[own:]` because no source in the library states the figure; each reason
now names the arithmetic or assumption and the measurement that would calibrate it. For 3, 4, 16 and 24 the sourced number
replaced the card's own figure (2x service time, 2x mean, 1%), so the card's guidance shifted to the paper's figure.

## Spot-check of 5 citations (numbers read in the paper text)
| card | cite | number | where it appears |
|------|------|--------|------------------|
| tail-latency-and-fanout | paper:tail-scale §Hedged requests | hedge after 95th-percentile latency, ~5% extra load | CACM 56(2) 2013, "Hedged requests" paragraph under "Within Request Short-Term Adaptations" (also: 10 ms hedge, 99.9th 1,800 ms -> 74 ms for 2% more requests) |
| backpressure-and-overload | paper:overload-control-wechat-microservices §4.1 | overload threshold 20 ms average queuing time, task timeout 500 ms | SoCC'18, §4.1 "Overload Detection", closing paragraph |
| rate-limiting-and-admission-control | same | same | same |
| partitioning-and-rebalancing | paper:dynamo §6.2 | node is out of balance when its request load deviates over 15% from the average | SOSP'07, §6.2 "Load Distribution", paragraph "Balancing Performance and Durability" (imbalance ratio 20% at low load, ~10% at high) |
| observability-from-day-one | paper:dapper-large-scale-distributed §4.3 | latency cost 16.3% at 1/1, 2.12% at 1/16, -0.20% at 1/1024; 1/1024 adequate for high-volume services | Dapper tech report, §4.3 "Effect on production workloads", Table 2 and the text beside it |

Not proven: Dynamo's 15% is a node-load measure, used here for a partition-load trigger (the card now says "node's request
load"); WeChat's 20 ms is a production setting, not a derived optimum. Section names for Tail at Scale are the article's
unnumbered headings.

## Vendor documentation as a source kind (p45)

The "Source library" gap above is closed: `doc:<id>` is a third cite kind (SCHEMA.md "Vendor documentation"). A row of
`index.tsv` carries id, title, vendor, version, https URL, date accessed, the exact section, `authoritative_for` (card ids)
and the figure. `card-lint` checks the row's shape and the wiring: every cite resolves to a row, the row's cards cite it, and
no card outside the row cites it. Coverage rule, decided: a doc is covered by ONE live card named authoritative (books and
papers keep the 2-card rule, since their value is breadth; a doc is read for one number); never THIN; a superseded card does
not count; a Reversal-trigger cite counts for a doc (it does not for books and papers).

Counts of the top-25 reversal triggers carrying a `[cite:]`: before 5 of 25 (all papers), after 9 of 25 (5 papers, 5 docs; the
durability card takes 2 docs). The `[own:]`-only triggers fall from 20 to 16. The 16 left stay `[own:]` with their calibration
notes because no official page states their figure: I read the PostgreSQL, S3, DynamoDB, Redis, Aurora and Stripe
pages and found no vendor number for CDC slot lag (1 GB), analytics cut-off (1 TB / 10 M rows), lock-wait p99 (100 ms), index
drop share (1%), isolation abort share (5%), saga share (20%), substrate (10 services), batch interval, log-vs-queue, cache
admission filter, cache-consistency token (200 ms), cross-region mix, failover sync share, derived-data drift.
Newly sourced: idempotency-and-retries (24 h), hot-key-and-skew-mitigation (1,000 write units per partition; the 70% stays own),
durability-and-recovery (1 s; 3 x wal_writer_delay), leader-follower-read-consistency (100 ms; "usually much less than 100 ms" is a
typical value, not a limit, so it supports the return-to-replicas figure only loosely).

| card | cite | number | URL, section (page read 2026-12-12) |
|------|------|--------|-----------------------------------|
| idempotency-and-retries | doc:stripe-api-idempotent-requests | API v1 keys removed after at least 24 hours | https://docs.stripe.com/api/idempotent_requests, "Idempotent requests" |
| durability-and-recovery | doc:redis-persistence-appendfsync | appendfsync everysec: you may lose 1 second of data | https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/, "Append-only file" > "How durable is the append only file?" |
| durability-and-recovery | doc:postgres-async-commit | risk window is at most three times wal_writer_delay | https://www.postgresql.org/docs/current/wal-async-commit.html, "Asynchronous Commit" |
| hot-key-and-skew-mitigation | doc:dynamodb-partition-throughput | every partition: max 3,000 read units and 1,000 write units per second | https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/bp-partition-key-design.html, page intro (adaptive capacity note) |
| leader-follower-read-consistency | doc:aurora-replication-replica-lag | replica lag usually much less than 100 milliseconds | https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Replication.html, "Aurora Replicas" |

Not proven: the pages were fetched once with curl and the sentences located in the extracted text; vendors edit docs, so the
`accessed` date is the only version pin (Redis and PostgreSQL use `latest`/`current` URLs). The Stripe 24 h is a retention age
the vendor applies, used as a retry-horizon default; the DynamoDB figure is a per-partition design capacity for that product, and
the card's generic "partition capacity" now cites it as the example. Check the section and number again before a card leans on them.

## Second pass over the 16 (p51, 2026-12-12)

Result: 0 of the 16 newly sourced; the top-25 count stays 9 of 25 carrying a `[cite:]`, 16 `[own:]`. No `doc:` row and no card
text changed. Pages read in full this pass (curl, text extracted, searched for the figure or a number the trigger derives from):

| page | section read | what it states | why it does not source a trigger |
|------|--------------|----------------|----------------------------------|
| https://etcd.io/docs/v3.5/tuning/ | "Time parameters" | heartbeat about max(avg RTT) x 0.5-1.5; election timeout default 1000 ms | tunes etcd's own leader timeouts; says nothing about a 100 ms lock wait on a row lease (consensus-when-you-need-it) or a 150 ms region round trip |
| https://kubernetes.io/docs/setup/best-practices/cluster-large/ | page body | cluster limits (nodes, pods per node) | a product ceiling, not a "10 services" move-to-orchestrator point (deployment-substrate-choice) |
| https://debezium.io/documentation/reference/stable/connectors/postgresql.html | WAL disk-space notes | warns an unread slot retains WAL without bound; no byte figure | no 1 GB or any size threshold (change-data-capture) |
| https://www.postgresql.org/docs/current/transaction-iso.html | "Serializable Isolation Level" | applications must retry serialization failures; no abort share | no 5% (isolation-level-choice) |
| https://www.postgresql.org/docs/current/warm-standby.html | "Synchronous Replication" | sync commit waits for the standby; no latency share | no 20% (leader-failover-and-sync-replication) |

Left `[own:]` with their calibration notes: change-data-capture, oltp-vs-analytics-store, consensus-when-you-need-it,
multi-region-write-topology, index-and-access-path-choice, deployment-substrate-choice, batch-pipeline-design,
log-vs-queue-messaging, isolation-level-choice, cross-service-transactions, cache-sizing-and-admission,
cache-consistency-at-scale, stream-processing-semantics, leader-failover-and-sync-replication, cache-aside-and-invalidation,
derived-data-and-reprocessing. Most are the card author's own break-even arithmetic, which no vendor publishes; citing a page
for them would cite a page that lacks the figure.

Not proven: absence is from reading the five pages above plus the p45 list, not an exhaustive search; the "beyond the top 25"
extension was not done.
