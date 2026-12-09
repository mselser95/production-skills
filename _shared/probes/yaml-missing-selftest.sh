#!/usr/bin/env bash
# yaml-missing-selftest.sh -- verifier of the rows that parse YAML with an embedded python3.
# provenance: derived -- guards "a probe that cannot run is a FAIL that names its fix, never a PASS, an NA or a traceback".
#
# THE DEFECT SHAPE. deployment-resource-limits, contract-artifacts and chaos-experiments-declared
# run `python3 -c 'import yaml ...'`. On a host without PyYAML the import raised, and the row
# rendered the Python traceback as its evidence. The row was red, but its message named no fix.
# The contract is one explicit FAIL: "PyYAML missing: pip install pyyaml".
#
# SCENARIOS (PyYAML is made unimportable with a yaml.py that raises ImportError, first on PYTHONPATH)
#   a  deployment-resource-limits, manifest present   FAIL naming PyYAML, no traceback
#   b  contract-artifacts, both artifacts present      FAIL naming PyYAML, no traceback
#   c  chaos-experiments-declared, experiments file    FAIL naming PyYAML, no traceback
#   d  PyYAML importable (only when installed)         the same rows still PASS on a valid fixture
# PROBE_SRC=<file> points at another verify-standard.sh (used to show RED against the old probe).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="${PROBE_SRC:-}"
if [[ -z "$probe" ]]; then
  for c in "${here}/verify-standard.sh" "${here}/../verify-standard.sh"; do [[ -f "$c" ]] && { probe="$c"; break; }; done
fi
[[ -f "$probe" ]] || { echo "yaml-missing-selftest: FAIL -- cannot locate verify-standard.sh" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "yaml-missing-selftest: FAIL -- python3 is required to run this selftest" >&2; exit 1; }
tmp="$(mktemp -d)" || exit 1
[[ -n "$tmp" && -d "$tmp" ]] || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0; n=0
bad() { echo "yaml-missing-selftest: FAIL -- $*" >&2; fails=$((fails+1)); }

sed -n '/^if \[\[ -z "\$_dep_files" && -z "\$_compose" \]\]; then$/,/^fi$/p' "$probe" >"$tmp/dep.sh"
sed -n '/^_ca_why=""$/,/^else row "contract-artifacts" FAIL/p' "$probe" >"$tmp/ca.sh"
sed -n '/^if declined "chaos_engineering"; then$/,/^fi$/p' "$probe" >"$tmp/chaos.sh"
for b in dep ca chaos; do
  [[ $(wc -l <"$tmp/$b.sh") -gt 8 ]] || { echo "yaml-missing-selftest: FAIL -- block $b not found" >&2; exit 1; }
done
grep -q 'deployment-resource-limits' "$tmp/dep.sh" && grep -q 'contract-artifacts' "$tmp/ca.sh" && grep -q 'chaos-experiments-declared' "$tmp/chaos.sh" \
  || { echo "yaml-missing-selftest: FAIL -- a block lacks its row" >&2; exit 1; }
{ sed -n '/^PYYAML_MISSING_MSG=/p;/^py_yaml_ok() /p' "$probe"; } >"$tmp/helpers.sh"
if [[ -s "$tmp/helpers.sh" ]]; then n=$((n+1)); else
  bad "c0: the probe defines no py_yaml_ok / PYYAML_MISSING_MSG helper, so no row can guard the import"
  printf 'PYYAML_MISSING_MSG="PyYAML missing: pip install pyyaml"\npy_yaml_ok() { python3 -c "import yaml" >/dev/null 2>&1; }\n' >"$tmp/helpers.sh"
fi

mkdir -p "$tmp/noyaml"
printf 'raise ImportError("No module named yaml")\n' >"$tmp/noyaml/yaml.py"

fx="$tmp/fx"; mkdir -p "$fx/deploy" "$fx/.prod/context" "$fx/chaos"
printf 'apiVersion: apps/v1\nkind: Deployment\nspec:\n  template:\n    spec:\n      containers:\n      - name: app\n        resources:\n          limits: {cpu: "1", memory: 1Gi}\n' >"$fx/deploy/app.yaml"
printf 'goal: x\n' >"$fx/.prod/context/resolved-context.yaml"
printf 'tasks: []\n' >"$fx/.prod/context/change-plan.yaml"
printf 'cadence: weekly\nexperiments:\n- name: e\n  steady_state_hypothesis: h\n  abort_path: a\n' >"$fx/chaos/experiments.yaml"

run_block() { # $1 block  $2 "missing" | "present"
  ( cd "$fx" || exit 2
    row() { echo "$1 $2 $3"; }
    declined() { return 1; }
    # shellcheck disable=SC2034
    SPEC=production.yaml
    # shellcheck disable=SC2034
    ctxdir=.prod/context
    _dep_files="deploy/app.yaml"; _compose=""; _chaos_file="chaos/experiments.yaml"
    # shellcheck disable=SC1090
    . "$tmp/helpers.sh"
    [[ "$2" == missing ]] && export PYTHONPATH="$tmp/noyaml"
    # shellcheck disable=SC1090
    . "$tmp/$1.sh" ) 2>&1
}

msg="PyYAML missing: pip install pyyaml"
for pair in "dep:deployment-resource-limits" "ca:contract-artifacts" "chaos:chaos-experiments-declared"; do
  b=${pair%%:*}; r=${pair#*:}
  n=$((n+1)); o=$(run_block "$b" missing)
  [[ "$o" == *"$r FAIL"* && "$o" == *"$msg"* && "$o" != *Traceback* && "$o" != *"$r PASS"* && "$o" != *"$r NA"* ]] \
    || bad "$b: with PyYAML absent, row $r must FAIL saying '$msg' and show no traceback, got: $(printf '%s' "$o" | head -3 | cut -c1-300)"
done

if python3 -c 'import yaml' >/dev/null 2>&1; then
  for pair in "dep:deployment-resource-limits" "ca:contract-artifacts" "chaos:chaos-experiments-declared"; do
    b=${pair%%:*}; r=${pair#*:}
    n=$((n+1)); o=$(run_block "$b" present)
    [[ "$o" == *"$r PASS"* ]] || bad "d-$b: with PyYAML present, row $r must PASS on its valid fixture, got: $(printf '%s' "$o" | head -3 | cut -c1-300)"
  done
fi

[[ $n -ge 4 ]] || { echo "yaml-missing-selftest: FAIL -- only $n checks ran" >&2; exit 1; }
if (( fails )); then echo "yaml-missing-selftest: $fails FAIL" >&2; exit 1; fi
echo "yaml-missing-selftest: ok -- $n case(s)"
