---
id: landing-serialisation-lock-train-or-queue
cite: paper:keeping-master-green
evidence: anecdotal
thresholds: derived
decision: how to serialise pushes to a shared trunk when one host runs the guard: a lock with a preflight outside it, a batch train under one lock hold, or a merge queue service with speculative builds
tools: none
alternatives: none
related: merge-topology-direct-push-queue-or-pr, ci-concurrency-on-the-trunk-cancel-queue-or-run-every-commit
---
## When
Preconditions: Every pusher is one team's agent on one host, a push runs a guard that can refuse, you log each lock acquisition with wait, hold and outcome, and you know how many branches are ready at once. [own: the three designs differ only in what the lock hold and the queue are charged for, so both must be measured per acquisition]
Scale: In this repository's land-lock log, 35 acquisitions after the redesign landed 23 times, held the lock 3581 s in about 17160 s of window, so the lock was busy 0.21 of the time. [own: 3581 / 17160 = 0.21, window 22:42Z to 03:28Z, measured from land-lock.log lines 14 to 48]
## Choose
- Keep one lock and move every slow, repeatable step out of it (merge of trunk, refresh of stale suites, red-trunk refusal), so the hold pays only for the final re-merge and push. Measured here at 17 guard runs before: 3 allowed, 14 of 17 = 82% not landing, 1831 of 2002 lock seconds = 91% spent on runs that did not land, about 11 lock minutes per landing. [own: n=17 guard runs read from agents' own logs in landing-queue-report.md section 1; 2002 / 3 / 60 = 11.1 minutes]
- Measured after the preflight, content carry (56db3cfc), inside-lock refresh with a hold cap and deferral of container-only suites (d2c793ed): 35 acquisitions, 12 not landing = 34%, 789 of 3581 lock seconds = 22% spent on them, 3581 / 23 / 60 = 2.6 lock minutes per landing, median landing hold 104 s. [own: n=35 acquisitions from land-lock.log lines 14 to 48, one window, no concurrent control, a different instrument than the 17-run baseline]
- Treat the lock-and-preflight result as a gain in lock efficiency only: landings per hour did not change measurably (3.2 per hour over the 13 active hours of the baseline report, 3.3 reported afterwards, the two counted differently). [own: assuming the 3.3 figure given with the dispatch is right, the sample cannot separate 3.2 from 3.3]
- Choose speculation (builds on trunk plus every pending change ahead, disjoint changes landing in parallel) only when the lane is saturated and one host cannot also carry the speculative builds; the literature shows it keeps trunk green by construction, at the price of a predictor and parallel build capacity. [cite: paper:keeping-master-green]
- Choose a batch with culprit finding when change rate exceeds what one run per change can test: several changes share one run and a failed run is bisected to its culprit. [cite: paper:taming-google-scale-continuous-testing]
- Log every acquisition with wait, hold, outcome, attempt, refresh phase and cause before changing the design again; the baseline had no log, which is why it was a sample of whatever agents kept. [own: a design choice made without per-acquisition phases cannot be priced, as the unmeasured merge-and-push time shows]
## Avoid
- Reading landings per hour as the score of a lock redesign while arrivals are bursty: the log has 4 clock hours with acquisitions and a 150 minute gap with none (23:56Z to 02:26Z), so finished branches, not the lock, set the rate. [own: 02:26:55 minus 23:56:17 is about 150 minutes with zero acquisitions]
- Building a batch train or a queue service for a lane that is busy 0.21 of the time: a train amortises the guard over N branches and bisects on red, which pays only when the lock is the bottleneck. [own: 3581 / 17160 = 0.21 busy, and the 2026-12-13 note puts semantic combination failures at about 1 in 10 of combination reds]
- Quoting the post-redesign figures as a rate or a before and after proof: the sample is 35 acquisitions in one night, the redesign landed during the window, the baseline counts guard runs and the later set counts acquisitions, and merge and push time was never timed. [own: n=35 and n=17 differ in unit, so the 82% and 34% are a shape and not a tested difference]
## Trade-offs
The lock with a preflight costs nothing new to run and keeps one writer, but it serves one landing per hold and every refused attempt still takes a turn. A train spends one guard run on N branches and pays a bisect round per bad member, with a new component to own. A queue service buys parallel speculation for a predictor, build capacity and an operator. The papers behind the last two were read from metadata and secondary notes in this repository, not from their bodies, so their mechanisms are cited as design ideas and not as measured gains.

Reversal trigger: Move to a batch train when lock busy time stays above 0.7 over a clock hour and the oldest queued wait exceeds 3 x the 104 s median landing hold = 312 s while landings per hour stay flat; move to a queue service only when one train hold per arrival gap still cannot keep up. [own: assuming 0.7 busy as the knee of a single lane, as in the merge-topology card, and 3 x 104 = 312 s as an alarm]
## Failure modes
- The lock saturates and waits grow while landings stay flat. Detect with wait seconds in land-lock.log: the longest was 515 s of 35 acquisitions after the redesign and 820 s before it, so alert on a wait above 312 s over an hour.
- The not-landing share climbs back to the baseline. Detect with outcome counts per 20 acquisitions in land-lock.log; the baseline was 14 of 17 and the redesign 12 of 35.
- A preflight refreshes suites outside the lock and master moves before the hold, so the in-lock check refuses on stale stamps (3 retry-stale of 35). Detect with the retry-stale outcome count and the refresh phase of each acquisition.
- A pusher takes the lock while master is red and starves the fixer. Detect with the refusals log of the preflight, and treat a refusal as a stop, never a bypass.
- A bad branch inside a batch delays its peers by one bisect round, which a lock-and-preflight lane never charges. Detect with train size against landings per train once a train exists.
## Alternatives
- Header alternatives is none: the lock, the preflight and the stamp carry are scripts of this repository's own landing path, none of them a scaffold module under the tree, and a train or queue service is also none in tree.
