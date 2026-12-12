---
id: search-index-vs-database
cite: paper:earlybird-real-time-search
evidence: moderate
thresholds: derived
decision: whether text search stays in the primary database (full-text and trigram indexes) or moves to a separate search index
tools: db-postgres, db-opensearch
related: index-and-access-path-choice, oltp-vs-analytics-store, btree-vs-lsm, text-index-build-and-postings-compression, vector-similarity-index-choice, search-index-lifecycle-and-refresh
---
## When
Preconditions: Users query text by words or by fuzzy name, and you can state the freshness needed (seconds between a write and its appearance in results), the ranking needed, and whether the corpus fits in the database's memory budget. [own: those three facts decide the placement]
Scale: The database's own indexes are enough while the searched corpus is below what the primary can index without slowing writes, which you check by write latency before and after adding the index; beyond that or at tens of queries per second of ranked search, measure a separate index. [own: planning condition, so measure it first] Numeric bar: full-text p95 over 100 ms or write latency up over 10%. [own: 100 ms at p95 is the limit for search-as-you-type]
## Choose
- Use a full-text index (a document vector with an inverted index over it) in the primary database for keyword search with basic ranking and filters that join relational data. [own: one system, one transaction, no sync] [tools: db-postgres]
- Use a trigram index for prefix, substring and typo-tolerant name lookup on short strings. [own: standard database capability for fuzzy short fields] [tools: db-postgres]
- Build the dedicated index only when relevance needs go beyond the database (field boosting, synonyms, facets, language analysis) or the query load hurts the primary. [own: each is a capability the database lacks or does badly]
- Treat the dedicated index as a derived view: rebuildable from the source of truth, fed by an outbox or change stream, never written to first. [own: the index may lose data, the record may not]
- Expect inverted lists to be compressed and merged in the background: recent writes sit in a small structure searched together with older large ones, and merges trade write cost for read speed. [cite: paper:inverted-files-text-search-engines]
- Search the newest data from a structure that readers can scan while a writer appends, if results must appear within seconds. [cite: paper:earlybird-real-time-search]
```sql
ALTER TABLE article ADD COLUMN doc tsvector
  GENERATED ALWAYS AS (to_tsvector('english', coalesce(title, '') || ' ' || coalesce(body, ''))) STORED;
CREATE INDEX CONCURRENTLY article_doc_gin ON article USING gin (doc);
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX CONCURRENTLY customer_name_trgm ON customer USING gin (name gin_trgm_ops);
SELECT id FROM article WHERE doc @@ websearch_to_tsquery('english', 'late payment');
```
- Adding a stored generated column rewrites the table under an exclusive lock: do it in a maintenance window, or index an expression instead; build indexes with CREATE INDEX CONCURRENTLY, which cannot run inside a transaction block, so mark that migration non-transactional. The pg_trgm extension is not in the module's bootstrap, so CREATE EXTENSION must be added to it. [own: documented database behaviour and a module gap] [tools: db-postgres]
- Treat a dedicated search engine as justified by a workload difference you have measured, not by the category: text relevance, facets and language analysis are such a difference, a keyword lookup over a modest table is not. [cite: paper:one-size-fits-all]
## Avoid
- Making the search engine the only copy of any field; a lost or corrupt index must be a rebuild, not a data loss. [own: derived data is rebuilt, records are not]
- Synchronous dual writes from the request to the database and the index; use an outbox so a failed index write is retried. [own: no atomic commit spans both stores]
- Adding a second system for a few hundred thousand short rows that a trigram index would serve. [own: operational cost exceeds the gain]
- Wildcard searches with a leading wildcard against a plain B-tree index; they scan the table. [own: ordinary indexes order by prefix only]
## Trade-offs
The database's own index gives transactional freshness and one system to run, with weaker ranking and index maintenance that slows writes. A separate engine gives rich relevance and independent scaling, but results lag the source, and you own a sync pipeline, a rebuild procedure and a second failure domain. Reverse when relevance quality or search load, not data size alone, forces the move; and reverse back if the sync lag budget is repeatedly broken and the corpus fits the database. [own: lag budget and relevance are the deciding signals]

Reversal trigger: Move text search out when primary full-text queries exceed 100 ms at p95 or add over 10% to write latency. [own: 100 ms p95 is the typical search-as-you-type limit]

## Failure modes
- Index drifts from the source. Detect with a periodic count and checksum comparison per partition of ids, and an alert on the age of the oldest unindexed change.
- Slow rebuild when the index is lost. Detect by rehearsing a full rebuild and timing it against the recovery objective.
- Index growth slows writes in the primary. Detect with write latency and index size per table.
- Search results hide fresh data. Detect with a canary document written and polled until visible, alerting above the freshness budget.
## Alternatives
- Full-text and trigram indexes in the primary, built with db-postgres: wins for modest corpora with relational filters. [tools: db-postgres]
- Documents with a text index, built with db-mongo: wins when records are already documents. [tools: db-mongo]
- A separate search engine, built with db-opensearch as a single node (the module ships no cluster topology) and fed from the primary: wins when relevance tuning or facets outgrow the primary's text indexes; the sync, the rebuild path and any multi-node sizing stay yours to design. [tools: db-opensearch]
