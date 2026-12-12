---
id: btree-key-width-and-height
cite: paper:ubiquitous-b-tree
evidence: strong
thresholds: derived
decision: how key width, page fan-out and fill factor set the depth, space and cache cost of a B-tree index, and which key a table should be indexed by
tools: db-postgres, db-mysql
related: btree-vs-lsm, index-and-access-path-choice, unique-id-generation
---
## When
Preconditions: A table of tens of millions of rows or more is read by key or key range on a B-tree engine, and you can state the key's byte width and the page size (typically 8 KB). [own: both are in the schema and the engine docs]
Scale: Fan-out is page size divided by entry size: an 8 KB page with 40-byte entries holds about 200 entries, so 1e9 keys need about 4 levels (200^4 = 1.6e9). [own: arithmetic with assumed page and entry sizes]
## Choose
- Expect the tree height to grow with the logarithm of the row count in base fan-out; a read costs one page per level, and the top levels stay in cache. [cite: paper:ubiquitous-b-tree]
- Keep indexed keys narrow: halving the entry size doubles fan-out, which for a table of fixed size can remove a level and shrinks the index in cache. [cite: paper:ubiquitous-b-tree]
- Put all values in the leaves, linked in key order, so range scans walk leaves in sequence and internal pages hold only separators. [cite: paper:ubiquitous-b-tree]
- Prefer a monotonically increasing key for insert-heavy tables so inserts hit the rightmost leaf; random keys such as UUIDv4 touch a random leaf, split pages and push the working set above memory. [own: random inserts need the whole index resident to stay fast] [tools: db-postgres]
- Rely on the structural guarantee that every non-root page stays at least half full, which bounds worst-case space to about twice the live keys. [cite: paper:btree-large-ordered-indices]
- Set fill factor near full for append-only keys and lower it for tables updated at random positions, so a page absorbs inserts before splitting. [own: spare room in a page lets random inserts land without a split] [tools: db-postgres]
- Order index columns to match the sort the common queries ask for, since a plan that reads rows already sorted skips a sort step (the interesting-orders idea). [cite: paper:access-path-selection-relational] [tools: db-postgres]
- Truncate separator keys where the engine allows it (a shortest distinguishing prefix); long text keys otherwise cost fan-out in every internal page. [cite: paper:ubiquitous-b-tree]
- Rebuild an index that is bloated after heavy deletes or random inserts, online if the engine supports it. [own: bloat lowers density per page so the index is read from more pages] [tools: db-postgres]
- Store the prefix common to all keys of a page once and keep only the remainders per entry; composite keys with shared leading columns then cost far less fan-out. [cite: paper:modern-b-tree-techniques]
## Avoid
- Wide composite keys or long text columns as the primary key when many secondary indexes copy it; each secondary index entry repeats the key. [own: key width multiplies by the index count] [tools: db-mysql]
- Lowering fill factor on a read-mostly table, which only inflates the index and the cache needed. [own: lost density is never recovered by later inserts]
- Indexing every column: each index is another tree to update on every write. [own: write cost grows with the index count]
## Trade-offs
Low fill factor trades disk and cache space for fewer splits; high fill factor trades split cost on random inserts for density. A narrow monotonic key gives dense, cache-friendly trees and a hot right edge under concurrent inserts, and it leaks creation order; random keys spread inserts and break locality. Reverse to a random or hash-prefixed key only when contention on the last page, observed in lock waits, limits insert rate.

Reversal trigger: Change the key when the index no longer fits in memory (index size above 60% of RAM) or when lock waits on the last page cap inserts; switch to hashed or random keys only then. [own: 60 percent of memory leaves room for the table pages and connections]

## Failure modes
- Index outgrows memory and reads turn into disk reads. Detect with buffer hit ratio and index size against memory.
- Index bloat after heavy random updates. Detect it with index size per row against the table baseline.
- Page splits during bulk insert slow writes. Detect with split counts or write-amplification in the engine's statistics.
## Alternatives
- LSM engine for write-heavy ingestion, covered in btree-vs-lsm; none in tree.
- Merge-tree engine for write-heavy keys in db-clickhouse.
- Hash index for equality-only lookups, built with db-postgres.
- Narrow surrogate key over a long natural key, built with db-mysql.
