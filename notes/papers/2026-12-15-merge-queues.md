# Merge queues and landing: what the literature says about the land-lock

2026-12-15. Front: SE papers + CI/CD. Source report: the day's landing-queue research. Honesty marks: **read** = the source was
opened today; **from abstract** = metadata and abstract only; **secondary** = recalled or taken from another document. No paper body
here is marked read: Crossref confirmed each DOI and title, nothing more.

## Mechanisms

- Uber SubmitQueue, Ananthanarayanan et al., "Keeping Master Green at Scale", EuroSys '19 (`paper:keeping-master-green`,
  doi 10.1145/3302424.3303970). **Secondary.** Changes queue in order; builds run on speculative trees "master plus every pending change
  before this one"; a learned model picks the likely path; a change lands only when its path is confirmed, and changes with disjoint
  build targets land in parallel. Master stays green by construction.
- Google TAP, Memon et al., "Taming Google-Scale Continuous Testing", ICSE-SEIP 2017 (`paper:taming-google-scale-continuous-testing`).
  **Secondary.** Tests are chosen from the changed files by dependency analysis; at Google's change rate several changes share one test
  run, and a failed run is bisected to the culprit.
- bors / homu (https://bors.tech/, the bors-ng README). **Read** (live, 2026-12-15). Approved PRs are lumped into a batch, built once as
  a merge commit on a `staging` branch, and main fast-forwards on green. On red the batch is split in two and requeued.
- GitHub merge queue (docs "Managing a merge queue"). **Read** (live). Each queued PR gets a merge-group branch = base plus the PRs
  ahead of it; settings are build concurrency, group size and a wait time to reach the minimum group.
- Chromium CQ (cq.md, luci-go cv README). **Read** (live). Dry run and full run on a rebased CL; a passing dry run is REUSED at submit
  when the patchset is equivalent. Reuse and curation, not a bisecting batch.

## What this repo built today

- `land-lock.sh` + preflight, merge commit **4b25c043** (p216): before taking the lock it merges master, refuses on a red master and
  refreshes stale suites OUTSIDE the lock, so lock time is spent only on the push. This is the "do the speculative work before the
  serialised step" idea, with one lane and no prediction.
- Content carry, **56db3cfc**: a suite stamp stays valid across a rebase, an untracked file or a stale ref when the files it reads are
  unchanged. It plays the role of CQ's build reuse: a passing result is carried while its inputs are the same.
- Measured in the report: 25 lock acquisitions gave about 4 landings and about 91 percent of the lock seconds went to attempts that
  ended blocked. That sample is small (agents' own logs; land-lock itself kept no log then), so the figure is a shape, not a rate.

## Open questions

1. Would a bors-style train (one guard run over the union of N ready branches, bisect on red) beat the preflight? The candidate
   tree has to pass the same content-scoped guard; the cost is one bisect round per bad member. Untested: no train was run.
2. SubmitQueue builds in parallel on predicted trees; with about 6 queued branches and a saturated host, is parallel speculation
   worth more than the single-lane train? Needs the host's spare capacity, which was not measured.
3. Semantic conflicts between two members show only on the candidate (`notes/papers/2026-12-13-semantic-merge-conflicts.md` put it at
   roughly 1 in 10 combination reds); does a train raise that share?
4. Merge and push time inside the lock is unmeasured. Log every acquisition with its phases before choosing.

## Further sources (added 2026-12-21, merged from a duplicate note)

All cited from memory (unverified); none was opened.

- Graydon Hoare, "The not rocket science rule of software engineering" (2009, blog post). Cited from memory (unverified).
  The rule: automatically maintain a repository of code that always passes all the tests; a bot tests the candidate
  merged with the current trunk and only then advances trunk. bors and bors-ng, read above, implement it.
- Winters, Manshreck, Wright, "Software Engineering at Google" (O'Reilly, 2020), ch. 11 and ch. 23. Cited from memory
  (unverified). Presubmit runs the affected tests before a change reaches trunk; TAP runs the downstream tests after
  submit and flags culprits; a broken trunk is fixed or rolled back first. Details beyond the book (unverified).
- Flaky tests, cited from memory (unverified): Luo, Hariri, Eloussi, Marinov, "An Empirical Analysis of Flaky Tests"
  (FSE 2014; async wait, concurrency and test order lead the root causes); Micco, "The State of Continuous Integration
  Testing @Google" (2017 talk, slides only; percentages unverified); Lam, Winter, Wei, Marinov, Zhou, Mesbah, "A Study
  on the Lifecycle of Flaky Tests" (ICSE 2020; flaky failures cluster and recur). A flaky check breaks a queue twice:
  it ejects a good change and poisons every speculative build behind it, so blind retry hides a recurring defect. The
  Google Testing Blog post is cited in `2026-12-11-ci-duration-budgets.md`.
- Related notes: `2026-12-21-red-trunk-hold-and-landing-deadlock.md` (the red-trunk case).
