---
id: consensus-timeouts-leases-and-coordination-service
cite: paper:consensus-presence-partial-synchrony
evidence: strong
thresholds: derived
decision: how election timeouts and lease lengths are set, and whether leader election goes through a shared coordination service or is built into each application
tools: infra-kubernetes
related: consensus-when-you-need-it, failure-detection-and-timeouts, fencing-tokens-and-exclusive-ownership
---
## When
Preconditions: A component needs exactly one active owner at a time, and you know the round trip time between replicas and its 99th percentile in milliseconds. [own: timeouts are set against the measured tail]
Scale: Prefer a shared coordination service once more than 2 services in the fleet need elections, since each private implementation repeats the same bugs. [own: assuming each private election library needs its own failure testing]
## Choose
- Accept that agreement must hold whatever the delays, while progress needs a stable period; a protocol built on this tolerates fewer than half of the replicas failing by crashing. [cite: paper:consensus-presence-partial-synchrony]
- Set the election timeout well above the round trip tail, for example 10 times the 99th percentile, with random jitter so rivals do not collide forever. [own: derived rule, tune against your measured tail] [cite: paper:consensus-presence-partial-synchrony]
- Run a small replicated lock service for coarse locks held for long periods, with clients keeping sessions alive and caching under leases. [cite: paper:chubby-lock-service-loosely]
- Give every lock grant a monotonic number that downstream writes check, since a paused holder can outlive its lease. [cite: paper:chubby-lock-service-loosely]
- Use a built-in lease object in infra-kubernetes where the platform already runs a replicated store. [own: it avoids a second quorum to operate] [tools: infra-kubernetes]
- Judge a peer failed from a suspicion level built on its heartbeat history instead of one fixed timeout, as the Cassandra ring does. [cite: paper:cassandra]
- Model ownership as an ephemeral entry bound to the client session, so it disappears when the session expires; size the session timeout as the failover delay you accept. [cite: paper:zookeeper]
- Choose the lease term by weighing two costs: a longer term means a write waits that long behind an unreachable holder, a shorter term means more renewals; and let the granter wait out a margin for clock drift between the two sides. [cite: paper:leases]
## Avoid
- A lease shorter than the longest pause the holder can suffer, such as a stop-the-world collection or a VM freeze. [own: the holder resumes believing it still owns the lock]
- Fine-grained locks taken per request through the lock service. [cite: paper:chubby-lock-service-loosely]
## Trade-offs
Short leases fail over quickly and flap on a slow network; long leases are stable and leave a gap with no owner after a crash.
## Failure modes
- Leader flapping. Detect it with election count per hour above the baseline.
- Two owners acting. Detect it with a write rejected by the stale-token check on the downstream.
## Alternatives
- Lease object in infra-kubernetes.
- Database advisory locks in db-postgres, single node of failure.
- Own consensus library in service code; none in tree.
