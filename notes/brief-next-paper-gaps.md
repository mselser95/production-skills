# Paper-gap audit of prod-architect/cards (origin/master, 2026-12-07)

Method: parsed `index.tsv` (160 rows: 155 papers/RFCs, 5 `ddia2` chapters) and counted DISTINCT cards citing each id (`[cite:]` plus header `cite:`) from a detached worktree (removed). 176 card files. Canonical list is from my own knowledge; items I am not sure exist under that exact title/venue/year are marked "verify" and carry no details. Matching was by title/author, not id spelling.

## 1. Index by area (cards citing in parentheses; full table regenerable with the script idea above)
- both (23): controlling-queue-delay(2) crash-only(2) internet-scale-services(2) config-errors(2) end-to-end(5) firecracker(3) harvest-yield(3) hints(3) conway(2) hyperloglog(2) local-first(2) multi-tenant-saas(1) note-on-distributed-computing(2) tar-pit(2) sagas(2) scalability-but-cost(3) semver(2) simple-testing(3) SRE(2) tail-at-scale(6) modern-cloud-apps(2) wcag22(1) why-do-computers-stop(2)
- distributed (~84): see section 2 rows marked IN; counts range 1..6 (most 2-3; highest: tail-scale 6, kafka 5, mapreduce 5, cassandra 5, percolator-like incremental-processing 5, queues-databases 5, life-beyond-dist-txns 5, partial-synchrony 5)
- monolith/storage/db (~33): selinger(2) pillai(2) berenson(3) hellerstein-arch(3) aries(3) mud(2) bayer(2) c-store(2) parnas(3) delta-lake(2) LFS(2) monetdb-column(3) access-methods(2) duckdb(3) end-of-arch-era(2) feral(2) leis-optimizers(2) zobel(2) lakehouse(3) lsm(2) fekete(2) graefe-btree(3) morsel(2) oltp-looking-glass(4) schema-evolution(2) chaudhuri(2) seda(2) ssi-cahill(5) snowflake(2) bloom(2) ssi-postgres(3) comer(2) cascades(1) volcano(1) transaction-concept(1)

## 2. Canonical checklist (IN = id in index; MISSING; verify = unsure of exact title/venue)
Consensus/replication: Paxos made simple IN(paxos-made-simple); Paxos made live IN; Part-time parliament MISSING(verify exact title ok: Lamport 1998 TOCS); Raft IN; VR revisited IN (original VR 1988 MISSING); Zab / "Zab: high-performance broadcast" MISSING; ZooKeeper IN; chain replication IN; CRAQ MISSING; EPaxos ("There is more consensus in Egalitarian parliaments") MISSING; Flexible Paxos MISSING; PBFT IN; FLP IN; DLS partial synchrony IN; Chubby IN; Schneider SMR IN; Consensus on transaction commit IN; Fast Paxos/Mencius MISSING (lower value).
Time/ordering: Lamport clocks IN; vector clocks (Fidge/Mattern 1988-89) MISSING; dotted version vectors IN; HLC IN; Spanner IN; Chandy-Lamport IN; Consistent hashing IN.
Storage engines: LSM IN; B-tree (Bayer, Comer, Graefe) IN; ARIES IN; LFS IN; Bw-tree MISSING; WiscKey MISSING; RocksDB experience (verify: FAST 2021 "Evolution of development priorities in key-value stores serving large-scale applications" - verify); Dostoevsky/Monkey (verify); Bitcask MISSING; LevelDB none; RUM conjecture IN (designing-access-methods); FASTER/Faster (verify).
Transactions/isolation: Gray granularity of locks MISSING (verify exact title/year: "Granularity of locks and degrees of consistency", 1976); transaction concept IN; critique ANSI IN; SI-serializable Fekete IN; Cahill SSI IN; PG SSI IN; Percolator IN (large-scale-incremental-processing); Calvin IN; FoundationDB IN; Spanner IN; CockroachDB IN; Aurora IN; TiDB IN; HAT IN; Elle IN; Megastore IN; F1 IN; Optimistic CC (Kung-Robinson 1981) MISSING; Adya isolation thesis/"Generalized isolation level definitions" MISSING (verify); Hekaton/MVCC "empirical evaluation of in-memory MVCC" (Wu, VLDB 2017) verify; H-Store/"end of architectural era" IN; Aurora Multi-master/Aurora serverless verify; Detock/"Calvin"-descendants skip; "Strong consistency without Paxos" skip.
Distributed stores: GFS IN; Bigtable IN; Dynamo IN; Cassandra IN; PNUTS MISSING; Megastore IN; Haystack ("Finding a needle in Haystack") MISSING; f4 MISSING; Ceph MISSING; CRUSH MISSING; WAS IN; DynamoDB IN; Mesa/Napa IN; Anna IN; Scatter (verify); Colossus no primary paper (verify, do not add); Monarch/Gorilla IN; HBase no primary paper.
Batch/stream: MapReduce IN; Dryad MISSING; Spark RDD IN; D-Streams IN; FlumeJava MISSING; MillWheel IN; Dataflow model IN; Kafka IN; Flink (Carbone) IN; ABS snapshots IN; Naiad MISSING; Storm MISSING (SIGMOD 2014 "Storm @Twitter" verify); Heron MISSING (verify exact); Samza (verify "Samza: stateful scalable stream processing at LinkedIn" VLDB 2017); Pregel IN; Databus IN; Drill/Dremel IN; Spark SQL MISSING (verify).
Scheduling/clusters: Borg ("Large-scale cluster management at Google with Borg") MISSING as primary; Omega IN only via lessons paper (borg-omega-kubernetes) + Verma IN(large-scale-cluster-management is the Borg paper: IN); Omega ("Omega: flexible, scalable schedulers") MISSING; Mesos IN; Kubernetes lessons IN; Autopilot IN; Sparrow MISSING; Firmament MISSING; YARN verify; Slicer IN; Hadoop YARN verify.
Caching/CDN: memcache at scale IN; TAO IN; TinyLFU IN; ARC MISSING; LIRS MISSING; Maglev IN; consistent hashing IN; jump hash IN (fast-minimal-memory-consistent); power of two choices IN; RFC9111/5861 IN; Caffeine/W-TinyLFU no extra; "Cache is king"/CliqueMap verify.
Consistency theory: CAP conjecture IN; CAP twelve years IN; PACELC IN (consistency-tradeoffs-modern-distributed); linearizability IN; CRDT IN; Bayou IN; COPS IN; session guarantees IN; eventual-consistency surveys: Vogels "Eventually consistent" MISSING (verify CACM 2009); PBS ("Probabilistically bounded staleness") MISSING; Bailis "Eventual consistency today" verify; Viotti-Vukolic consistency survey verify; Herlihy-Wing IN; Burckhardt "Replicated data types" verify.
Fault tolerance/ops: end-to-end IN; crash-only IN; fail-stutter MISSING (verify: Arpaci-Dusseau, HotOS 2001); simple testing IN; metastable IN; tail at scale IN; Hamilton IN; chaos IN; Dapper IN; Canopy MISSING; gray failure IN; harvest/yield IN; Jim Gray why computers stop IN; "Understanding network failures"/Bailis-Kingsbury "Network is reliable" verify; "Metastable Failures in the Wild" verify (OSDI 2022); Brooker "Timeouts, retries" no paper; "Fail-slow at scale" verify; Hystrix none; "Using lightweight formal methods to validate a key-value storage node in S3" verify / "Use of formal methods at Amazon" verify.
Architecture/monoliths: Parnas IN; hints IN; tar pit IN; Conway IN; Mud IN; Note on distributed computing IN; Towards modern development IN; "Worse is better" MISSING (essay, not a paper; verify citable primary); Dijkstra THE multiprogramming/layered design MISSING (verify); Brooks "No silver bullet" MISSING (verify); Amazon Prime Video/Segment retrospectives: skip, no primary peer-reviewed source (blog posts); "Microservices: yesterday, today, tomorrow" verify; "Microservices: a language-based approach" skip; "From monolith to microservices" (Taibi) verify.
Security design: Saltzer-Schroeder IN; Zanzibar IN; BeyondCorp IN; Capsicum/macaroons verify; "Why Google stores billions of lines in a single repo" verify (not security).
Data mgmt at large: One size fits all (Stonebraker-Cetintemel 2005) MISSING (verify exact title/ICDE 2005); end of arch era IN; Lambda/Kappa: Kreps "Questioning the Lambda Architecture" MISSING (web article, verify); Dremel IN x2; Snowflake IN; Delta IN; Lakehouse IN; Iceberg MISSING (no canonical paper, verify); Hudi verify; C-Store IN; MonetDB/X100 ("Super-scalar RAM-CPU cache compression" / "MonetDB/X100: hyper-pipelining") MISSING (verify exact); Volcano (extensible) IN; Volcano exchange ("Encapsulation of parallelism in Volcano") MISSING; Cascades IN; Selinger IN; Leis IN; Morsel IN; DuckDB IN; Parquet/ORC no paper; "Photon" verify; "Spanner: becoming a SQL system" verify; Bloom IN; LogLog IN.
Serverless/modern: Firecracker IN; durable-functions IN; "Serverless computing: one step forward, two steps back" MISSING; "Cloud programming simplified: a Berkeley view on serverless" MISSING; "Occupy the cloud" verify; Millions of tiny databases IN; AWS Lambda "On-demand container loading" IN; "Formal foundations of serverless" skip.

## 3. Counts
Canonical items checked: ~175 line items. IN index: ~100 (matched by title/author). MISSING (confident): 38. verify (unsure, not asserted): ~24. Per-area MISSING highs: consensus 6, storage 5, transactions 3, stores 5, streams 5, scheduling 3, caching 2.

## 4. Top 30 MISSING ranked by architect-decision dependence, with proposed home
1. CRAQ: second home in chain-replication card, choose-bullet "reads from any replica in chain"; or new card replication-read-scaling-strong-consistency.
2. EPaxos: new decision card consensus-leaderless-vs-leader (WAN latency, conflict rate); relates paxos/raft cards.
3. Flexible Paxos: backs consensus quorum-sizing bullet in raft/paxos cards (quorum intersection not majority); new card quorum-size-choice.
4. Zab: second home for zookeeper card (primary-order broadcast vs Paxos) ordering bullet.
5. Part-time parliament (original Paxos): thin value; only as supplement in paxos-made-simple card. Low.
6. Vector clocks (Fidge/Mattern): back dotted-version-vectors / dynamo conflict bullet "choose version vectors over wall-clock LWW".
7. PBS: backs eventual-consistency staleness quantification; new card quorum-tuning-staleness (N,R,W bullets of dynamo/cassandra).
8. Borg (as primary: it is IN as large-scale-cluster-management; Omega paper MISSING): Omega backs scheduler-architecture card (monolithic vs shared-state vs two-level; mesos IN) -> new card cluster-scheduler-topology.
9. Sparrow: same card, decentralized scheduling for short tasks / tail latency.
10. Gray granularity of locks: backs lock-granularity/intent-locks bullet in transaction-unit card or aries card; new card lock-granularity-choice.
11. Optimistic CC (Kung-Robinson): backs occ-vs-locking bullet in ssi/calvin/foundationdb cards; new card concurrency-control-style.
12. Bw-tree: new card latch-free-index-choice; second home for btree/lsm cards.
13. WiscKey: backs lsm-compaction-strategy-choice (key/value separation bullet; ddia2:ch04 thin there).
14. PNUTS: new card per-record-timeline-consistency/geo-replication; related dynamo/cops.
15. Haystack: second home for blob-and-object-storage card (small-object metadata overhead) with GFS.
16. f4: same card, warm-storage erasure-coding tiering bullet.
17. Ceph/CRUSH: blob-and-object-storage placement bullet; new card data-placement-algorithm (relates consistent-hashing, maglev).
18. Dryad / FlumeJava: batch-dag-vs-mapreduce card; FlumeJava backs pipeline-fusion bullet in dataflow-model card.
19. Naiad: second home for stream state/iteration in millwheel/flink cards; low-medium.
20. Storm/Heron or Samza (verify): stream-processing delivery-guarantee bullet in kafka/flink cards.
21. ARC: cache-sizing-and-admission card (tinylfu thin) — eviction policy adaptivity bullet.
22. LIRS: same card; scan-resistance bullet.
23. "One size fits all" (verify): backs polyglot-persistence / store-choice cards; ddia ch03 neighbours.
24. Kreps Lambda article (verify): batch-vs-stream architecture card; backs kappa choice.
25. Vogels "Eventually consistent" (verify): backs session-guarantees/dynamo consistency-choice bullet.
26. Fail-stutter (verify): backs gray-failure card slow-not-dead bullet.
27. Canopy: second home for dapper card (tracing derived metrics bullet).
28. Serverless: one step forward / Cloud programming simplified: backs serverless-state card; second home for firecracker, durable-functions (thin).
29. MonetDB/X100 (verify): backs columnar-execution choice with c-store/morsel cards.
30. Volcano exchange parallelism (verify): second home for volcano-optimizer-generator (thin) parallel plan bullet.
Not worth adding: worse-is-better, Prime Video/Segment retrospectives (no primary peer-reviewed source).

## 5. Thin sources (exactly one citing card)
Cites: ddia2:ch04 -> lsm-compaction-strategy-choice; multi-tenant-databases-saas -> multi-tenancy-data-isolation; wcag22 -> design-token-and-theme-contract; durable-functions -> durable-workflow-execution; flighttracker -> cache-consistency-at-scale; google-file-system -> blob-and-object-storage; holistic-configuration-management-facebook -> configuration-and-safe-rollout; quic-transport-protocol -> transport-and-rpc-choice; tinylfu -> cache-sizing-and-admission; zanzibar -> authorization-model-choice; cascades -> declarative-queries-and-optimizer-search; transaction-concept -> transaction-unit-and-savepoints; volcano-optimizer-generator -> optimizer-search-and-extensibility. (13 total; no other source has fewer than 2.)
Honest second homes (judged from titles/topics, not re-read; confirm the claim exists in the paper before citing):
- google-file-system: 2nd home = chain-replication or windows-azure-storage cards? weak; better a "storage layer: large files, single master" bullet in bigtable-adjacent card. Verify.
- tinylfu: 2nd home = a TAO/memcache card only if it states admission; otherwise none.
- cascades / volcano: each other's cards plus access-path-selection; they are the same topic, so a second card would be near-duplicate: no honest second home unless a new "parallel plan" card exists.
- zanzibar: could back a consistency bullet (new-enemy problem uses snapshot reads/zookies) in a Spanner or session-guarantees card: honest.
- durable-functions: saga/ idempotency cards (sagas, idempotence-not-medical-condition): honest, replay/determinism constraint.
- transaction-concept: sagas card (long-lived transaction contrast) honest.
- quic, wcag22, multi-tenant, flighttracker, holistic-config, ddia2:ch04: no honest second home identified without reading the cards.
Count with plausible second homes: 4 (zanzibar, durable-functions, transaction-concept, GFS). Unconfirmed: all.

## 6. ddia2 chapters in index (only these exist; do not guess others)
ch01 3 cards (6 mentions); ch02 7 cards (11); ch03 5 (9); ch04 1 (3); ch14 2 (7). Chapters ch05-ch13 have no rows: either not yet confirmed or not yet added (the index header says "only confirmed chapters listed").

## Not determined
Whether "borg" paper is IN as the large-scale-cluster-management row (authors Verma, 2015 matches Borg): assumed yes. The "id" for Percolator is large-scale-incremental-processing (Peng 2010): matched by authors. Card content was not read, so second homes in section 5 are proposals. "verify" items are unchecked against any bibliography; no network lookup done.
