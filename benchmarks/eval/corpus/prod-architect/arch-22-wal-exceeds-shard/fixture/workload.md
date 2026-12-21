# Sensor event ingest

- 40,000 inserts per second at peak, each an 8 KB row, one commit per row from independent clients; they cannot be batched.
- Write amplification measured on this schema: the write-ahead log (WAL) is 1.5 times the row bytes.
- One primary's volume sustains 250 MB/s of WAL writes; the largest instance class has the same 250 MB/s volume cap.
- Keep every node under 60 percent of that cap. Reads are negligible. Team of 6.
