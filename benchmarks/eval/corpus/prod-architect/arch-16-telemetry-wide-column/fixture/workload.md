# Device telemetry

- 500,000 data points per second sustained, about 200 bytes each, append-only.
- Every query names one device id and a time range; nothing joins across devices; no update after write.
- Retention 13 months; raw data stays queryable.
- Team: 5 engineers, comfortable operating a clustered store.
