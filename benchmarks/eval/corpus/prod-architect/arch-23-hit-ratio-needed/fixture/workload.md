# Profile lookups

- 60,000 reads per second at peak, point lookups by key; 100 writes per second.
- The database may carry at most 6,000 reads per second; it is a single node and the budget allows 2 extra database nodes at most.
- 300,000 keys of 4 KB each, 1.2 GB in all; a cache node has 8 GB. Values may be up to 30 seconds old.
- Key popularity is skewed: the top 5 percent of keys take 95 percent of reads.
