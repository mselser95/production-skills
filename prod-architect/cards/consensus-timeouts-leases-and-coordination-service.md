---
id: consensus-timeouts-leases-and-coordination-service
cite: paper:consensus-presence-partial-synchrony
evidence: strong
thresholds: derived
decision: how election timeouts and lease or session lengths are set against the measured network tail and the longest holder pause
tools: infra-kubernetes
related: consensus-when-you-need-it, consensus-engineering-gap, failure-detection-and-timeouts, fencing-tokens-and-exclusive-ownership
---
## When
Preconditions: A component needs exactly one active owner at a time, and you know the round trip time between replicas and its 99th percentile in milliseconds. [own: timeouts are set against the measured tail]
Scale: Re-derive timeouts and lease terms whenever the measured round trip p99 more than doubles, since a fixed value then flaps or detects too late. [own: assuming the timeout is a fixed multiple of the tail]
## Choose
- Never let safety depend on timing; liveness needs the system to become timely eventually, so a timeout choice affects availability only, never correctness. [cite: paper:consensus-presence-partial-synchrony]
- Set the election timeout well above the round trip tail, for example 10 times the 99th percentile, with random jitter so rivals do not collide forever. [own: derived rule, tune against your measured tail]
- Give every lock grant a monotonic number that downstream writes check, since a paused holder can outlive its lease. [cite: paper:chubby-lock-service-loosely]
- Judge a peer failed from a suspicion level built on its heartbeat history instead of one fixed timeout, as the Cassandra ring does. [cite: paper:cassandra]
- Model ownership as an ephemeral entry bound to the client session, so it disappears when the session expires; size the session timeout as the failover delay you accept. [cite: paper:zookeeper]
- Choose the lease term by weighing two costs: a longer term means a write waits that long behind an unreachable holder, a shorter term means more renewals; and let the granter wait out a margin for clock drift between the two sides. [cite: paper:leases]
- Keep the time to replicate one message to all members far below the election timeout, and the election timeout far below the mean time between server failures; the Raft paper puts that message time at 0.5 to 20 ms and the timeout somewhere in 10 to 500 ms, drawn at random per server (150 to 300 ms in its tests). [cite: paper:raft]
- Serve service-discovery lookups from cached or asynchronous read-only copies: they need availability, not a linearizable read, so spend consensus on who leads and keep it away from endpoint lookups. [cite: ddia1:ch09 §Service discovery]
## Avoid
- A lease shorter than the longest pause the holder can suffer, such as a stop-the-world collection or a VM freeze. [own: the holder resumes believing it still owns the lock]
- Fine-grained locks taken per request through the lock service. [cite: paper:chubby-lock-service-loosely]
## Trade-offs
Short leases fail over quickly and flap on a slow network; long leases are stable and leave a gap with no owner after a crash.

Reversal trigger: Lengthen the election timeout and lease when false failovers exceed 1 per week; shorten them only when failover time above 10 s breaks the availability objective. Do not size the lease as a multiple of the round trip p99 alone: a seeded renewal-every-third-of-the-term simulation put 5 times the p99 at 184 false failovers a week for a 10 ms round trip (a 50 ms lease against a holder pause with p50 5 ms and p99 200 ms, six pauses an hour) and still 7 at a 150 ms round trip, and held the pause-and-clock-step rate to 1 a week only from 100 times the p99 (a 1 s lease) at 10 ms and 10 times at 150 ms, so take the floor from the holder's measured pause tail (the lease must exceed its p99.9 pause by the renewal interval) and from the p99.9 clock step, and keep 5 times the p99 only as the lower bound for the network. The same run showed the network alone failing a lease of 2 or 3 times the p99 (1,010 and 110 per million renewals) and a single lost renewal being the whole slack, since two lost in a row failed half the time; a lease kept as a timestamp compared across two clocks loses the offset from its term (50 ms of skew took the 5 times case from 93 to 1,010 pause failovers a week), a duration measured on one clock does not. [cite: bench:lease-false-failover-pause-tail] [own: a pause is the case five times the round trip was said to leave slack for]

## Failure modes
- Leader flapping. Detect it with election count per hour above the baseline.
- Two owners acting. Detect it with a write rejected by the stale-token check on the downstream.
## Alternatives
- Lease object in infra-kubernetes.
- Database advisory locks in db-postgres, single node of failure.
- Own consensus library in service code; none in tree.
