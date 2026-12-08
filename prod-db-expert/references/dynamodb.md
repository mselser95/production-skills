# Amazon DynamoDB (secondary engine)

Same procedure as `SKILL.md`: evidence, one primary cause, cheapest fix, proof. Do not transplant SQL advice: there is no planner, no join, no ad hoc filter, and the table IS the access pattern. Three tags below: `seen:` = produced on the module's pinned emulator (DynamoDB Local 3.3.2, in memory, one container, no published port), counts exact; `doc:` = from the AWS DynamoDB developer guide, not run; `module:` = what `db-dynamodb` ships. The emulator is NOT the service: it did not throttle, and it reported transaction cost wrongly (below). Everything that depends on throttling, partitions, scaling, TTL timing, stream timing or index propagation is documentation only until someone reads the real metrics.

## What the module ships (db-dynamodb)

`module:` a DESIGN-AND-CONTRACT template, not a service. `prod-new/modules/db-dynamodb/dynamodb/schemas/orders.table.json` defines ONE table (`app_orders`, on-demand billing, `PK`/`SK` strings, one GSI `gsi1_order_id` projecting `status`, TTL on `expires_at` for idempotency items only, point-in-time recovery and deletion protection on). `access/patterns.json` lists six access patterns (A1 `GetItem`, A2 `Query` newest first, A3 `Query` on the GSI, A4 `GetItem`, A5 `TransactWriteItems` with an idempotency token, A6 `UpdateItem`); a gate holds code to them and refuses a `Scan` in application paths. `iam/` has three least-privilege policies (app, migrator, offline job), `migrations/` a ledgered migrator, `observability/RUNBOOK.md` one section per alert, `cloud-metrics.txt` the service-side metric names it could not run (`aws_dynamodb_throttled_requests_sum`, `aws_dynamodb_consumed_read_capacity_units_sum`, `aws_dynamodb_write_throttle_events_sum` and others), `contract-metrics.txt` the client-side counters a service must export (`dynamodb_client_throttled_total`, `dynamodb_client_retries_total`, `dynamodb_client_conditional_check_failures_total`). The emulator client refuses every host except the compose service and loopback, so there is no way to read a real table from here.

## Model from the access patterns, not from the entities

1. List every read and write with its key, its sort, its frequency and its consistency need. If a pattern is not on the list the design does not serve it; a new pattern is a design change, not a query.
2. One partition key value must be bound by equality in every `Query`; the sort key then supports `=`, ranges and `begins_with`. `module:` the order table puts orders and the profile of one customer under `PK = CUSTOMER#<id>` and uses a time-sortable id in `SK`, so "newest first" is one `Query` with `ScanIndexForward = false`.
3. Key choice: high cardinality, evenly requested. A date, a status or a counter as the partition key makes one hot partition (`doc:` throughput is limited per partition, read the "burst and adaptive capacity" and "warm throughput" pages for the numbers of the day; they were not captured here). Fix a hot key by write sharding (a suffix `0..N-1`, queried as N parallel `Query` calls and merged) and say that it moves cost to the reader.
4. Sparse indexes: `doc:` an item without the index key attributes is not in the index; that is a feature (index only the items that carry the attribute).

## Evidence: read the capacity a request really used

Never advise from the data model alone. Ask for the request (operation, table, index, key condition, filter, `Limit`, `ConsistentRead`) and its `ConsumedCapacity` (`ReturnConsumedCapacity = TOTAL`, or `INDEXES` for the per-index split), plus `ScannedCount` against `Count` for reads. On the service the sources are the client metrics (`module:` `dynamodb_client_*`), CloudWatch consumed and provisioned capacity, throttled requests and the per-index write throttle event series (the names are in `cloud-metrics.txt`). Without them: `cannot conclude: missing consumed-capacity or throttle series`.

Seen, a table with a GSI (`KEYS_ONLY`) and an LSI, on-demand, 10 KB items:

| Request | Result |
|---|---|
| `GetItem`, 3 KB item, strongly consistent / eventually consistent | 1.0 / 0.5 RCU |
| `GetItem`, 5 KB item, strong / eventual | 2.0 / 1.0 RCU |
| `Query`, 300 items of 10 KB under one partition key, eventual, 3 pages | 367.5 RCU in total; page size capped near 1 MB |
| the same `Query` with `FilterExpression kind = even` | `Count` 150, `ScannedCount` 300, 367.5 RCU: the filter saves NO read cost |
| `Scan` of the whole table (600 items) with the same filter | `Count` 150, `ScannedCount` 607, 737 RCU, 6 pages |
| `Query` with `Limit = 5` | 5 items, 6.5 RCU, a `LastEvaluatedKey` returned |
| `PutItem` with items of about 0.5, 1.0, 1.1 and 2.1 KB | 1, 1, 2, 3 WCU |
| `PutItem` of a 399 KB item / a 400 KB one | 400 WCU / rejected ("Item size has exceeded the maximum allowed size") |
| `PutItem` with the GSI key and the LSI sort attribute present, `INDEXES` | 3 WCU: table 1, LSI 1, GSI 1 |
| `UpdateItem` that CHANGES the GSI key attribute | 4 WCU: table 1, LSI 1, GSI 2 (delete the old index item, put the new one) |
| `Query` on the GSI, eventual | 0.5 RCU charged to the index; the base table 0; only the projected keys come back |
| `Query` on the GSI with `ConsistentRead` | rejected: a GSI cannot serve a consistent read |

## The arithmetic (worked)

`doc:` one RCU is one strongly consistent read per second of up to 4 KB, or two eventually consistent ones; a transactional read costs two; one WCU is one write per second of up to 1 KB; sizes round UP per item for point reads and writes. Examples that match the numbers above:
- 80 strongly consistent reads per second of 3 KB items: each is one 4 KB unit, so 80 RCU; eventually consistent: 40 RCU.
- 100 writes per second of 512-byte items: each rounds to one WCU, so 100 WCU; at 1.5 KB each costs 2, so 200.
- A `Query` is charged on the SUM of the sizes it reads, rounded up once: 8 items of 2,000 bytes eventually consistent is 16,000 bytes, 4 units strong, 2 RCU eventual (the guide's own GSI example gives the same 2). Reading a 3 MB partition costs the same whatever the filter returns (seen: 367.5 RCU).
- Index writes add: a table with the item in the GSI and an LSI pays 3 WCU for a 1 KB write; changing an indexed key attribute pays the index twice.
- Transactions: `doc:` every item is charged twice (prepare and commit), also when the transaction is cancelled, and a cancelled call still consumes it. The guide's example: three 500-byte items per second need 6 WCU. SEEN, a trap: the emulator reported 2.0 capacity units for a transaction of 100 small puts, where the documented cost is 200 WCU. Do not use the emulator for transaction cost; use the arithmetic.

## Capacity modes and throttling

- `doc:` on-demand is the default recommendation and prices per request; provisioned charges for the capacity you set (with auto scaling targeting a utilisation, 70 percent recommended by the guide, reacting after consumption crosses the target for two consecutive minutes); switching from provisioned to on-demand is limited to four times in a rolling 24 hours (checked against the current "switching capacity modes" page; the other direction is not limited there). A default account quota of 40,000 read and write units per table applies and can be raised. `module:` the table file states the rule it applies: stay on-demand until traffic is known, and consider provisioned only when the steady rate is predictable for weeks and the saving pays for the throttling risk; it also states that on-demand still throttles past per-partition limits and past twice the previous peak within 30 minutes (the module's statement; verify the figure on the current "on-demand" page).
- Throttling is per partition and per index: a GSI's write capacity must cover the table's write rate or table writes throttle (`doc:`, "Provisioned throughput considerations for GSIs"). A hot partition throttles while the table-level consumed capacity looks low: compare the throttle series with consumed against provisioned, then ask which key.
- Seen: a provisioned table with 1 WCU accepted 60 immediate 900-byte writes with zero throttles. The emulator does not enforce throughput; a green local test says nothing about throttling.
- Cheapest fixes in order: fix the key or the pattern (a `Scan` replaced by a `Query`, a hot key sharded), project fewer attributes into the GSI, batch only where order and atomicity do not matter, then raise capacity or change mode. Retrying throttled calls is a client-side budget (`module:` `bootstrap/retry.py`, and it never re-sends an uncertain write blindly): more retries on a throttled hot key only add load.

## Query versus Scan, pagination

- `Query` needs the partition key; `Scan` reads everything and is charged for everything it reads. A `FilterExpression` runs after the read: seen, same cost with and without it. Fix a filtered `Query` by moving the filter attribute into the sort key or an index key.
- A page ends at about 1 MB of data read or at `Limit`, whichever is first; `LastEvaluatedKey` present means "more", its absence means done; an empty page with a `LastEvaluatedKey` is normal under a filter. Loop on the key, never on `Count`. `module:` pattern A2 pins this with a test that every item is returned exactly once.
- Parallel `Scan` segments split a full read across workers; it multiplies the consumed rate, so run it off-peak against provisioned capacity you can spare (`module:` an offline-job policy exists for this).

## Secondary indexes

| | GSI | LSI |
|---|---|---|
| Key | any partition key, optional sort key | same partition key as the table, a different sort key |
| Consistency | eventually consistent only (seen: `ConsistentRead` rejected); `doc:` propagation is asynchronous, normally a fraction of a second, longer in rare failures | `doc:` can serve strongly consistent reads |
| Capacity | its own (provisioned: set separately; on-demand: inherits the mode) | `doc:` part of the table's workload; reading an attribute that is not projected fetches the WHOLE base item and charges it |
| Can be added later | yes (`doc:` the build can throttle base writes if the GSI's write capacity is short) | no: only at table creation |
| Size | no item-collection cap | `doc:` 10 GB per partition-key value counting the table and all its LSIs; past it writes that grow the collection fail with `ItemCollectionSizeLimitExceededException` (`ReturnItemCollectionMetrics = SIZE` on writes shows the size); up to five LSIs per table |

A GSI read can return stale data right after a write (`module:` pattern A3 asserts "never read your writes"): never put a read-then-write decision on a GSI. Project only what the query needs: every projected attribute is paid on each write and in storage (`doc:` 100 bytes of overhead per index item).

## Writes: conditions, transactions, batches

- Make every write that must not overwrite a condition expression (`attribute_not_exists(PK)`, a version attribute); a failed condition is `ConditionalCheckFailedException`, counted by `dynamodb_client_conditional_check_failures_total` (`module:`). A high count is contention or a duplicate delivery, not an outage.
- `TransactWriteItems` / `TransactGetItems`: seen, 100 items per call (a 101st is rejected), the same item twice in one transaction is rejected, a failed condition returns `TransactionCanceledException` with a reason per item in request order (`ConditionalCheckFailed` for the failing one and `None` for the others). `doc:` also a 4 MB aggregate cap, serializable isolation against single-item operations and between transactions but only read-committed against `Query`, `Scan` and `BatchGetItem` as a whole, an idempotency token valid for 10 minutes after the call ends (a changed request with the same token fails), no support through indexes, and no cross-Region atomicity in global tables. A conflicting transaction is cancelled, not queued: expect `TransactionCanceledException` under contention on one item (keep hot counters out of transactions or give them their own item). `module:` pattern A5 uses a token item with TTL for exactly the 10-minute-or-longer dedup the client needs.
- `BatchWriteItem`: seen, more than 25 items is rejected; items can fail independently: read `UnprocessedItems` and retry only those, with backoff. A batch is not a transaction.
- Item size limit 400 KB including attribute names (seen at 399 vs 400 KB): large values belong in object storage with a pointer in the item.

## TTL and streams

- TTL: `doc:` the attribute must be a Number holding epoch SECONDS; expired items are deleted in the background, typically within days, and meanwhile remain readable, so a read that must not see expired data adds a filter on the attribute; TTL deletes consume no write capacity and appear in a stream as service deletions. Seen only that the emulator accepts the setting and an expired item was still readable five seconds later: timing is not proven. `module:` only the idempotency items carry the attribute.
- Streams: `doc:` records live 24 hours; per-item order is guaranteed, not per partition or per table; shards split with write volume and a parent must be processed before its child; a view type (`KEYS_ONLY`, `NEW_IMAGE`, `OLD_IMAGE`, `NEW_AND_OLD_IMAGES`) cannot be edited without recreating the stream; consumers must tolerate redelivery on their side and not assume transaction atomicity across records. Seen only that the emulator accepts enabling a stream.

## Output and what was not run

Findings as in `SKILL.md` step 6, with the request, the consumed capacity or throttle series quoted, the cheapest rung (pattern or key first, capacity last), and rollback (an index can be deleted; a key schema cannot be changed in place: `module:` the converge step refuses a key-schema change, the answer is a new table and a migration). Not run: the real service, throttling, partition splits, on-demand scaling, GSI propagation delay, TTL deletion timing, stream consumers, global tables, backups and point-in-time recovery, DAX. Say so.
