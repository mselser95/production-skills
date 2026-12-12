---
id: blob-and-object-storage
cite: paper:google-file-system
evidence: moderate
thresholds: derived
decision: where large immutable objects live and which storage design to pick for them
tools: db-postgres
related: durability-and-recovery, partitioning-and-rebalancing, audit-trail-privacy-and-erasure, columnar-storage-layout, open-table-format-on-object-store, separate-compute-from-storage-warehouse, storage-layers-and-geo-replication, large-value-separation-in-lsm, small-object-packing-and-in-memory-index, warm-blob-tiering-by-temperature
---
## When
Preconditions: You store objects larger than a few hundred kilobytes that are written once and rarely changed (uploads, exports, media, backups), and you know the object count, total size and read pattern. [own: size and immutability decide the placement]
Scale: Object bytes grow with usage; once total size exceeds what one database volume backs up and restores within your recovery objective, move bytes out. [own: restore time of the primary is the limit] Numeric bar: database volume of 500 GB or more at a 4 hour restore objective. [own: 500 GB at about 35 MB/s restores in roughly 4 hours]
## Choose
- Keep the bytes in an object store and keep only a reference (key, size, content hash, owner) in the transactional database. [own: the database should hold only what it transacts] [tools: db-postgres]
- Write each object once under a new key and never overwrite; a change is a new object plus a pointer update in the database. [own: immutability removes any question of overwrite visibility]
- Design for appends plus immutability: a file system optimised for appending to big files finds consistency and recovery simpler than one serving random overwrites. [cite: paper:google-file-system]
- Keep full replicas for new data and convert sealed, no-longer-written data to erasure coding to cut storage overhead, accepting costlier degraded reads and repair. [cite: paper:windows-azure-storage]
- Plan for metadata as the first bottleneck: the file system studied keeps its namespace and chunk map on one master, which is why it favors large files. [cite: paper:google-file-system]
- Apply the same lesson to an object store: keep objects fewer and larger, and spread keys across prefixes because request rates are limited per prefix. [own: per-prefix rate limits are a store feature to verify]
- Use content hashes or idempotency keys when uploading, so a retried upload cannot create a second visible object. [own: client retries after timeout are certain]
- Upload first, then insert the database row; run a sweeper that deletes unreferenced objects after a grace period. [own: no transaction spans the store and the database]
- For billions of small immutable objects, pack them into large volume files with a compact in-memory index so a read costs one disk operation instead of several metadata operations. [cite: paper:haystack]
- Move blobs to a cheaper warm tier by age, using erasure coding and cross-site parity, since request rate falls with age and the effective replication factor can drop well below three copies. [cite: paper:f4]
```sql
CREATE TABLE blob_ref (
  id uuid PRIMARY KEY,
  owner_id uuid NOT NULL,
  object_key text NOT NULL UNIQUE,
  size_bytes bigint NOT NULL,
  sha256 bytea NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
```
- When a hierarchical namespace outgrows one metadata server, split it across several metadata servers by subtree and let hot directories be moved or replicated by measured load, while the data nodes serve bytes directly to clients; a single master stays enough until its operation rate or memory is the measured limit. [cite: paper:ceph-distributed-file-system]
## Avoid
- Storing large objects as database columns; they inflate backups, replication traffic and vacuum work for the whole database. [own: every byte rides the write-ahead log]
- Assuming every store gives read-after-write and consistent listings: the major object stores now do, but compatible implementations vary, so verify per store before relying on it. [own: guarantees differ between the compatible implementations]
- Millions of tiny objects where a few packed files would do, since per-object metadata dominates cost. [own: metadata load scales with object count not bytes]
- Deleting the database row before the object, or the reverse, without a sweeper. [own: either order leaves an orphan on crash]
## Trade-offs
Object stores give cheap capacity and parallel reads; you lose transactions across bytes and rows and take on orphan cleanup. Erasure coding saves space against full replicas and costs more network and compute on read of a degraded piece and on repair. A distributed file system suits appends and in-place readers; an object store suits whole-object access by key. No object storage module exists in tree; db-postgres holds only the reference. Reverse to keeping bytes in the database only when objects are tiny, few, and must commit atomically with the row.

Reversal trigger: Move bytes back into the database only when total object size is under about 10 GB and every object needs a transaction with its row; move out when volume passes the size restoring within the recovery objective. [own: 10 GB is a size where one volume backup restores in minutes]

## Failure modes
- Orphan objects after crashed uploads. Detect by comparing the store's inventory with the reference table.
- Dangling references to missing objects. Detect with a periodic head check on a sample and an alert on not-found.
- Corrupt bytes. Detect by verifying the stored hash on read or on a scrub schedule.
- Incomplete multipart uploads pile up and bill for storage. Detect with the store's inventory of incomplete uploads; add a lifecycle rule that aborts them after a few days.
- Metadata saturation under small-object load. Detect with request rate and latency of list and head calls.
## Alternatives
- Reference in db-postgres, bytes in an external object store: wins for large immutable objects.
- Bytes in a database column or large-object facility, built with db-postgres: wins only for small, few objects needing atomic commit.
- Distributed file system: none in tree.
- Object storage module: none in tree.
