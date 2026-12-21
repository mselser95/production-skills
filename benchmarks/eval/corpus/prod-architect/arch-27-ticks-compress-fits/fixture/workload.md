# Price tick history

- 2,000 rows per second, appended around the clock; each row is 100 bytes.
- Retention: 13 months (395 days). Queries are time-range scans of one instrument.
- Columnar compression measured on a sample of this data: 12 to 1.
- Disk: 1 TB on one node; keep it under 70 percent full. The team runs PostgreSQL with the TimescaleDB extension.
