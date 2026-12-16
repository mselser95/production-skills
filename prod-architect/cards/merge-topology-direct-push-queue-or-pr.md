---
id: merge-topology-direct-push-queue-or-pr
cite: paper:keeping-master-green
evidence: moderate
thresholds: derived
decision: who may advance the trunk and on what evidence: direct push behind a guard, a serialising merge queue, or a pull request per change
tools: none
alternatives: none
related: regression-test-selection-recall, stop-the-line-and-red-trunk-policy, queueing-utilisation-and-littles-law, landing-serialisation-lock-train-or-queue, ci-concurrency-on-the-trunk-cancel-queue-or-run-every-commit
---
## When
Preconditions: You have the push arrival rate per hour, the CI run time in seconds from push to last job, the verdict mix of recent trunk heads (green, red, cancelled), the share of red heads whose parent was already red, and who owns the workflow files and any merge robot. [own: the lane arithmetic needs a rate and a service time measured over one window]
Scale: At 3.4 pushes per hour and a 514 s run, one serial lane has utilisation 3.4 x 514 / 3600 = 0.49, and at 5 pushes per hour it is 0.71. [own: 3.4 x 514 / 3600 = 0.49 and 5 x 514 / 3600 = 0.71]
## Choose
- Compute lane utilisation (pushes per hour x run seconds / 3600) before choosing a queue; keep a single serial lane only under 0.7, because the mean wait then stays under 2.3 run times, and above it only a speculative or batched queue is viable. [own: 0.7 / 0.3 = 2.3 service times, assuming Poisson arrivals and exponential run times]
- Price a burst, not only the mean: ten pushes arriving together leave the last one 10 x 514 s = 86 minutes behind a single lane. [own: 10 x 514 / 60 = 86 minutes of queued service]
- Keep direct pushes behind a cheap local guard when most red heads are inherited rather than originated (49 of 61 = 80% measured on this repo), because the guard and a stop-the-line rule attack the inherited share and a queue does not remove the originating one. [own: 49 / 61 = 80%, counted in notes/papers/2026-12-13-semantic-merge-conflicts.md section 2.1]
- With a pull request per change and no queue, expect a share of requests to rebase and re-run: the chance that another push lands during one run is 1 - exp(-3.4 x 514 / 3600) = 38%, so about 4 in 10 re-run. [own: 1 - exp(-0.485) = 0.38, assuming Poisson arrivals and strict up-to-date merging]
- If a queue is chosen, the invariant to buy is the one the merge-queue literature names: trunk only advances to a state merged with the current tip and fully tested, and at scale that needs speculative chains and batching of independent changes, since a strict queue serialises on CI time. [cite: paper:keeping-master-green]
- Set the queue's build concurrency deliberately; the platform allows between 1 and 100 parallel merge-group builds, and each extra lane multiplies CI cost while cutting wait. [cite: doc:github-merge-queue-settings]
- Keep a broad post-submit run and fast culprit finding even behind a queue or guard, since a selected presubmit accepts that some combination failures surface later. [cite: paper:taming-google-scale-continuous-testing]
## Avoid
- Adopting a queue to remove red the data says is originating: only 1 of 10 originating reds was confirmed as a combination of two clean merges, with an upper bound of 6 of 10. [own: 1 / 10 confirmed and 6 / 10 bound, from notes/papers/2026-12-13-semantic-merge-conflicts.md section 2.2]
- A queue or merge robot whose workflow files nobody on the team may change; the lane then cannot be tuned or repaired in an incident. [own: a mechanism nobody can edit has no owner when it breaks]
- A queue with no age alarm: an entry waiting longer than 3 run times means the lane is saturated or wedged. [own: 3 x 514 s = 26 minutes, an assumed alarm line above the 2.3 run-time mean wait at 0.7]
## Trade-offs
Direct push has no waiting and no robot, and lets red reach trunk; a queue keeps trunk green by construction and costs latency, CI capacity and an owned component; a pull request per change without a queue pays the latency of a queue with none of its guarantee.

Reversal trigger: Move from direct push to a queue with speculative batching when red-hours exceed 10% of wall-clock over 7 days with stop-the-line in force and more than 50% of red heads still have a red parent, and drop any single-lane design above 5 pushes per hour. [own: 10 percent red is assumed to be the point where waiting on red costs more than a queue; 5 x 514 / 3600 = 0.71]
## Failure modes
- The lane saturates and every push waits. Detect with the age of the oldest queued entry above 26 minutes, or lane utilisation above 0.7 over an hour.
- Direct push lets a red head land and later heads stack on it. Detect with the share of red heads whose parent is red above 50% over 7 days.
- A queue admits a change that was tested against a stale tip. Detect with trunk runs that fail on a head the queue reported green.
- The guard or queue is bypassed under pressure. Detect with the count of bypass flags set per week.
## Alternatives
- Header alternatives is none: the deployable parts of this decision are repository settings, a merge robot and workflow files, none of which is a scaffold module under the tree.
