# Hygiene gate blind spot: pipelines inside "$( … )" (found 2026-12-08, PR #208)

Protected file: `prod-new/template/scripts/gate-hygiene-fitness.sh` (pinned by TEMPLATE-DIGEST; needs the owner's go-ahead).

## What it misses
```
set -uo pipefail
OUT=$(cat /dev/null)
r="$(printf "%s" "$OUT" | grep -q a && echo no || echo yes)"
```
The gate reports `clean`. Cause: the quote-stripping `sed "s/'[^']*'//g; s/\"[^\"]*\"//g"` at lines ~209 and ~273 pairs the
quotes nested inside `"$( … )"` wrongly and removes the pipeline before the rule sees it.

## Smallest fix (tested by the agent on a scratch copy only)
Prepend `s/"\$(/ $(/g; s/)"/) /g;` to both sed expressions.
With it the gate flags the fixture and, over `scripts _shared prod-new/modules/*/scripts prod-new/template/scripts`, reports
4 GREPQ-UNDER-PIPEFAIL sites: `_shared/probes/skill-sql-live-selftest.sh:277,278`,
`prod-new/modules/db-clickhouse/scripts/clickhouse-live.sh:38`, `prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh:48`.

## Also wanted with the same bump
- Scan the repo's own `scripts` and `scripts/tests` (today: only `_shared/probes`, template scripts, module scripts).
  One finding stands in the way: BASH-N-AS-VALIDATION at `scripts/tests/gate-run-cached-selftest.sh:~1402`, a parse
  pre-check that tells an unparsable mutant from one the cases catch. The gate has NO exemption mechanism: it needs one
  (an inline marker with a reason) or that rule needs to recognise a guard on a mutation.
- Why it matters: this defect class (SIGPIPE under pipefail) caused one CI flake (evidence-shard, measured 6/24000) and
  shows in `_shared/probes/host-vocabulary.sh` (3 of 6 local runs of `make check-fast` failed with Exit 141).
