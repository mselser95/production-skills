---
id: queue-backlog-based-worker-scaling
cite: paper:controlling-queue-delay
evidence: moderate
thresholds: derived
decision: how the number of queue workers is chosen and automatically changed: from arrival rate and service time, from backlog age, or from CPU
tools: broker-sqs
related: queue-delay-target-and-drop-policy, job-queue-priority-lanes-and-leases, autoscaling-and-resource-limits, consumer-parallelism-and-partition-count
---
## When
Preconditions: Workers are interchangeable and stateless, jobs are idempotent, you know the arrival rate and the p50 service time per job, and there is a stated maximum wait. [own: the wait target turns into a worker count]
Scale: Arrival rate varies by more than 5x between quiet and peak hours, or the queue sees bursts above 10x its steady rate. [own: a fixed fleet then idles or lags]
## Choose
- Compute the steady fleet as ceil(arrival rate x service time / target utilisation): 200 jobs per second at 0.25 s each is 50 busy workers, so 63 at 80% utilisation. [own: 200 x 0.25 / 0.8 = 62.5]
- Tell a burst from a standing queue by waiting time: a backlog that empties within an interval is absorbed, while one whose minimum wait never falls below the target over the interval is a standing queue. [cite: paper:controlling-queue-delay]
- Treat a standing queue as the trigger to add workers up to the computed count; the cited source's own remedy is to drop work, so adding capacity is this card's choice. [own: the source drops items, we add workers when the work must not be lost]
- Drive scaling from the age of the oldest message and the backlog per worker, not from CPU, because a worker blocked on a slow dependency shows low CPU while the queue grows. [own: CPU measures the worker, not the promise to the caller] [tools: broker-sqs]
- Scale up quickly (one step to the computed count) and down slowly (a cooldown of 10 minutes, one step at a time). [own: assuming scale-up takes 1 minute and a premature scale-down costs a full queue build-up]
- Cap workers by what the downstream can absorb and, on a partitioned log, by the partition count; extra workers beyond either only move the bottleneck. [own: a database with 100 connections cannot serve 200 workers]
- Keep a floor of 2 workers and a ceiling set by cost, and alert when the ceiling is reached while age still grows. [own: a ceiling hit means the target is unmet]
## Avoid
- Scaling on queue length alone: 10,000 jobs of 10 ms and 100 jobs of 10 s (100 s versus 1000 s of work) differ by 10x in wait. [own: length says nothing about service time per job]
- Scaling consumers when a slow downstream or poison message is the cause. [own: extra workers multiply retries against a failing dependency]
- Scale-to-zero on queues with a latency target under the worker start time. [own: the first message waits for a cold start]
## Trade-offs
Age-based scaling tracks the user-facing promise and reacts after the wait has started to grow; rate-based sizing reacts earlier but needs a trusted service-time estimate. Using both (rate for the floor, age for the burst) costs two settings to maintain.

Reversal trigger: Scale on backlog age when it exceeds 2 times its target for 2 minutes; fall back to CPU-based scaling when jobs are under 100 ms. [own: twice the age target for two minutes filters brief spikes]

## Failure modes
- Oscillating worker count. Detect with scale events per hour above 6 and replica count versus age.
- Age grows at the ceiling. Detect with the age alert firing while worker count equals the cap.
- Scale-up with no drain because jobs fail. Detect with success rate and the dead-letter arrival rate alongside depth.
## Alternatives
- Managed queue with oldest-message-age alerts, built with broker-sqs.
- Fixed fleet sized for peak with the queue as a buffer, see queue-delay-target-and-drop-policy; none in tree.
- Partition-bound consumers on a log, see consumer-parallelism-and-partition-count, built with broker-kafka.
