# A fitted CI model decides only inside its fitted range (2026-12-16)

Front: SE papers. Trigger: a linear shard-time model fitted only on 32-shard CI runs chose 16 shards. It predicted a 108 s largest
shard; the measured median of 7 runs was 244 s (all 7: 242 s), the run wall was 418 s against 334 s, and the change was reverted
(`notes/cycles/2026-12-16-ci-wall-trend.md`). Two faults: the fit was extrapolated (weight sums 100-190 s at fit, 110-374 s at 16
shards) and the model had no queue term (cap of 20 hosted jobs, queue median no lower at 16 shards).

Marks: **read** = abstract fetched 2026-12-16 from Crossref, OpenAlex, Semantic Scholar or the publisher record; nothing
below was read in full, so every claim is the abstract's. DOIs resolve in Crossref.

## Sources (ids in `prod-architect/cards/index.tsv`)

1. Calotoiu, Hoefler, Poke, Wolf, "Using automated performance modeling to find scalability bugs in complex codes", SC 2013,
   https://doi.org/10.1145/2503210.2503277 (`paper:automated-empirical-performance-modeling`, new). Empirical models generated per
   program part identify the parts that will lose performance at larger core counts; scalability bugs show up only when scaling is
   attempted. A model is a way to find where to look at scale, not a measurement there.
2. McIntosh, Kamei, "Are Fix-Inducing Changes a Moving Target?", IEEE TSE 44(5), 2018, https://doi.org/10.1109/TSE.2017.2693980
   (`paper:jit-defect-prediction-moving-target`, new). Models assume past data resemble future data; discriminatory power and
   calibration drop considerably a year after training; retrain within three months, and use six months or more of history for
   stability.
3. Schermann, Cito, Leitner, Zdun, Gall, "We're doing it live", Information and Software Technology 99, 2018,
   https://doi.org/10.1016/j.infsof.2018.02.010 (`paper:continuous-experimentation-practice`, new). Canary releases and gradual
   rollouts run the new version on a subset and decide on the data collected; the study is 31 interviews and 187 survey responses.
4. Leitner, Cito, "Patterns in the Chaos", ACM TOIT 16(3), 2016, https://doi.org/10.1145/2885497
   (`paper:iaas-performance-variation-predictability`, new). 15 hypotheses on performance variation in public IaaS clouds, tested on
   four providers: substantial differences between providers, and multitenancy with a dramatic effect on predictability for some.
5. Graham, "Bounds on Multiprocessing Timing Anomalies", SIAM J. Appl. Math. 17(2), 1969, https://doi.org/10.1137/0117039
   (`paper:graham-multiprocessing-timing-anomalies`, already in the index and cited by `ci-shard-packing-under-contention`; cited,
   not duplicated). Makespan floor and list-scheduling bound on identical processors. Also cited: Dean, Barroso, "The Tail at
   Scale" (`paper:tail-scale`) and Candido et al. (`paper:test-suite-parallelization-open-source`), both already indexed.

Not added: Jain's book (no abstract to fetch, only a review in Crossref); Machalica et al. (`paper:predictive-test-selection`) is
already indexed and concerns selection, not time.

## Where each lands

| Source | Implication for us | Files |
|---|---|---|
| Calotoiu | Store the fitted input box with each fit; refuse a decision outside it | `scripts/shard-model.py`, `benchmarks/shard-model.tsv`, `make shard-plan-check` |
| McIntosh | A fit carries the date of its newest run; an old fit does not decide | `benchmarks/shard-model.tsv`, `make shard-model-fit` |
| Schermann | A change outside the range is a canary on a subset, judged on measured runs | `.github/workflows/pr.yaml` (`EVIDENCE_SHARDS`), `notes/cycles/` |
| Leitner | Compare against a window of runs and report spread; one run is no evidence | `make ci-wall-trend`, `notes/cycles/` |
| Graham, Tail at Scale | Floor = max(work over real slots, longest shard); add a queue term | `scripts/shard-model.py` |

## The three rules

1. **A model may only decide a change inside its fitted range; outside it, run a canary and measure first.** Each fit records the
   min and max of its inputs (shard count, weight sum and max weight per shard); `make shard-plan-check` prints both and refuses
   to approve a plan whose inputs leave the box, naming the canary as the next step. Cards: `ci-model-fitted-range-gate`,
   `ci-model-canary-before-change`. (Calotoiu, Schermann, McIntosh.)
2. **A prediction is a hypothesis with a baseline and a spread, not a number.** The canary runs on a branch or dispatch, compares
   run wall median and max shard with the last 12 green runs of the old setting, reports the spread, and is not read from fewer than
   a preset count of runs. A fit is stamped with its newest-run date and refit after a reweigh or runner-image change. Card:
   `ci-model-refit-window-and-variance`. (Leitner, McIntosh, Schermann.)
3. **A wall model for bounded workers needs a queue term and a floor.** Predict the run wall as at least max(total work over the
   slots the run really gets, longest shard); fewer shards do not free slots that the other jobs of the run take. Card:
   `ci-shard-count-queue-and-makespan-floor`. (Graham, Dean et al., Candido et al.)

Not done here: no code change to `scripts/shard-model.py` (another task owns it); the gate, the date stamp and the queue term are
described in the cards as "none in tree".
