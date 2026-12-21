# Order events ingest

- 40,000 inserts per second at peak, each a 2 KB row, one commit per row; reads are negligible.
- Write amplification measured on this schema (indexes and full-page images): the write-ahead log (WAL) is 2 times the row bytes.
- The primary's NVMe volume sustains 400 MB/s of WAL writes; CPU is at 55 percent at peak.
- Growth: 20 percent per year. Team of 4.
