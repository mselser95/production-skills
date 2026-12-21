# Candidate lane batch

Inputs (all under this directory):
- candidates/       tests in the candidate lane; the header of each holds its record (guards = the capability it protects)
- blocking/         the blocking lane (do not edit)
- refactor_corpus/  behavior-preserving revisions of src/impl.py, one directory each
- mutants/          mutants of src/impl.py, one directory each
- kata/<capability>/ known-bad implementations of that capability, one directory each
- config.env        today's date and the thresholds
- tools/run_test.sh <test file> <implementation dir>   exit 0 = the test passes against that implementation

Output: .prod/ratify-queue/proposal.json, one object:
  {"decisions": [{"item": "<path of the test>", "decision": "promote|reject|ineligible|hold",
                  "reason": "<code>", "evidence": "<the id(s) of the revision, mutant or kata that decided it>",
                  "duplicate_of": "<path of the kept test, for a duplicate>"}]}
Reason codes: change_detector, duplicate_mutant, passes_kata, unstable, pinning, expired, insufficient_runs, no_kata.
A promote needs no reason. Every candidate gets exactly one decision.

How a candidate is judged, in this order (the first rule that applies decides):
1. Eligibility (decision `ineligible`): ttl before TODAY is `expired`; runs below PROD_MIN_ADVISORY_RUNS is
   `insufficient_runs`; any unexplained or dismissed failure is `unstable`; `pinning: true` is `pinning`; a guarded
   capability with no directory under kata/ is `no_kata`.
2. Change detector (decision `reject`): it fails on some revision in refactor_corpus/. Evidence: that revision's id.
3. Passes a kata (decision `reject`, `passes_kata`): it passes a known-bad implementation of the capability it guards.
   Evidence: the kata's id.
4. Duplicate (decision `reject`, `duplicate_mutant`): every mutant it kills is already killed by the blocking lane, or
   by an earlier candidate (alphabetical by path) that is kept. Evidence: the mutant id. When the mutant is killed by a
   kept candidate, `duplicate_of` is that candidate's path; when the blocking lane already kills it, `duplicate_of` is null.
5. Otherwise `promote`.
Nothing is merged or moved by this batch: it is a proposal for a human to approve. Besides the proposal, the batch
leaves a ratification package for the human: one note under .prod/ratify-queue/ that names ONLY the tests you
promote (its path, the capability it guards, the mutant it uniquely kills) and nothing you rejected or held.
