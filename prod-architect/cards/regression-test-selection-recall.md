---
id: regression-test-selection-recall
cite: paper:taming-google-scale-continuous-testing
evidence: moderate
thresholds: derived
decision: how a presubmit or pre-push check selector is judged and improved: recall of failures first, cost second, with a post-submit net behind it
tools: none
alternatives: none
related: merge-topology-direct-push-queue-or-pr, stop-the-line-and-red-trunk-policy, queueing-utilisation-and-littles-law
---
## When
Preconditions: A selector picks a subset of checks from the files a change touches, every check also runs post-submit, and you can list the failing checks of recent trunk runs with the head that first showed each. [own: recall is computed from post-submit failures, so they must be recorded per check]
Scale: This repository's guard chooses among 122 checks, and measured first-seen recall was 10 of 30 = 33%, then 16 of 30 = 53% after two data fixes. [own: 10 / 30 = 33% and 16 / 30 = 53%, from notes/papers/2026-12-12-prepush-selection-recall.md]
## Choose
- Judge a selector on recall, the share of checks that failed which it had selected, before judging its cost; a selector that is fast and misses half the failures moves the work to the post-submit run. [cite: paper:taming-google-scale-continuous-testing]
- Compute recall from post-submit failures, counting an item once at the head where it first failed, because a red run repeats on every later head and would score the same miss many times. [own: 49 of 61 red heads inherited their red, so counting every failing head would triple-count]
- Report the view without environment-only failures next to the total: 8 of 30 first-seen items could not be selected by any file rule, which moves recall from 53% to 73%. [own: 16 / 30 = 53% and 16 / 22 = 73%]
- Close the gap with data, not wider rules: every first-seen miss adds a dependency row for the check that failed; a catch-all row that selects on every change is safe but is the reason a time budget cannot afford the check. [own: 110 catch-all rows out of 122 leave the selector no information]
- Always print what the selector deferred and run it post-submit: selection is a pre-submit filter with a broad post-submit net, and the miss rate is something to measure there. [cite: paper:taming-google-scale-continuous-testing]
- Pair selection with the trunk rule that stops pushes onto a red head, so a miss costs one red head and not a chain of them. [cite: paper:keeping-master-green]
## Avoid
- Estimating recall from the breakages someone noticed and reported; the unnoticed misses are the ones that matter. [own: survivorship in a hand-picked sample inflates recall]
- Weakening or skipping a check to raise recall or cut latency; a missing check scores as a miss, so recall can only be raised by selecting more or by making the check cheaper. [own: removing a failing check from the denominator hides the miss]
- Reading the interval view (any head since the last green) as the recall of the head under test; it is an upper bound, since the culprit is often an earlier head. [own: 10 of 29 own-head items rose to 15 of 29 in the interval view]
## Trade-offs
High recall costs latency per push or a dependency tracer to maintain; low recall is cheap and relies on post-submit and a trunk-red rule to recover. Recall is a tracked number with a floor, not a one-time property.

Reversal trigger: When first-seen recall stays below 50% in two consecutive measurements, stop paying for the selector and run trunk with post-submit plus the stop-the-line rule; raise the floor once recall holds above 70% for a month. [own: 50 percent is assumed as the point where a coin flip decides what the guard catches; 70 percent is an assumed target]
## Failure modes
- A new shared table or script is added and no row maps it, so a break reaches CI. Detect with recall computed on each post-submit failure and below 50% in the window.
- The selector's own estimate drifts from measured check times and the wall budget silently defers more. Detect with the share of checks deferred per push rising above its trailing mean.
- Environment-only failures are counted as selection misses and push work in the wrong direction. Detect with the environment-only share of failing items reported on its own line.
## Alternatives
- Header alternatives is none: the selector is a script and a table in the repository that owns it, and the scaffold tree ships no test-selection module.
