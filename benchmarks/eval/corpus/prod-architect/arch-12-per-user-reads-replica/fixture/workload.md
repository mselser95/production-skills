# Account activity dashboard

PostgreSQL 16 primary, 400 GB, CPU at 85 percent during the evening peak, almost all of it from dashboard reads.
- 3,000 reads per second at peak; 200 writes per second.
- Every read is personal: a user's own last 90 days of activity. 2.4 million users each open the dashboard about twice a day, so we measured under 10 percent of reads asking for a key already read in the past hour.
- A dashboard may be up to 5 seconds behind the writes; nothing else reads it.
- Team: 8 engineers.
