---
id: faas-fit-for-data-heavy-workloads
cite: paper:serverless-one-step-forward
evidence: moderate
thresholds: derived
decision: whether a data-heavy or stateful workload can run on functions at all, given that functions are short-lived, cannot address each other and ship data to the code
tools: infra-kubernetes
related: deployment-substrate-choice, service-runtime-choice, cold-start-and-image-distribution, durable-workflow-execution
---
## When
Preconditions: You know per function the run time, input and output bytes, call rate with its peak-to-mean ratio, and whether the work needs state across calls. [own: these five inputs decide the fit]
Scale: A function billed at 3 times a server's price per busy second breaks even at one third (about 33 percent) utilisation of that server. [own: 1 / 3 = 33 percent, assuming a 3x price per busy second]
## Choose
- Use functions for short, stateless, event-driven work with bursty or low average load, where scaling to zero and no server management beat per-second price. [cite: paper:serverless-one-step-forward]
- Keep data-heavy or iterative work on long-running services or a data system: functions are short-lived, so cached data and model state vanish between calls and must be re-fetched. [cite: paper:serverless-one-step-forward]
- Do not plan on functions talking to each other directly: they exchange data through storage or a queue, which adds latency and a bandwidth ceiling on every hop. [cite: paper:serverless-one-step-forward]
- Before building fine-grained coordination from functions, settle how a task learns that another's output is ready: the paper finds no change notifications in the cloud storage services and notes that stand-alone notification and queue services add latency, sometimes hundreds of milliseconds, so applications ran a VM-based rendezvous or their own mechanism. [cite: paper:cloud-programming-simplified]
- Move the code to the data where the data set is large, because functions ship data to the code and pay that bandwidth on every call. [cite: paper:serverless-one-step-forward]
- Check for needed hardware before choosing: a function platform that exposes no accelerators suits glue code and not training or heavy inference. [cite: paper:serverless-one-step-forward]
- Run a long workflow as durable state plus small functions, not one function waiting, so the time limit never kills it. [own: a function lifetime is bounded while a workflow engine persists progress]
## Avoid
- Per-record functions on a high steady stream: price per call and per fetch exceed one running consumer. [own: steady load pays full price per call while a server amortises]
- Functions holding open connections to a database at peak scale: concurrency of functions becomes connection count on the database. [own: each concurrent instance opens its own connection]
## Trade-offs
Functions give elasticity and no capacity planning; they cost per-call overhead, cold starts, no local state and slow data exchange. Reverse to services when utilisation of the function's equivalent server exceeds the break-even share or when more than half the time per call is fetching data.

Reversal trigger: Move off functions when data shipped per invocation exceeds 100 MB or a run exceeds 5 minutes or the platform's time limit. [own: 100 MB per invocation exceeds common function payload and memory limits]

## Failure modes
- Bill grows faster than traffic. Detect with cost per thousand requests against load and the share of billed time spent waiting on I/O.
- Cold starts break latency targets. Detect with p99 latency split by cold and warm invocations.
- Downstream database exhausted. Detect with open connections against max connections during bursts.
## Alternatives
- Long-running services built with service-go or service-node on infra-kubernetes.
- Function-style scale-to-zero containers as in cold-start-and-image-distribution, none in tree for a FaaS platform.
