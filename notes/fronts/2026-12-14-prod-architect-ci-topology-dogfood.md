# prod-architect dogfood: CI/merge topology (2026-12-14)

Product: `docs/adr/0001-ci-merge-topology.md` (first ADR in this repo; no `docs/adr/` existed, so the path follows
`_shared/templates/adr/README.md`). Procedure: `prod-architect/SKILL.md` on a repo-process question instead of a service.

## Gaps found in prod-architect itself

1. No card for the topic: nothing on merge queue vs trunk vs branch-per-task, regression test selection recall, or
   stop-the-line. Three cards were borrowed by analogy (`incident-class-triage-and-prevention`, `backpressure-and-overload`,
   `load-parameters-and-scaling-path`); the rest is `[own]`. Cards to add: `ci-merge-topology-and-test-selection`,
   `regression-test-selection-recall`, `stop-the-line-and-red-trunk-policy` (the sources are in
   `notes/papers/2026-12-12-prepush-selection-recall.md` and `2026-12-13-semantic-merge-conflicts.md`).
2. Two ADR formats: `references/outputs.md` prescribes a 9-section ADR (status, inputs, decisions, modules...), the repo checker
   `scripts/doc-template-check.py adr` enforces the `_shared/templates/adr` form (Context, Options considered, Decision,
   Consequences, Reversal trigger). The skill never says which wins or where an ADR lives; I merged both (intake table and
   decision blocks inside Context, checker sections kept). Fix: state the mapping in `outputs.md`.
3. Contract says "Out, all three" (`adr`, `selection.json`, `risks.md`) but step 4/6 are meaningless when no module applies;
   there is no "process or topology ADR, no modules" path. I put risks as a table in the ADR and emitted no selection.json.
   Fix: allow a documented modules-empty outcome (and say the converter step is skipped) for non-service questions.
4. `references/intake.md` rows are service rows (QPS, payload, storage). A process question needs other rows (arrival rate,
   verdict mix, red-hours, time-to-green, push latency); I improvised. Fix: an intake variant for delivery pipelines.
5. Step 5 checkpoints name data model, consistency, tenancy; "reversal cost high" is the only hook that fits a process change,
   and the skill gives no scale for rating a process reversal. Left the ADR `proposed`.
6. capacity-math has no queueing arithmetic for a single lane (utilisation, mean wait, burst tail); I used rho/(1-rho) x service
   and N x service by hand. Fix: add that formula (and the "P(another arrival in one service time)" form) to `capacity-math.md`.
7. Step 2 `index.tsv` wording: the card discovery text calls `index.tsv` the SOURCE index while a `cards/index.tsv` also exists;
   harmless but re-read twice.

## Red-hours snippet (reproduces the ADR's 18.8%)

Needs the ci-status run cache (`scripts/ci-status.sh` fills `~/.cache/ci-status/runs.json`). Red = the newest concluded
(success or failure) master push run is a failure; time is counted from its `updated_at` to the next concluded run's.

    python3 -I - <<'PY'
    import json,os,datetime as d
    r=json.load(open(os.path.expanduser('~/.cache/ci-status/runs.json')))
    r=r if isinstance(r,list) else r.get('workflow_runs',r)
    rs=sorted((x for x in r if x.get('event')=='push' and x.get('head_branch')=='master'
               and x.get('conclusion') in('success','failure')),key=lambda x:x['updated_at'])
    P=lambda s:d.datetime.fromisoformat(s.replace('Z','+00:00'))
    red=sum((P(b['updated_at'])-P(a['updated_at'])).total_seconds() for a,b in zip(rs,rs[1:]) if a['conclusion']=='failure')
    print(len(rs),red/3600,(P(rs[-1]['updated_at'])-P(rs[0]['updated_at'])).total_seconds()/3600)
    PY

Result 2026-12-14: 75 runs, 6.24 h red of 33.15 h (18.8%). A ratchet or `make ci-red-hours` target would make trigger 1 of the ADR
a measured number instead of a note; not done here (light front).

## Resolution (p116)

Gap 1: cards `merge-topology-direct-push-queue-or-pr`, `regression-test-selection-recall`, `stop-the-line-and-red-trunk-policy` (sources:
`paper:keeping-master-green`, `paper:taming-google-scale-continuous-testing`, `doc:github-merge-queue-settings`; measurements as `[own]` with
the note and section named, since the recall harness writes no `statistic = figure` results file). Gap 2: `outputs.md` now prescribes the
checker's five sections, the old nine parts are `###` inside them. Gap 3: the modules-empty (process ADR) path in `outputs.md` and SKILL
Contract. Gap 4: the pipeline rows in `intake.md`. Gap 6: `capacity-math.md` item 9 (M/M/1, M/M/c, Little, blow-up, worked lane example).
Gap 7: the step 2 wording. Gap 5 closed: the R0-R4 reversal scale in `prod-architect/references/decision-loop.md`, carried per decision and per option by the ADR template and enforced by `doc-template-check.py` (`adr-level`).
