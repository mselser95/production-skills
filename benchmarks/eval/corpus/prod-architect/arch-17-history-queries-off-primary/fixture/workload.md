# Order history analytics

- OLTP primary: 150 transactions per second, p99 30 ms normally.
- 2 TB of five years of history on the same primary.
- 20 analysts run scans of 20 to 40 minutes; while they run, the OLTP p99 reaches 900 ms.
- Yesterday's data is fresh enough for every report.
- Team: 7 engineers.
