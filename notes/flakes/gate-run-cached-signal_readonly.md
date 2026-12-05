# Flake: gate-run-cached-selftest `signal_readonly` (readonly/INT)

- **Seen:** 2026-12-05, PR #76, run 47507254459, job 145634244398, head fdd41bc8 (shard 1).
- **Symptom:** `the signal the gate received: got [] want [INT]`. In the same case, the wrapper rc and the INTERRUPTED log checks passed; the sibling case `relay_int` passed.
- **Not from the change:** batch 5 touches neither scripts/tests/gate-run-cached-selftest.sh nor scripts/gate-run-cached.sh.
- **Not reproduced:** 10 idle runs + 10 loaded runs of the full suite, plus 60 runs of the case alone at --cpus 0.3 with 4 burners, all in ps-ci:26.04. Never seen in the 7 failed runs of the last 60 pr.yaml runs.
- **Leading hypothesis (unproven):** `stop_pids` escalates to KILL after 2 s (gate-run-cached.sh:628-640) before rec.sh's INT trap writes `got`, on a slow CI runner. Alternative: the INT reaches the wrapper before `gpid=$!`.
- **Next:** make the case observable (record a timestamp when the trap fires, and log whether KILL escalation happened), so the next occurrence names the mechanism; then fix the ordering, not a sleep. NOT retried.
- **Log excerpt:** gate-run-cached-signal_readonly-2026-12-05.log
