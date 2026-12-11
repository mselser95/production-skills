# Sensor ingest

One PostgreSQL primary stores telemetry readings. It is the bottleneck.
- Sustained 4,000 writes per second (INSERT of one 200-byte row each), around the clock.
- Reads: about 40 per second, dashboards that read the last hour of one device.
- The primary's CPU sits at 85 percent and WAL fsync latency is rising; read queries use under 5 percent of it.
- Durability: no acknowledged reading may be lost. Readings are kept 90 days.
- Team of 6, one of whom is a database engineer.
