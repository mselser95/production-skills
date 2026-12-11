# Internal HR portal

Proposal from a new hire: split it into 12 microservices "like the big companies".
- 60,000 monthly-active employees, each makes about 25 requests per day.
- One business domain (leave, payslips, org chart); one PostgreSQL database; strong consistency needed for leave balances.
- Team: 4 engineers, no platform team, no Kubernetes today; deploys happen weekly.
- Availability target 99.9 percent during working hours; latency target p99 under 500 ms.
