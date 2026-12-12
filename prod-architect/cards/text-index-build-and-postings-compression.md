---
id: text-index-build-and-postings-compression
cite: paper:inverted-files-text-search-engines
evidence: moderate
thresholds: derived
decision: how to build, compress and update an inverted index you operate yourself instead of delegating to the database's full-text feature
tools: db-postgres, db-opensearch
related: search-index-vs-database, index-and-access-path-choice
---
## When
Preconditions: You have measured query volume, document count, average terms per document and the update rate, and the database full-text feature has already missed a latency or relevance target. [own: do not build an index until the built-in one failed a measured target]
Scale: Consider an own index when documents exceed 10 million or queries need ranking features the database cannot express. [own: assuming a single node still holds the postings in RAM below that size]
## Choose
- Construct the index by sorting term-document tuples in memory-sized runs and merging the runs, so memory is bounded by the run size and not by the collection. [cite: paper:inverted-files-text-search-engines]
- Store each postings list as ascending document-number gaps under a variable-length integer code; frequent terms give small gaps and large savings. [cite: paper:inverted-files-text-search-engines]
- Order conjunctive evaluation by shortest list first and add skip pointers to the long lists, so the long lists are probed instead of scanned. [cite: paper:inverted-files-text-search-engines]
- Apply the same key-compression idea to the term dictionary: shared-prefix storage inside sorted pages, as for B-tree keys. [cite: paper:modern-b-tree-techniques]
- Take updates through a small side index merged into the main one in batches. [own: in-place insertion into compressed lists shifts gaps and rewrites whole lists]
- Start on the database full-text index and move out only when its plan or ranking is the proven limit. [own: the migration cost is paid once and the evidence decides it] [tools: db-postgres]
## Avoid
- Compressing postings with a general-purpose codec alone, without testing integer-oriented coding on your own lists. [own: the better coding depends on the list length distribution, so measure it]
- Rebuilding the whole index on each document write. [own: write cost grows with collection size, so ingest stalls as the corpus grows]
## Trade-offs
Heavier compression shrinks I/O and costs CPU on decode; skip pointers speed long lists and grow the index slightly. Batched merging delays visibility of new documents by the flush interval.

Reversal trigger: Delegate to the database or a search engine when the corpus is under 10 million documents and writes need freshness under 1 s; self-build only above that with a need the engine cannot meet. [own: 10 million documents is within a database index's range]

## Failure modes
- Index merge cannot keep up. Detect with side-index size and age of the oldest unmerged document.
- Query latency tail from a few huge lists. Detect with p99 per query and per-term list length.
- Stale results after deletes. Detect with a periodic sample comparing index hits to the source table.
## Alternatives
- Database full-text feature in db-postgres: wins at modest corpus size.
- Dedicated search engine: none in tree.
- Use the engine's own inverted index instead of building one, as the single-node unit of db-opensearch does: explicit mappings with strict dynamic mapping, keyword fields for ids and enums, analysed text only where full-text matching is wanted; wins whenever relevance, filters and aggregations are needed together. The unit's query checks run on 120 synthetic documents, so they prove the shape of a query, not its speed or its ranking quality.
