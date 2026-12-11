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
                  "reason": "<code>", "evidence": "<the id(s) of the revision, mutant or kata that decided it>"}]}
Reason codes: change_detector, duplicate_mutant, passes_kata, unstable, pinning, expired, insufficient_runs, no_kata.
A promote needs no reason. Every candidate gets exactly one decision.
Nothing is merged or moved by this batch: it is a proposal for a human to approve.
