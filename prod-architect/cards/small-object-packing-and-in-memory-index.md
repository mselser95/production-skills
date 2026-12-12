---
id: small-object-packing-and-in-memory-index
cite: paper:haystack
evidence: moderate
thresholds: derived
decision: whether many small immutable objects are stored one per file or packed into large volume files with a compact in-memory index
tools: none
related: blob-and-object-storage, warm-blob-tiering-by-temperature, partitioning-and-rebalancing, cache-sizing-and-admission
---
## When
Preconditions: Billions of immutable objects of a few hundred kilobytes or less are written once, read often and rarely deleted, and you can measure metadata disk operations per read. [own: per-object metadata cost drives the design]
Scale: At 10 billion objects and 40 bytes of in-memory index each, the index is 10000000000 x 40 = 400 GB across the fleet, which fits when spread over 50 machines at 8 GB each. [own: 400 GB divided by 50 machines, assuming 40 bytes per entry]
## Choose
- Append many objects into a few large volume files and keep a compact index of each object's offset and size in memory, so a read needs one disk read for the data and none for metadata. [cite: paper:haystack]
- Slim the per-object metadata to what a read needs (key, offset, size); permissions and timestamps a read does not check stay out. [cite: paper:haystack]
- Persist the index to a file beside the volume, so a restart reloads it instead of scanning the volume. [cite: paper:haystack]
- Mark a deleted object in place and reclaim its space by compacting the volume into a new one in the background. [cite: paper:haystack]
- Put a cache or CDN in front for the hot head of the distribution and let the packed store serve the long tail. [cite: paper:haystack]
- Seal a volume at a fixed size, such as tens of gigabytes, so it is a unit of replication and repair. [own: assuming volumes of tens of gigabytes balance repair time against volume count]
## Avoid
- One file per object on a general file system when the object count passes what its directory and inode cache hold: reads then cost extra disk operations for metadata. [cite: paper:haystack]
- Updating an object in place inside a volume. [own: in-place updates break the append-only repair and compaction story]
## Trade-offs
Packing gives one-read access and a small index at the price of a compaction job, a custom store and no ad hoc file tools. Reverse to a managed object store when the count falls below what its per-object cost handles, which is when tiering cost, not read cost, dominates.

Reversal trigger: Pack objects when over 10 million objects are under 1 MB each; unpack when index memory passes 10% of host RAM. [own: ten million files exhaust inode and metadata caches]

## Failure modes
- Index no longer fits in memory. Detect with index bytes per host against RAM and read operations per request.
- Compaction falls behind deletes. Detect with deleted-byte ratio per volume.
- Index file corrupt on restart. Detect with a startup checksum check against the volume tail.
## Alternatives
- Plain object storage per blob-and-object-storage with db-postgres holding references.
- Packed columnar or table formats as in open-table-format-on-object-store, none in tree for a volume store.
