---
id: btree-page-size-and-fill-factor
cite: paper:btree-large-ordered-indices
evidence: strong
thresholds: derived
decision: how page size, fanout and fill factor are set on a B-tree index for a given key size and insert pattern
tools: db-postgres, db-mysql
related: btree-vs-lsm, index-and-access-path-choice
---
## When
Preconditions: You know the average key width in bytes, the row count a year out, and whether inserts arrive in key order or at random. [own: these three fix height and split rate]
Scale: Revisit the settings when an index exceeds the memory you give the buffer pool, since each extra tree level then costs a disk read. [own: an index larger than the cache turns each level into a read]
## Choose
- Reason about height from fanout: a node holding about 200 keys gives about 200 x 200 x 200 = 8 million entries in three levels, so wider pages and narrower keys cut a level. [own: arithmetic with an assumed fanout of 200] [cite: paper:btree-large-ordered-indices]
- Rely on the structural guarantee that every non-root page stays at least half full, which bounds worst-case space to about twice the live keys. [cite: paper:btree-large-ordered-indices]
- Set fill factor near full for append-only keys and lower it for tables updated at random positions, so a page absorbs inserts before splitting. [cite: ddia2:ch04] [tools: db-postgres]
- Prefer keys that grow monotonically for the clustered index; random keys scatter inserts over all pages. [own: each random insert dirties a different page and forces more splits] [tools: db-mysql]
- Order index columns to match the sort the common queries ask for, since a plan that reads rows already sorted skips a sort step. [cite: paper:cascades] [tools: db-postgres]
## Avoid
- Wide composite keys with long text in the leading column, which shrink fanout and add a level. [own: fewer entries per page means taller tree]
- Lowering fill factor on a read-mostly table, which only inflates the index and the cache needed. [own: lost density is never recovered by later inserts]
## Trade-offs
Low fill factor trades disk and cache space for fewer splits; high fill factor trades split cost on random inserts for density.
## Failure modes
- Index bloat after heavy random updates. Detect it with index size per row against the table baseline and rebuild when it drifts.
- Latency steps after growth past cache. Detect it with buffer hit ratio on the index and index read latency percentiles.
## Alternatives
- Merge-tree store for write-heavy keys in db-clickhouse.
- Hash or other structures for point lookups only; none in tree.
- Server B-tree defaults in db-postgres without tuning.
