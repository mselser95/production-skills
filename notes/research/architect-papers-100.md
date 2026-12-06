# prod-architect reading list (research notes, 2026-12-06)

Legend. url: a URL seen in a page I fetched or a search result this session (V = verified-seen) or `unverified`. Lists: DDIA = ept/ddia-references chapter file (1st ed.); MIT = 6.5840/6.824 schedule page; CMU = 15-721 Spring 2024 schedule; PT = the-paper-trail "distributed systems theory" post; AWS = theanalyst/awesome-distributed-systems. NOT retrieved (so no membership claimed): Red Book 5th ed. list (redbook.io reset the connection, the KTH PDF is compressed), papers-we-love (only directory names read: caching, datastores, distributed_systems, data_replication, faults_and_verification, testing, security, ...), CMU 15-445 (page gives textbook chapters only). Entries marked `RB?` are Red Book membership from memory, unchecked.
Venue/year come from my knowledge unless a search result confirmed them (confirmed: Aurora, FoundationDB, CockroachDB, TinyLFU, Flink, TAO, Simple Testing, Metastable, Borg/Omega/K8s, Delta Lake, Saltzer-Schroeder, Prime Video).

## A. Storage engines and indexing (11)
| # | title | authors | year | venue | url | lists | decision it informs |
|1|Organization and Maintenance of Large Ordered Indices|Bayer, McCreight|1970|Acta Informatica (tech report form)|https://apps.dtic.mil/sti/citations/AD0712079 (V, via DDIA)|DDIA ch3|B-tree as the default read-optimised index|
|2|The Ubiquitous B-Tree|Comer|1979|ACM Computing Surveys|https://carlosproal.com/ir/papers/p121-comer.pdf (V)|DDIA ch3|B-tree variants, page layout|
|3|The Log-Structured Merge-Tree (LSM-Tree)|O'Neil, Cheng, Gawlick, O'Neil|1996|Acta Informatica|http://www.cs.umb.edu/~poneil/lsmtree.pdf (V)|DDIA ch3|write-heavy store: LSM vs B-tree|
|4|The Design and Implementation of a Log-Structured File System|Rosenblum, Ousterhout|1992|ACM TOCS|http://research.cs.wisc.edu/areas/os/Qual/papers/lfs.pdf (V)|DDIA ch3|append-only + compaction cost model|
|5|ARIES: A Transaction Recovery Method Supporting Fine-Granularity Locking|Mohan, Haderle, Lindsay, Pirahesh, Schwarz|1992|ACM TODS|unverified (ARIES/IM variant seen: http://www.ics.uci.edu/~cs223/papers/p371-mohan.pdf)|DDIA ch3 (IM), RB?|WAL, redo/undo, crash recovery design|
|6|Designing Access Methods: The RUM Conjecture|Athanassoulis et al.|2016|EDBT|http://openproceedings.org/2016/conf/edbt/paper-12.pdf (V)|DDIA ch3|read/update/memory trade-off when choosing an index|
|7|Modern B-Tree Techniques|Graefe|2011|Foundations and Trends in Databases|citeseerx doi 0b19f413ffb5bc68b43f3bd05a97c282a7c6d6ab (V, via DDIA)|DDIA ch3|production B-tree concerns (latching, compression)|
|8|Architecture of a Database System|Hellerstein, Stonebraker, Hamilton|2007|Foundations and Trends in Databases|https://dsf.berkeley.edu/papers/fntdb07-architecture.pdf (V)|DDIA ch7, RB|process model, buffer pool, lock manager: a map of a single-node DBMS|
|9|OLTP Through the Looking Glass, and What We Found There|Harizopoulos, Abadi, Madden, Stonebraker|2008|SIGMOD|http://hstore.cs.brown.edu/papers/hstore-lookingglass.pdf (V)|DDIA ch3|where a classic RDBMS spends its time|
|10|Space/Time Trade-offs in Hash Coding with Allowable Errors|Bloom|1970|CACM|https://people.cs.umass.edu/~emery/classes/cmpsci691st/readings/Misc/p422-bloom.pdf (V)|DDIA ch3|probabilistic filters in front of LSM/caches|
|11|The End of an Architectural Era (It's Time for a Complete Rewrite)|Stonebraker et al.|2007|VLDB|http://nms.csail.mit.edu/~stavros/pubs/hstore.pdf (V)|DDIA ch3, ch7; RB?|one-size-fits-all is dead: specialised engines|

## B. Transactions and isolation (15)
|12|A Critique of ANSI SQL Isolation Levels|Berenson et al.|1995|SIGMOD|https://www.microsoft.com/en-us/research/wp-content/uploads/2016/02/tr-95-51.pdf (V)|DDIA ch7, RB?|which isolation name means what; snapshot isolation anomalies|
|13|Granularity of Locks and Degrees of Consistency in a Shared Data Base|Gray, Lorie, Putzolu, Traiger|1976|IFIP / IBM RJ|https://citeseerx.ist.psu.edu/pdf/e127f0a6a912bb9150ecfe03c0ebf7fbc289a023 (V)|DDIA ch7|lock hierarchy, degrees of isolation|
|14|The Notions of Consistency and Predicate Locks in a Database System|Eswaran, Gray, Lorie, Traiger|1976|CACM|research.microsoft.com Gray PDF (V, long URL in DDIA ch7 file)|DDIA ch7|serializability, phantoms|
|15|The Transaction Concept: Virtues and Limitations|Gray|1981|VLDB|http://jimgray.azurewebsites.net/papers/thetransactionconcept.pdf (V)|DDIA ch9|what ACID promises and where it stops|
|16|Making Snapshot Isolation Serializable|Fekete, Liarokapis, O'Neil, O'Neil, Shasha|2005|ACM TODS|https://www.cse.iitb.ac.in/infolab/Data/Courses/CS632/2009/Papers/p492-fekete.pdf (V)|DDIA ch7|write skew; dangerous structures|
|17|Serializable Isolation for Snapshot Databases|Cahill, Röhm, Fekete|2008|SIGMOD|https://web.archive.org/web/20200709144151/https://cs.nyu.edu/courses/Fall12/CSCI-GA.2434-001/p729-cahill.pdf (V)|DDIA ch7|SSI: serializability without read locks|
|18|Serializable Snapshot Isolation in PostgreSQL|Ports, Grittner|2012|VLDB|http://drkp.net/papers/ssi-vldb12.pdf (V)|DDIA ch7|SSI in a real engine|
|19|Weak Consistency: A Generalized Theory and Optimistic Implementations (thesis)|Adya|1999|MIT PhD|http://pmg.csail.mit.edu/papers/adya-phd.pdf (V)|DDIA ch7|implementation-independent isolation definitions|
|20|Calvin: Fast Distributed Transactions for Partitioned Database Systems|Thomson et al.|2012|SIGMOD|http://cs.yale.edu/homes/thomson/publications/calvin-sigmod12.pdf (V)|DDIA ch9|deterministic ordering instead of 2PC|
|21|Spanner: Google's Globally-Distributed Database (also TrueTime)|Corbett et al.|2012|OSDI|https://research.google/pubs/pub39966/ (V); MIT pdf papers/spanner.pdf (V)|MIT, DDIA ch8, AWS, PT|external consistency via bounded clock uncertainty|
|22|Large-scale Incremental Processing Using Distributed Transactions and Notifications (Percolator)|Peng, Dabek|2010|OSDI|https://www.usenix.org/legacy/event/osdi10/tech/full_papers/Peng.pdf (V)|DDIA ch10|snapshot-isolation transactions on a plain KV store|
|23|Life Beyond Distributed Transactions: An Apostate's Opinion|Helland|2007|CIDR|http://www.ics.uci.edu/~cs223/papers/cidr07p15.pdf (V)|DDIA ch9, PT|entity-scoped transactions; design for no cross-partition txn|
|24|Sagas|Garcia-Molina, Salem|1987|SIGMOD|http://www.cs.cornell.edu/andru/cs711/2002fa/reading/sagas.pdf (V)|DDIA ch9|long-running workflows with compensation|
|25|Highly Available Transactions: Virtues and Limitations|Bailis et al.|2014|VLDB|http://arxiv.org/pdf/1302.0309.pdf (V)|DDIA ch5, ch7|which isolation levels survive partitions|
|26|Consensus on Transaction Commit|Gray, Lamport|2006|ACM TODS|http://db.cs.berkeley.edu/cs286/papers/paxoscommit-tods2006.pdf (V)|DDIA ch9|non-blocking atomic commit via Paxos|

## C. Replication and consensus (17)
|27|The Part-Time Parliament|Lamport|1998|ACM TOCS|https://www.microsoft.com/en-us/research/publication/part-time-parliament/ (V)|DDIA ch9, PT|original Paxos|
|28|Paxos Made Simple|Lamport|2001|ACM SIGACT News|https://www.microsoft.com/en-us/research/publication/paxos-made-simple/ (V)|MIT, DDIA ch9, PT|single-decree Paxos in prose|
|29|Paxos Made Live: An Engineering Perspective|Chandra, Griesemer, Redstone|2007|PODC|http://www.read.seas.harvard.edu/~kohler/class/08w-dsi/chandra07paxos.pdf (V)|DDIA ch9, PT, AWS|gap between the proof and a production system|
|30|In Search of an Understandable Consensus Algorithm (Raft)|Ongaro, Ousterhout|2014|USENIX ATC|https://www.usenix.org/system/files/conference/atc14/atc14-paper-ongaro.pdf (V)|MIT, DDIA ch9, AWS|default replicated-log choice|
|31|Viewstamped Replication: A New Primary Copy Method|Oki, Liskov|1988|PODC|http://www.cs.princeton.edu/courses/archive/fall11/cos518/papers/viewstamped.pdf (V)|DDIA ch9|primary-backup with view changes (pre-Paxos)|
|32|Viewstamped Replication Revisited|Liskov, Cowling|2012|MIT tech report|http://pmg.csail.mit.edu/papers/vr-revisited.pdf (V)|DDIA ch9|VR as a clearer alternative to Raft/Paxos|
|33|Zab: High-performance broadcast for primary-backup systems|Junqueira, Reed, Serafini|2011|DSN|https://web.archive.org/web/20220419064903/https://marcoserafini.github.io/papers/zab.pdf (V)|DDIA ch9|total-order broadcast under ZooKeeper|
|34|ZooKeeper: Wait-free coordination for Internet-scale systems|Hunt, Konar, Junqueira, Reed|2010|USENIX ATC|MIT papers/zookeeper.pdf (V relative link on pdos.csail.mit.edu/6.824)|MIT, DDIA ch9|coordination service API, not a library to rewrite|
|35|The Chubby lock service for loosely-coupled distributed systems|Burrows|2006|OSDI|https://research.google/pubs/pub27897/ (V)|DDIA ch9, AWS, PT|leases/locks as a service|
|36|Chain Replication for Supporting High Throughput and Availability|van Renesse, Schneider|2004|OSDI|http://static.usenix.org/legacy/events/osdi04/tech/full_papers/renesse/renesse.pdf (V)|MIT, DDIA ch5, ch9|strong consistency with simple structure|
|37|Object Storage on CRAQ|Terrace, Freedman|2009|USENIX ATC|https://www.usenix.org/legacy/event/usenix09/tech/full_papers/terrace/terrace.pdf (V)|DDIA ch5, PT|read scaling on a chain|
|38|A Comprehensive Study of Convergent and Commutative Replicated Data Types (CRDTs)|Shapiro, Preguiça, Baquero, Zawirski|2011|INRIA RR-7506/7687|http://hal.inria.fr/inria-00555588/ (V)|DDIA ch5, AWS|merge-by-construction for multi-leader/offline|
|39|Impossibility of Distributed Consensus with One Faulty Process (FLP)|Fischer, Lynch, Paterson|1985|JACM|https://groups.csail.mit.edu/tds/papers/Lynch/jacm85.pdf (V)|DDIA ch9, PT, AWS|why timeouts/failure detectors are unavoidable|
|40|Consensus in the Presence of Partial Synchrony|Dwork, Lynch, Stockmeyer|1988|JACM|https://dl.acm.org/doi/10.1145/42282.42283 (V)|DDIA ch8, ch9|the timing model real systems assume|
|41|Unreliable Failure Detectors for Reliable Distributed Systems|Chandra, Toueg|1996|JACM|http://courses.csail.mit.edu/6.852/08/papers/CT96-JACM.pdf (V)|DDIA ch9, PT|failure detection as a separate module|
|42|Implementing Fault-Tolerant Services Using the State Machine Approach|Schneider|1990|ACM CSUR|http://www.cs.cornell.edu/fbs/publications/smsurvey.pdf (V)|DDIA ch9|replicated state machines as the template|
|43|Practical Byzantine Fault Tolerance|Castro, Liskov|1999|OSDI|MIT papers/castro-practicalbft.pdf (V); http://pmg.csail.mit.edu/papers/osdi99.pdf (V)|MIT, AWS|when you cannot trust replicas|
|44|Flexible Paxos: Quorum Intersection Revisited|Howard, Malkhi, Spiegelman|2016|OPODIS|https://arxiv.org/abs/1608.06696 (V)|DDIA ch5, ch9|quorum sizing is a tunable, not a constant|
|45|Dynamo-style quorum reasoning: Weighted Voting for Replicated Data|Gifford|1979|SOSP|https://www.cs.cmu.edu/~15-749/READINGS/required/availability/gifford79.pdf (V)|DDIA ch5|read/write quorum arithmetic|

## D. Distributed storage and databases (13)
|46|The Google File System|Ghemawat, Gobioff, Leung|2003|SOSP|http://research.google.com/archive/gfs-sosp2003.pdf (V)|MIT, DDIA ch10, AWS, PT|single-master, large-chunk storage trade-offs|
|47|Bigtable: A Distributed Storage System for Structured Data|Chang et al.|2006|OSDI|https://research.google/pubs/pub27898/ (V)|DDIA ch3, AWS, PT|sorted tablets + LSM on a DFS|
|48|Dynamo: Amazon's Highly Available Key-Value Store|DeCandia et al.|2007|SOSP|http://www.allthingsdistributed.com/files/amazon-dynamo-sosp2007.pdf (V)|DDIA ch5, AWS, PT|always-writable, leaderless, sloppy quorums|
|49|Cassandra: A Decentralized Structured Storage System|Lakshman, Malik|2009|LADIS|https://www.cs.cornell.edu/projects/ladis2009/papers/lakshman-ladis2009.pdf (V)|DDIA ch6, AWS, PT|Dynamo replication + Bigtable data model|
|50|Megastore: Providing Scalable, Highly Available Storage for Interactive Services|Baker et al.|2011|CIDR|unverified|(memory; not in lists I read)|Paxos per entity group; sync cross-DC cost|
|51|F1: A Distributed SQL Database That Scales|Shute et al.|2013|VLDB|http://static.googleusercontent.com/media/research.google.com/en/us/pubs/archive/41344.pdf (V)|PT|SQL layer over Spanner; online schema change|
|52|CockroachDB: The Resilient Geo-Distributed SQL Database|Taft et al.|2020|SIGMOD|https://rcs.uwaterloo.ca/~ali/cs854-f23/papers/cockroachdb.pdf (V, course copy)|none read|Spanner-style SQL without atomic clocks (HLC + uncertainty)|
|53|FoundationDB: A Distributed Unbundled Transactional Key Value Store|Zhou et al.|2021|SIGMOD|DOI 10.1145/3448016.3457559; https://researchr.org/publication/ZhouXSNMTABSLRD21 (V, catalogue only)|none read|unbundled txn/log/storage; deterministic simulation testing|
|54|Amazon Aurora: Design Considerations for High Throughput Cloud-Native Relational Databases|Verbitski et al.|2017|SIGMOD|https://pdos.csail.mit.edu/6.824/papers/aurora.pdf (V)|MIT (course copy)|"the log is the database": push redo to storage|
|55|Windows Azure Storage|Calder et al.|2011|SOSP|http://sigops.org/sosp/sosp11/current/2011-Cascais/printable/11-calder.pdf (V)|DDIA ch5|strong consistency + layered stream/partition design|
|56|PNUTS: Yahoo!'s Hosted Data Serving Platform|Cooper et al.|2008|VLDB|http://www.mpi-sws.org/~druschel/courses/ds/papers/cooper-pnuts.pdf (V)|DDIA ch9, PT|per-record timeline consistency|
|57|Ceph: A Scalable, High-Performance Distributed File System|Weil et al.|2006|OSDI|http://ceph.com/papers/weil-ceph-osdi06.pdf (V)|PT|placement by function (CRUSH) instead of lookup|
|58|CORFU: A Shared Log Design for Flash Clusters|Balakrishnan et al.|2012|NSDI|https://www.usenix.org/system/files/conference/nsdi12/nsdi12-final30.pdf (V)|DDIA ch9|shared log as the consistency primitive|

## E. Time and ordering (8)
|59|Time, Clocks, and the Ordering of Events in a Distributed System|Lamport|1978|CACM|https://www.microsoft.com/en-us/research/publication/time-clocks-ordering-events-distributed-system/ (V)|DDIA ch5, ch8, ch9, PT, AWS|happens-before; logical clocks|
|60|Detection of Mutual Inconsistency in Distributed Systems (version vectors)|Parker et al.|1983|IEEE TSE|https://web.archive.org/web/20170808212704/https://zoo.cs.yale.edu/classes/cs426/2013/bib/parker83detection.pdf (V)|DDIA ch5|detect concurrent writes|
|61|Detecting Causal Relationships in Distributed Computations: In Search of the Holy Grail (vector clocks)|Schwarz, Mattern|1994|Distributed Computing|http://dcg.ethz.ch/lectures/hs08/seminar/papers/mattern4.pdf (V)|DDIA ch5|vector clock semantics|
|62|Dotted Version Vectors: Logical Clocks for Optimistic Replication|Preguiça et al.|2010|arXiv|http://arxiv.org/pdf/1011.5808v1.pdf (V)|DDIA ch5|bounded metadata for sibling tracking|
|63|Logical Physical Clocks and Consistent Snapshots in Globally Distributed Databases (HLC)|Kulkarni, Demirbas, Madappa, Avva, Leone|2014|SUNY Buffalo TR 2014-04 (OPODIS 2014)|http://www.cse.buffalo.edu/tech-reports/2014-04.pdf (V)|DDIA ch8|timestamps close to wall time but causally monotone|
|64|Distributed Snapshots: Determining Global States of Distributed Systems|Chandy, Lamport|1985|ACM TOCS|https://research.microsoft.com/en-us/um/people/lamport/pubs/chandy.pdf (V)|PT|consistent cuts; basis of stream checkpointing|
|65|Leases: An Efficient Fault-Tolerant Mechanism for Distributed File Cache Consistency|Gray, Cheriton|1989|SOSP|https://web.archive.org/web/20230325205928/http://web.stanford.edu/class/cs240/readings/89-leases.pdf (V)|DDIA ch8|time-bounded ownership; what clock skew breaks|
|66|Session Guarantees for Weakly Consistent Replicated Data|Terry et al.|1994|PDIS|http://www.cs.utexas.edu/~dahlin/Classes/GradOS/papers/SessionGuaranteesPDIS.pdf (V)|DDIA ch5, AWS|read-your-writes/monotonic reads at the API|
(TrueTime = #21. Linearizability: Herlihy & Wing, TOPLAS 1990, http://cs.brown.edu/~mph/HerlihyW90/p463-herlihy.pdf (V), MIT+DDIA ch9, is also required here: row 66b, consistency model definition.)
|66b|Linearizability: A Correctness Condition for Concurrent Objects|Herlihy, Wing|1990|ACM TOPLAS|http://cs.brown.edu/~mph/HerlihyW90/p463-herlihy.pdf (V)|MIT, DDIA ch9|what "strong consistency" means|

## F. Batch and stream processing (11)
|67|MapReduce: Simplified Data Processing on Large Clusters|Dean, Ghemawat|2004|OSDI|https://research.google/pubs/pub62/ (V)|MIT, DDIA ch10, AWS|batch as pure functions over immutable input|
|68|Dremel: Interactive Analysis of Web-Scale Datasets|Melnik et al.|2010|VLDB|https://research.google/pubs/pub36632/ (V)|DDIA ch3|nested columnar + serving trees|
|69|Dremel: A Decade of Interactive SQL Analysis at Web Scale|Melnik et al.|2020|VLDB|CMU course copy ./papers/17-bigquery/p3461-melnik.pdf (V)|CMU|disaggregated shuffle/storage lessons|
|70|Resilient Distributed Datasets (Spark)|Zaharia et al.|2012|NSDI|https://www.usenix.org/system/files/conference/nsdi12/nsdi12-final138.pdf (V)|DDIA ch10|lineage-based recovery instead of replication|
|71|Dryad: Distributed Data-Parallel Programs from Sequential Building Blocks|Isard et al.|2007|EuroSys|https://www.microsoft.com/en-us/research/publication/dryad-distributed-data-parallel-programs-from-sequential-building-blocks/ (V)|DDIA ch10, PT|DAG operators beyond map/reduce|
|72|Apache Flink: Stream and Batch Processing in a Single Engine|Carbone et al.|2015|IEEE Data Eng. Bulletin 36(4)|https://www.cs.uic.edu/~brents/cs494-cdcs/papers/flink.pdf (V, course copy)|none read|one engine for bounded and unbounded data|
|73|The Dataflow Model|Akidau et al.|2015|VLDB|http://www.vldb.org/pvldb/vol8/p1792-Akidau.pdf (V)|DDIA ch11|event time, windows, triggers|
|74|MillWheel: Fault-Tolerant Stream Processing at Internet Scale|Akidau et al.|2013|VLDB|http://research.google.com/pubs/pub41378.html (V)|DDIA ch11, PT|exactly-once via idempotent record IDs + checkpoints|
|75|Lightweight Asynchronous Snapshots for Distributed Dataflows|Carbone et al.|2015|arXiv 1506.08603|http://arxiv.org/abs/1506.08603 (V)|DDIA ch11|barrier-based checkpoints|
|76|Discretized Streams|Zaharia et al.|2012|HotCloud|https://www.usenix.org/system/files/conference/hotcloud12/hotcloud12-final28.pdf (V)|DDIA ch11|micro-batching trade-off|
|77|Pregel: A System for Large-Scale Graph Processing|Malewicz et al.|2010|SIGMOD|https://kowshik.github.io/JPregel/pregel_paper.pdf (V, third-party copy)|DDIA ch10|bulk-synchronous graph model|

## G. Queues and logs (5; Kafka listed here, not in F)
|78|Kafka: A Distributed Messaging System for Log Processing|Kreps, Narkhede, Rao|2011|NetDB|https://www.microsoft.com/en-us/research/wp-content/uploads/2017/09/Kafka.pdf (V)|DDIA ch11, AWS|partitioned append-only log vs broker queues|
|79|The Log: What every software engineer should know about real-time data's unifying abstraction|Kreps|2013|LinkedIn Engineering blog (industry)|http://engineering.linkedin.com/distributed-systems/log-what-every-software-engineer-should-know-about-real-time-datas-unifying (V)|AWS|log as integration spine|
|80|Queues Are Databases|Gray|1995|MSR TR-95-56 / arXiv cs/0701158|https://arxiv.org/pdf/cs/0701158.pdf (V)|DDIA ch11|queue + DB atomicity|
|81|Idempotence Is Not a Medical Condition|Helland|2012|ACM Queue / CACM|https://citeseerx.ist.psu.edu/document?repid=rep1&type=pdf&doi=4b6dda7fe75b51e1c543a87ca7b3b322fbf55614 (V)|DDIA ch11|at-least-once + idempotent handlers|
|82|Wormhole: Reliable Pub-Sub to Support Geo-replicated Internet Services|Sharma et al.|2015|NSDI|https://www.usenix.org/system/files/conference/nsdi15/nsdi15-paper-sharma.pdf (V)|DDIA ch11|change-data-capture style pub/sub at scale|

## H. Caching (5)
|83|Scaling Memcache at Facebook|Nishtala et al.|2013|NSDI|MIT papers/memcache-fb.pdf (V, relative link)|MIT|look-aside cache, leases against thundering herds|
|84|TAO: Facebook's Distributed Data Store for the Social Graph|Bronson et al.|2013|USENIX ATC|https://usenix.org/system/files/conference/atc13/atc13-bronson.pdf (V)|none read|write-through graph cache; availability over consistency|
|85|Consistent Hashing and Random Trees|Karger et al.|1997|STOC|https://www.akamai.com/site/en/documents/research-paper/consistent-hashing-and-random-trees-distributed-caching-protocols-for-relieving-hot-spots-on-the-world-wide-web-technical-publication.pdf (V)|DDIA ch6|minimal key movement on resize|
|86|A Fast, Minimal Memory, Consistent Hash Algorithm (jump hash)|Lamping, Veach|2014|arXiv 1406.2294|http://arxiv.org/pdf/1406.2294.pdf (V)|DDIA ch6|stateless sharding function|
|87|TinyLFU: A Highly Efficient Cache Admission Policy|Einziger, Friedman, Manes|2017 (arXiv 2015)|ACM Trans. Storage 13(4)|https://arxiv.org/abs/1512.00727 (V)|none read|admission vs eviction; hit-rate per byte of metadata|

## I. Query optimisation and execution (11)
|88|Access Path Selection in a Relational Database Management System|Selinger et al.|1979|SIGMOD|unverified|RB?|cost-based optimisation, DP over join orders|
|89|The Volcano Optimizer Generator|Graefe, McKenna|1993|ICDE|unverified|(memory)|iterator model + rule-based search|
|90|The Cascades Framework for Query Optimization|Graefe|1995|IEEE Data Eng. Bulletin|unverified|RB?|memoised top-down search used by SQL Server/CockroachDB|
|91|An Overview of Query Optimization in Relational Systems|Chaudhuri|1998|PODS|CMU course copy ./papers/13-optimizer1/chaudhuri-pods1998.pdf (V)|CMU|survey of the optimiser design space|
|92|How Good Are Query Optimizers, Really?|Leis et al.|2015|VLDB|CMU ./papers/16-costmodels/p204-leis.pdf (V)|CMU|cardinality estimation is the weak link|
|93|Unnesting Arbitrary Queries|Neumann, Kemper|2015|BTW|CMU ./papers/14-optimizer2/neumann-btw2015.pdf (V)|CMU|subquery decorrelation|
|94|The Case for Learned Index Structures|Kraska et al.|2018|SIGMOD|unverified|(memory)|index as a model; when learned beats B-tree|
|95|MonetDB/X100: Hyper-Pipelining Query Execution|Boncz, Zukowski, Nes|2005|CIDR|http://cidrdb.org/cidr2005/papers/P19.pdf (V)|CMU, DDIA ch3|vectorised execution|
|96|Efficiently Compiling Efficient Query Plans for Modern Hardware|Neumann|2011|VLDB|CMU ./papers/07-compilation/p539-neumann.pdf (V)|CMU|compiled (data-centric) execution|
|97|Everything You Always Wanted to Know About Compiled and Vectorized Queries But Were Afraid to Ask|Kersten et al.|2018|VLDB|unverified|(memory)|vectorised vs compiled: the head-to-head|
|98|Morsel-Driven Parallelism|Leis et al.|2014|SIGMOD|CMU ./papers/08-scheduling/p743-leis.pdf (V)|CMU|NUMA-aware work scheduling|

## J. OLAP, warehouses, lakehouse (9)
|99|C-Store: A Column-oriented DBMS|Stonebraker et al.|2005|VLDB|http://www.cs.umd.edu/~abadi/vldb.pdf (V)|DDIA ch3, RB?|column layout + compression|
|100|The Design and Implementation of Modern Column-Oriented Database Systems|Abadi et al.|2013|Foundations and Trends in Databases|http://cs-www.cs.yale.edu/homes/dna/papers/abadi-column-stores.pdf (V)|DDIA ch3|column-store design checklist|
|101|The Snowflake Elastic Data Warehouse|Dageville et al.|2016|SIGMOD|CMU ./papers/19-snowflake/p215-dageville-snowflake.pdf (V)|CMU|storage/compute separation on object storage|
|102|Lakehouse: A New Generation of Open Platforms...|Armbrust et al.|2021|CIDR|CMU ./papers/01-modern/armbrust-cidr21.pdf (V)|CMU|one copy of data for BI and ML|
|103|Delta Lake: High-Performance ACID Table Storage over Cloud Object Stores|Armbrust et al.|2020|VLDB|https://vldb.org/pvldb/vol13/p3411-armbrust.pdf (V)|CMU (course copy)|transaction log over an eventually-consistent object store|
|104|DuckDB: an Embeddable Analytical Database|Raasveldt, Mühleisen|2019|SIGMOD (demo)|CMU ./papers/20-duckdb/2019-duckdbdemo.pdf (V)|CMU|in-process OLAP|
|105|Amazon Redshift Re-Invented|Armenatzoglou et al.|2022|SIGMOD|CMU ./papers/22-redshift/redshift-sigmod2022.pdf (V)|CMU|managed MPP evolution|
|106|Data Cube: A Relational Aggregation Operator|Gray et al.|1997|Data Mining and Knowledge Discovery|http://arxiv.org/pdf/cs/0701155.pdf (V)|DDIA ch3|OLAP cube vs materialised aggregates|
|107|Parallel Database Systems: The Future of High Performance Database Systems|DeWitt, Gray|1992|CACM|http://www.cs.cmu.edu/~pavlo/courses/fall2013/static/papers/dewittgray92.pdf (V)|DDIA ch6, ch10|shared-nothing partitioned execution|

## K. Failure, correctness, and trade-offs (15)
|108|End-to-End Arguments in System Design|Saltzer, Reed, Clark|1984|ACM TOCS|https://groups.csail.mit.edu/ana/Publications/PubPDFs/End-to-End%20Arguments%20in%20System%20Design.pdf (V)|DDIA ch8, ch12|checks belong at the endpoints; idempotency keys|
|109|A Note on Distributed Systems|Waldo, Wyant, Wollrath, Kendall|1994|Sun Labs TR|http://citeseerx.ist.psu.edu/viewdoc/summary?doi=10.1.1.41.7628 (V)|PT|remote calls are not local calls|
|110|The Eight Fallacies of Distributed Computing|Deutsch (and Gosling)|1994|Sun internal note|unverified (no primary URL found)|(memory)|do not assume reliable/zero-latency/secure network|
|111|Simple Testing Can Prevent Most Critical Failures|Yuan et al.|2014|OSDI|https://www.usenix.org/conference/osdi14/technical-sessions/presentation/yuan (V)|none read|error-handling tests catch most catastrophic failures|
|112|Metastable Failures in Distributed Systems|Bronson, Aghayev, Charapko, Zhu|2021|HotOS|DOI 10.1145/3458336.3465286 (V in search result)|none read|retries and caches sustaining an overload after the trigger is gone|
|113|Metastable Failures in the Wild|Huang et al.|2022|OSDI|https://www.usenix.org/conference/osdi22/presentation/huang-lexiang (V)|none read|measured incident taxonomy|
|114|The Tail at Scale|Dean, Barroso|2013|CACM|http://cseweb.ucsd.edu/~gmporter/classes/fa17/cse124/post/schedule/p74-dean.pdf (V)|PT|hedged requests; fan-out amplifies tail latency|
|115|Harvest, Yield, and Scalable Tolerant Systems|Fox, Brewer|1999|HotOS|http://radlab.cs.berkeley.edu/people/fox/static/pubs/pdf/c18.pdf (V)|DDIA ch9|degrade answers instead of failing|
|116|Brewer's Conjecture and the Feasibility of Consistent, Available, Partition-Tolerant Web Services (CAP)|Gilbert, Lynch|2002|SIGACT News|http://www.comp.nus.edu.sg/~gilbert/pubs/BrewersConjecture-SigAct.pdf (V)|DDIA ch9, PT|formal CAP|
|117|CAP Twelve Years Later: How the "Rules" Have Changed|Brewer|2012|IEEE Computer|https://web.archive.org/web/20221222092656/http://cs609.cs.ua.edu/CAP12.pdf (V)|DDIA ch9|CAP as a per-operation choice|
|118|A Critique of the CAP Theorem|Kleppmann|2015|arXiv 1509.05393|http://arxiv.org/abs/1509.05393 (V)|DDIA ch9|why CAP is too coarse to design with|
|119|Consistency Tradeoffs in Modern Distributed Database System Design (PACELC)|Abadi|2012|IEEE Computer|http://cs-www.cs.yale.edu/homes/dna/papers/abadi-pacelc.pdf (V)|DDIA ch9|latency vs consistency when no partition|
|120|All File Systems Are Not Created Equal|Pillai et al.|2014|OSDI|http://research.cs.wisc.edu/wind/Publications/alice-osdi14.pdf (V)|DDIA ch7, ch9|fsync/rename assumptions your storage code makes|
|121|Scalability! But at What COST?|McSherry, Isard, Murray|2015|HotOS|http://www.frankmcsherry.org/assets/COST.pdf (V)|DDIA ch10, ch8|compare to a single thread before distributing|
|122|Jepsen analyses (e.g. "Call Me Maybe: MongoDB Stale Reads", "etcd and Consul")|Kingsbury (aphyr)|2013-|industry reports / blog|https://aphyr.com/posts/322-call-me-maybe-mongodb-stale-reads , https://aphyr.com/posts/316-call-me-maybe-etcd-and-consul (V)|DDIA ch9|black-box fault injection as acceptance evidence|

## L. Architecture of single-machine and modular systems (11)
|123|On the Criteria To Be Used in Decomposing Systems into Modules|Parnas|1972|CACM|unverified|(memory)|hide design decisions likely to change|
|124|Hints for Computer System Design|Lampson|1983|SOSP|unverified|(memory)|keep it simple, end-to-end, log updates|
|125|The Rise of "Worse is Better"|Gabriel|1990/91|Lisp essay (industry)|unverified|(memory)|simplicity of implementation beats completeness|
|126|Out of the Tar Pit|Moseley, Marks|2006|BCS SPA / Software Practice Advancement|unverified (one search returned nothing relevant)|(memory)|essential vs accidental state and complexity|
|127|Big Ball of Mud|Foote, Yoder|1997|PLoP|unverified|(memory)|why unstructured systems win by default; the cost|
|128|Microservices: yesterday, today, and tomorrow|Dragoni et al.|2017|Present and Ulterior Software Engineering (Springer); arXiv 1606.04036|unverified|(memory)|survey of what microservices buy and cost|
|129|How Do Committees Invent? (Conway's law)|Conway|1968|Datamation|unverified|(memory)|org structure becomes system structure|
|130|Scaling up the Prime Video audio/video monitoring service and reducing costs by 90% [industry report]|Prime Video tech team|2023|Prime Video Tech blog (since edited)|original unreached; secondary: https://thenewstack.io/return-of-the-monolith-amazon-dumps-microservices-for-video-monitoring/ (V)|none|evidence for collapsing hot-path microservices into one process; disputed "monolith" framing|
|131|Goodbye Microservices: From 100s of problem children to 1 superstar [industry report]|Calvin French-Owen (Segment)|2018|Segment blog|unverified (not searched)|none|a team's account of consolidating a microservice fleet|
|132|MonolithFirst [industry essay]|Fowler|2015|martinfowler.com|unverified (not searched)|none|start whole, split on observed seams|
|133|Architecture of a Database System|(see #8)|||||the single-process anatomy: query, storage, txn, utilities|

## M. Operations and cluster management (8)
|134|Large-scale cluster management at Google with Borg|Verma et al.|2015|EuroSys|http://research.google.com/pubs/pub43438.html (V)|DDIA ch10|declarative jobs, admission, bin packing|
|135|Omega: flexible, scalable schedulers for large compute clusters|Schwarzkopf et al.|2013|EuroSys|https://static.googleusercontent.com/media/research.google.com/en//pubs/archive/41684.pdf (V)|PT|shared-state optimistic scheduling|
|136|Borg, Omega, and Kubernetes|Burns, Grant, Oppenheimer, Brewer, Wilkes|2016|ACM Queue 14(1)|https://queue.acm.org/detail.cfm?ID=2898444 (V)|none|what the three generations got wrong; level-triggered reconciliation|
|137|Dapper, a Large-Scale Distributed Systems Tracing Infrastructure|Sigelman et al.|2010|Google TR|https://static.googleusercontent.com/media/research.google.com/en//pubs/archive/36356.pdf (V)|PT|sampled tracing as a day-one design input|
|138|Monarch: Google's Planet-Scale In-Memory Time Series Database|Adams et al.|2020|VLDB|unverified|(memory)|regional metric collection with a global query tier|
|139|Site Reliability Engineering (SLOs, error budgets chapters) [industry book]|Beyer, Jones, Petoff, Murphy (eds.)|2016|O'Reilly / Google|unverified (sre.google/sre-book/ is the expected URL; not fetched)|none|error budget as the release-velocity governor|
|140|On-demand Container Loading in AWS Lambda|Brooker et al.|2023|USENIX ATC|MIT papers/atc23-brooker.pdf (V)|MIT|cold-start design across caching tiers|
|141|The Datacenter as a Computer (2nd ed.)|Barroso, Clidaras, Hölzle|2013|Morgan & Claypool|https://web.archive.org/web/20140404113735/http://www.morganclaypool.com/doi/abs/10.2200/S00516ED2V01Y201306CAC024 (V)|DDIA ch8|warehouse-scale failure and capacity assumptions|

## N. Security basics for design (3)
|142|The Protection of Information in Computer Systems|Saltzer, Schroeder|1975|Proceedings of the IEEE 63(9)|https://web.mit.edu/Saltzer/www/publications/protection/ (V)|(memory)|least privilege, fail-safe defaults, economy of mechanism, complete mediation|
|143|Reflections on Trusting Trust|Thompson|1984|CACM (Turing lecture)|unverified|(memory)|trust boundary includes the toolchain|
|144|Practical Byzantine Fault Tolerance|(see #43)|||||adversarial-replica threat model|

Count by area (unique rows): A 11, B 15, C 19 (incl. #45; Zab/ZK/Chubby), D 13, E 9 (incl. 66b), F 11, G 5, H 5, I 11, J 9, K 15, L 10 (excluding duplicate #133), M 8, N 2 (excluding duplicate #144). Total ~143 unique, deliberately over the ~100 target so the skill can pick a core 100 (suggested core: all rows marked in two or more lists, plus every K, L, M, N row).

## DDIA chapter map
1st edition (2017, O'Reilly ISBN 9781491903063; table seen via third-party listing in search, not the O'Reilly page which returned 403): Part I Foundations: 1 Reliable, Scalable, and Maintainable Applications; 2 Data Models and Query Languages; 3 Storage and Retrieval; 4 Encoding and Evolution. Part II Distributed Data: 5 Replication; 6 Partitioning; 7 Transactions; 8 The Trouble with Distributed Systems; 9 Consistency and Consensus. Part III Derived Data: 10 Batch Processing; 11 Stream Processing; 12 The Future of Data Systems.
Per-chapter reference files: https://github.com/ept/ddia-references (chapter-NN-refs.md, 12 files; read ch3, 5, 6, 7, 8, 9, 10, 11). Papers in this list cite the file in the `lists` column.
2nd edition (Kleppmann and Chris Riccomini; O'Reilly, ISBN 9781098119058, 2026; page count seen as 650 in one source, 670 in another). Verified chapter titles only: ch1 "Trade-Offs in Data Systems Architecture"; ch3 "Data Models and Query Languages"; ch4 "Storage and Retrieval"; ch13 "A Philosophy of Streaming Systems"; ch14 "Doing the Right Thing". Implication: the 2nd edition is longer (14 chapters vs 12), opens with an architecture trade-offs chapter (new), and moves data models to ch3 (so ch2 is a new or reworked chapter, title not verified). Full 2nd-edition TOC NOT verified; the dataintensive.net page only links to O'Reilly and says nothing about changes. Do not cite 2nd-edition chapters 2, 5-12 by title until fetched.

## Considered and excluded
- Byzantine Generals (Lamport 1982, URL seen) and Bitcoin/SUNDR/FaRM/IronFleet/Ray (MIT list): niche for a general architect; Byzantine Generals kept implicit via PBFT.
- Pig/Hive/Impala/Tez/YARN/Stratosphere/GraphChi: product papers superseded by Spark/Flink coverage.
- Velox, Photon, Yellowbrick, FastLanes, worst-case optimal joins, hash-join comparison (CMU list): execution-engine specialist reading, not architecture-level.
- HyperLogLog, Bayou, SwiftCloud, Bolt-on causal, COPS: valuable but second-tier for a design skill; list in follow-up.
- Chaos-engineering/Netflix writeups, Google SRE Workbook: industry, not verified.
- Unix/Plan 9 papers, "No Silver Bullet": off-scope.

## Gaps and not verified
- Red Book 5th ed. and papers-we-love membership could not be checked (fetch failed / PDF compressed); RB? marks are memory.
- CMU 15-445 reading page lists textbook chapters only (Database System Concepts), so no papers from it.
- Unverified URLs (14): ARIES (original), Megastore, Volcano, Selinger, Cascades, Learned Indexes, Kersten compiled-vs-vectorised, Fallacies, Parnas, Hints, Worse is Better, Tar Pit, Big Ball of Mud, Microservices Dragoni, Conway, Segment, Monolith First, Monarch, SRE book, Thompson. (20 listed; counted as unverified in report.)
- "V" means the URL appeared in a page or search result I read, not that I opened every PDF; several are course/third-party copies or web.archive mirrors, and CMU ones are relative links on 15721.courses.cs.cmu.edu/spring2024/.
- Venue/year for Megastore, Volcano, Cascades, Selinger, Kraska, Monarch come from memory.
- Prime Video: original post (primevideotech.com) not reached; only secondary coverage.
- Dremel, HLC and Cassandra entries mix tech-report and conference dates; check before citing.
