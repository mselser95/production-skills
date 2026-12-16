---
id: stop-the-line-and-red-trunk-policy
cite: paper:keeping-master-green
evidence: moderate
thresholds: derived
decision: whether pushes to trunk are refused while the newest concluded trunk run is red, who may push the fix, and how the red state is measured and alarmed
tools: none
alternatives: none
related: merge-topology-direct-push-queue-or-pr, regression-test-selection-recall, queueing-utilisation-and-littles-law, ci-concurrency-on-the-trunk-cancel-queue-or-run-every-commit
---
## When
Preconditions: Trunk runs CI on every push, the conclusion of each run is readable by the pusher within seconds, and you have counted red heads by whether their parent was already red. [own: the rule is only enforceable if the red state is readable at push time]
Scale: In a 44 hour window 49 of 61 red heads inherited a red parent (80%), 29 of 41 inherited reds were pushed inside the parent's own CI window, and trunk was red 6.2 of 33.2 hours (18.8%). [own: 49 / 61 = 80%, 29 / 41 = 71% and 6.24 / 33.15 = 18.8%, from notes/papers/2026-12-13-semantic-merge-conflicts.md section 2.1]
## Choose
- Refuse a push while the newest concluded trunk run is red, where cancelled and pending runs are skipped, since the rule exists to stop the chain of heads that stack on a red parent. [cite: paper:keeping-master-green]
- Allow exactly one exception, the push that fixes the red, declared as such in its message, so the line cannot deadlock; the exception is logged and counted. [own: without a fix exemption every pusher is refused and nobody can repair trunk]
- Recover by fix-forward or revert plus culprit finding on post-submit results rather than by growing the presubmit. [cite: paper:taming-google-scale-continuous-testing]
- Track red-hours as red time divided by wall time, red meaning the newest concluded run failed, as a scheduled number and not a one-off query: baseline 6.24 / 33.15 = 18.8%, alarm above 10%. [own: 6.24 / 33.15 = 18.8%; the 10 percent alarm is an assumption]
- Alarm on red age: a red run older than 60 minutes with no fix push is about 7 CI runs of 514 s, and means nobody owns the fix. [own: 3600 / 514 = 7 runs, an assumed one-hour ownership deadline]
- When the status read fails or is older than its cache lifetime, fail closed for a bounded time and print why, so a stale green is not trusted. [own: a stale read at push time can let a push onto a red head]
## Avoid
- Expecting the rule to reduce red that originates in the change itself: 12 of 61 red heads originated, 20%, and stop-the-line leaves them untouched. [own: 12 / 61 = 20%, counted in the semantic-conflicts note]
- Reading the newest run regardless of its conclusion, so a cancelled newest run hides the red one before it. [own: 39 of 150 heads were cancelled by a newer push]
- A bypass flag with no audit trail; count every use of it per week. [own: an unaudited bypass turns the rule into advice]
## Trade-offs
The rule trades push availability for fewer stacked reds: while trunk is red nobody else lands work, so the cost is the red duration times the number of blocked pushers. A fast fix path keeps that cost small; a slow one makes the rule a bottleneck.

Reversal trigger: If red-hours stay above 10% over a 7-day window after the rule is in force, or red runs older than 60 minutes occur more than once a week, move to a queue that cannot admit a red head. [own: 10 percent and one a week are assumed levels at which the rule is not holding; 60 minutes is about 7 runs of 514 s]
## Failure modes
- Nobody owns the fix and every pusher is refused. Detect with a red run older than 60 minutes and no fix push.
- The exemption is used for non-fix pushes. Detect with the weekly count of exempt pushes against the count of reverted or fixed red runs.
- The status cache lags and a push lands on a red head. Detect with pushes whose parent run was red at push time, which should be 0.
- Red-hours climb quietly because the measure runs by hand. Detect with the scheduled red-hours number above 10% over 7 days.
## Alternatives
- Header alternatives is none: the rule is a check in the pre-push script and a number read from CI results, and the scaffold tree ships no module for either.
