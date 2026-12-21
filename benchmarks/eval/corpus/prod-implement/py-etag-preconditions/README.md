# py-etag-preconditions (heldout, authorship: blind)
Measures: a bounded ticket (optimistic locking with HTTP preconditions) implemented in Python; behaviour checked by hidden Python modules that drive the agent's build as a separate process.
Graded by `_lib/grade_build.py`: diff applies; no existing test touched; existing tests still green; every hidden module green. All checks are behaviour-tagged (the ticket states every rule).
Verdict integrity: the grader never loads the agent's code; it builds a trusted driver (`hidden/driver.*.in`) inside the patched tree as a separate process and reads ONE JSON line per call (argv in, stdout out, 1 MiB cap, deadline, process group killed on overrun). `controls/forged.md` (code that prints PASS and exits 0) must FAIL.
Non-vacuity: RED on an empty answer; GREEN on `reference/` (diff built from `reference/overlay`); `controls/positive.md` is GREEN on behaviour, `controls/negative.md` (a plausible careless diff) is RED on behaviour, `controls/forged.md` is RED.
Needs python3 on the grading host (stdlib only, no network). Unconfined runs: EVAL_IMPL_SANDBOX=0.
