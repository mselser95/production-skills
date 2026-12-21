# Receipt delivery to a payment processor

- 450 calls per second on average to an external processor, with spikes to 900 per second.
- The processor sustains 500 calls per second; its p99 is 800 ms normally and 6 s when degraded.
- Our client times out at 1 s and retries 3 times immediately.
- The user does not wait for the result; completion within 5 minutes is fine. The producer service holds no database.
