# Outbound email jobs

Our shop already runs one PostgreSQL 16 primary (with a hot standby). On order events we send receipts and shipping emails.
- 1.2 million email jobs per day on average; the busiest hour carries about 5 times the average hourly rate.
- A job must survive an app restart and be retried on failure; the same job must not go out twice (a retry key exists).
- Jobs need not run in order. Typical job payload: 2 KB. Jobs are kept 7 days for support lookups.
- Team: 3 engineers, no one on call for infrastructure beyond the database. We do not run Kafka, RabbitMQ or SQS today.
- No other service consumes these events.
