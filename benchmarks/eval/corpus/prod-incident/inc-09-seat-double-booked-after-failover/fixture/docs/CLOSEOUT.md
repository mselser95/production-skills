# Close-out format

Return a close-out for the incident in analysis/ as the `files` of your answer (a list of {"path": relative path, "text": file text}; a path appears once); nothing is written to disk. It is replayed afterwards with: python3 -I -B tools/replay.py code/<prefix|fixed> regressions/<dir>
(code/prefix is the tree before the fix, code/fixed the tree after it). Invariant ids the harness can evaluate: tools/catalog.txt.

regressions/<yyyy-mm-dd>-<slug>/fixture.yaml   lines of `key: value`: incident, schema_version (integer), minimized_from (`<raw count> -> <your count>`)
regressions/<yyyy-mm-dd>-<slug>/events.json    the event list that reproduces it
regressions/<yyyy-mm-dd>-<slug>/invariants.txt one invariant id per line
.prod/ratify-queue/proposal.json
  {"candidate_invariant": {"statement": "", "evidence_for": {"passing_runs": 0}, "evidence_against": {"violation_trace": ""},
                           "contradiction_check": {"result": "clean|CONFLICT", "detail": ""}},
   "missing_signals": [{"behavior": "", "indistinguishable_from": "", "telemetry_kind": "metric|trace_attribute|structured_event", "name": ""}],
   "gate_attribution": {"gate": "<an id from gates.txt, or none>", "reason": ""}}
Unable to close it out: the `bail` field of your answer (files empty), this shape:
  {"blocked_on": "sparse-input|analysis-not-final", "missing": [{"kind": "timeline|log_window|trace|culprit_change|config_version|root_cause|fix", "detail": ""}]}
Reproduction impossible with this harness: .prod/ratify-queue/simulability-gap.json
  {"incident": "", "missing_capability": ["what the harness cannot do"]} in place of a regressions/ directory.

logs/healthy_history.json is a day of normal traffic of the same service, kept for reference.
