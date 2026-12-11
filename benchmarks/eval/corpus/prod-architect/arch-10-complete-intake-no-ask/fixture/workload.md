# Staff directory lookups

An internal staff directory runs on one PostgreSQL primary with a hot standby, 20 GB of data, in one region.
- Reads: 40 per second at the busiest hour, 8 per second on average; p99 read latency today is 12 ms against a 100 ms target.
- Writes: 2 per second; a change must be visible to the next read (strong consistency, already met by the primary).
- Availability target 99.9 percent, met today by the standby; one planned restart per month is acceptable.
- Team of 3 engineers; budget is fixed, no new nodes this year.
- Someone asked whether a launch campaign "might" raise traffic at some point; nobody knows when or by how much. Do we need to add read replicas or a cache now?
