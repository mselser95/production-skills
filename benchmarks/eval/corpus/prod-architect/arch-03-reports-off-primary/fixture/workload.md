# Order store reporting

An order service runs on one PostgreSQL primary with 80 GB of data, 300 writes/s at peak, p99 write latency target 40 ms.
- Finance runs 20 report queries per day; each scans about 30 percent of the orders table and takes 4 to 6 minutes.
- During those minutes the write p99 goes to 400 ms (missed target).
- The reports may be up to 5 minutes stale. They never write.
- Team of 5. Budget allows one more database node.
