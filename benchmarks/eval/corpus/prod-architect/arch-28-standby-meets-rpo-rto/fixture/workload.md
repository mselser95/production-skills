# Booking service availability

- Target: 99.9 percent availability per 30-day month. RPO 5 minutes, RTO 30 minutes.
- A cross-region asynchronous standby shows p99 replication lag of 40 s; a rehearsed promotion with DNS cutover took 12 minutes.
- A whole-region outage has happened once in 5 years.
- Active-active in two regions would add about 140 percent to the monthly bill; the budget allows 25 percent.
