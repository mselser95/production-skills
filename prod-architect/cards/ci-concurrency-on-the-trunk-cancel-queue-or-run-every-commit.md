---
id: ci-concurrency-on-the-trunk-cancel-queue-or-run-every-commit
cite: doc:github-actions-concurrency
evidence: moderate
thresholds: derived
decision: what a CI workflow does with a trunk push that arrives while an older one is still running, and who then owns the verdict of the commits that never run
tools: none
alternatives: none
related: merge-topology-direct-push-queue-or-pr, stop-the-line-and-red-trunk-policy, landing-serialisation-lock-train-or-queue, queueing-utilisation-and-littles-law
---
## When
Preconditions: You have the trunk push rate per hour, the slot-seconds one full run costs, the runner slot cap, the share of trunk tips that ended with their own concluded run, and how many red onsets had more than one suspect commit. [own: the policy flips on cost per run against suspects per onset, so both must be measured over one window]
Scale: This repository measured one week of trunk CI on 20 hosted slots: 400 of 513 tips (77.8%) had their own concluded run and 113 were cancelled. [own: counts measured on CI in notes/cycles/2026-12-16-verified-by-descendant.md over one week]
## Choose
- Keep one running and one pending per group, with a newer push replacing the pending one, when most tips still end with a verdict and the cancelled ones are bounded: 113 cancelled tips waited a median 3 pushes / 25.9 minutes for a green descendant. [cite: doc:github-actions-concurrency] [own: 3 pushes and 25.9 minutes from the 2026-12-16 note]
- Report the verdict of every landed commit as its own result or as carried by a descendant, never plain green for a commit that was only carried, so a cancelled tip is not read as verified. [own: the carried verdict covers the combined tree, not the commit alone]
- Close the gap on demand: when a red onset has k suspects, run only the k-1 commits without a verdict through a manual trigger; the week needed 14 such runs against 113 cancelled. [own: 14 runs from 9 of 54 onsets with at most 2 runs per onset, measured]
- Choose a run per commit (a group key that includes the commit id) only when the cost fits: 113 x 5300 slot-seconds is about 166 runner-hours a week and the worst extra wait grew from 3 to 32 minutes. [own: 113 x 5300 / 3600 = 166 runner-hours; wait from the fluid model in the note]
- Use a bounded pending queue when every push must eventually run but order matters: the platform keeps up to 100 pending runs in first-in-first-out order and cancels the rest, and the option cannot be combined with cancelling the running one. [cite: doc:github-actions-concurrency]
- Move to a merge queue when the trunk must never be red: it tests each change on the tip it will merge onto, and speculative batches cost extra runs only when something fails. [cite: doc:zuul-gating-speculative-execution] [cite: paper:keeping-master-green]
- Treat the queue invariant as the rule to buy, a repository that always passes all the tests, and price it as a lane of up to 100 concurrent merge-group builds. [cite: doc:graydon-not-rocket-science-rule] [cite: doc:github-merge-queue-settings]
## Avoid
- Cancelling the running run on a trunk push without any verdict report, because the tip that was running then has no result at all and a later red cannot be pinned to a commit. [cite: doc:github-actions-concurrency]
- Assuming a run per commit is cheap because mean utilisation only rises from 17% to 22%; the cost is the peak, where the backlog reached 632 slot-minutes. [own: 17% to 22% and 632 slot-minutes from the fluid model in the note]
- Bisecting every red onset by default; 17% of onsets had an ambiguous culprit, so most need no extra run. [own: 9 of 54 onsets = 17% from the note]
## Trade-offs
One running and one pending costs nothing extra but leaves unverified tips and a bisect when a red appears; a run per commit gives every tip a verdict and costs 166 runner-hours a week plus longer waits at the peak; a merge queue gives a verdict before the merge and adds queue time and a robot; a manual bisect costs a few runs per onset but needs a manual trigger on the workflow. A landed commit with only a descendant verdict is true of the combined tree, not of itself.

Reversal trigger: Move to a run per commit or a queue when red onsets with more than one suspect exceed 25% of onsets, or when a full run costs far fewer than 5300 slot-seconds or the slot cap rises above 20. [own: 25% is an assumed share above which the bisect runs approach the cost of verdicts per commit]
## Failure modes
- A tip is cancelled and a red then lands on a descendant, so the culprit is one of several commits. Detect with the count of red onsets whose suspects lack a concluded run, alerted above 25% of onsets.
- The pending slot is replaced repeatedly during a push burst and the oldest waiting commit never runs. Detect with the number of tips cancelled per week and the median pushes a tip waits for a descendant verdict.
- A run per commit saturates the slot cap and every lander waits on the trunk verdict. Detect with the backlog in slot-minutes and the wait from push to conclusion at the busiest hour.
- A merge queue reports a required check that never arrives because the workflow does not listen for the queue event. Detect with merges stuck pending in the queue past the run time. [cite: doc:github-merge-queue-settings]
## Alternatives
- Nothing in the tree configures workflow concurrency; `monorepo-root` is the nearest module and ships a pipeline without a trunk policy. [tools: monorepo-root]
- A merge queue robot (Bors, Zuul) and a manual bisect trigger: none in tree.
