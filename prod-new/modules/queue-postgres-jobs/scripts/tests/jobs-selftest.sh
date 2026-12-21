#!/usr/bin/env bash
# jobs-selftest.sh -- hermetic proof that the queue-postgres-jobs module is intact AND that its check and its properties can fail.
# Thin wrapper over jobs_selftest.py (one python process). Each RED case breaks one guarded thing in a scratch copy of the real module,
# asserts the edit applied, and requires the check to print `FAIL <RULE>:` for the rule that guards it; each MUTANT case breaks the
# pure logic and requires the property tests to go red (its control, the unmutated copy, must be green); each GREEN / NO-OP case makes
# an honest edit and requires `FAIL 0`. Also runs the Python properties, and the Go properties, promtool and shellcheck when they are on PATH.
# Env: SELFTEST_ONLY=<regex> runs only the cases whose name matches and FAILS when it matches none;
#      SELFTEST_COUNT_ONLY=1 prints `would run: N ok, S skipped` from the same case list and the same preconditions, and runs nothing.
# Final line: `N ok, M failed, S skipped` (a skipped case is never counted as ok). Exit 0 none failed, 1 a case failed.
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# MUTATION CASES on the gate itself (jobs_check.py): one planted change per COPY of the check; the key fixture must go RED
# (the real check refuses it, the mutant accepts it). An anchor not found exactly once, or a mutant identical to the original, FAILS loudly
# (no MUTATION-RED line for it). Run only on a full run: SELFTEST_ONLY / SELFTEST_COUNT_ONLY keep the python suite's own contract.
if [[ -z "${SELFTEST_ONLY:-}" && -z "${SELFTEST_COUNT_ONLY:-}" ]]; then
mod="$(cd "$here/../.." && pwd)"
S="$(mktemp -d "${TMPDIR:-/tmp}/jobs-mut.XXXXXX")" || exit 2
trap 'rm -rf "$S"' EXIT
pyout="$S/py.out"
python3 -I -B -u "$here/jobs_selftest.py" "$@" >"$pyout" 2>&1; pyrc=$?
grep -vE '^[0-9]+ ok, [0-9]+ failed, [0-9]+ skipped$' "$pyout"
read -r pyok pybad pyskip < <(sed -nE 's/^([0-9]+) ok, ([0-9]+) failed, ([0-9]+) skipped$/\1 \2 \3/p' "$pyout" | tail -n 1)
ok=${pyok:-0}; fail=${pybad:-0}; skipped=${pyskip:-0}; [[ $pyrc -eq 0 || $fail -gt 0 ]] || fail=$((fail+1))
mutant() { # name old new fixture-fn : the fixture edits the scratch module $S/fx; want real rc!=0 AND the mutated copy rc==0
  local m="$S/mut-$1.py" real=0 mutd=0 caught=0
  if ! OLD="$2" NEW="$3" SRC="$mod/scripts/jobs_check.py" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$mod/scripts/jobs_check.py" "$m"; then
    echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)"; fail=$((fail+1)); return 0
  fi
  rm -rf "$S/fx"; mkdir "$S/fx"; (cd "$mod" && tar -cf - --exclude=__pycache__ .) | tar -xf - -C "$S/fx"
  "$4"
  python3 -I -B "$mod/scripts/jobs_check.py" --root "$S/fx" --only LAYOUT >/dev/null 2>&1 || real=1
  python3 -I -B "$m" --root "$S/fx" --only LAYOUT >/dev/null 2>&1 && mutd=1
  [[ $real -eq 1 && $mutd -eq 1 ]] && caught=1
  if [[ $caught -eq 1 ]]; then ok=$((ok+1)); echo "MUTATION-RED: $1"; else fail=$((fail+1)); echo "FAIL [mutation $1 not RED] (real refuses=$real, mutant accepts=$mutd)"; fi
}
fx_file_missing() { rm -f "$S/fx/scripts/jobs-live.sh"; }
fx_bytecode() { printf 'x' >"$S/fx/jobs/stale.pyc"; }
fx_stray_file() { printf 'x' >"$S/fx/stray.txt"; }
# 1. the missing-file report dropped -> a module with a file gone would pass LAYOUT
mutant layout-missing-not-reported 'out.append("LAYOUT: missing %s" % f)' 'pass' fx_file_missing
# 2. the bytecode refusal dropped -> a committed .pyc would pass LAYOUT
mutant layout-bytecode-allowed 'if "__pycache__" in rel or rel.endswith(".pyc"):' 'if False:' fx_bytecode
# 3. the outside-the-placement refusal dropped -> a stray root file would pass LAYOUT
mutant layout-stray-file-allowed 'if rel != "module.json" and not rel.startswith(("jobs/", "scripts/")):' 'if False:' fx_stray_file
echo "$ok ok, $fail failed, $skipped skipped"
[[ $fail -eq 0 ]]; exit
fi
exec python3 -I -B -u "$here/jobs_selftest.py" "$@"
