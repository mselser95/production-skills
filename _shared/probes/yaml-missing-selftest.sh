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

# MUTATION CASES: one planted change per COPY of verify-standard.sh; the copy, its lifted blocks and the fixture all live INSIDE one root
# ($tmp/m-<name>), so no relative path can reach another copy. The anchor must hit exactly once and the mutant must differ from the
# original (else FAIL); the copy must pass `bash -n` before it is used (else FAIL). The real block must print EXACTLY <real-want> and the
# mutant EXACTLY <mut-want> (the row line, whitespace-folded), each measured by running it; a crash or any other text is not RED.
mrun() { # root block missing|present -> the first row line of the block run against the copy's own lifted block and helpers
  ( cd "$1/fx" || exit 2
    row() { echo "$1 $2 $3"; }
    declined() { return 1; }
    # shellcheck disable=SC2034
    SPEC=production.yaml
    # shellcheck disable=SC2034
    ctxdir=.prod/context
    _dep_files="deploy/app.yaml"; _compose=""; _chaos_file="chaos/experiments.yaml"
    # shellcheck disable=SC1090
    . "$1/helpers.sh"
    [[ "$3" == missing ]] && export PYTHONPATH="$tmp/noyaml"
    # shellcheck disable=SC1090
    . "$1/$2.sh" ) 2>&1 | grep -E '^(deployment-resource-limits|contract-artifacts|chaos-experiments-declared) ' | head -n 1 | tr -s ' \n' ' ' | sed 's/ $//'
}
mutant() { # name old new block row real-want mut-want
  local md="$tmp/m-$1" r m; mkdir -p "$md"; n=$((n+1))
  if ! OLD="$2" NEW="$3" SRC="$probe" OUT="$md/vs.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$probe" "$md/vs.sh"; then
    bad "mutation $1: anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  bash -n "$md/vs.sh" 2>/dev/null || { bad "mutation $1: the mutant copy does not parse"; return 0; }
  mkdir -p "$md/real" "$md/mut"
  for side in real mut; do
    src="$probe"; [[ $side == mut ]] && src="$md/vs.sh"
    sd="$md/$side"; mkdir -p "$sd"; cp -R "$fx" "$sd/fx"
    sed -n '/^if \[\[ -z "\$_dep_files" && -z "\$_compose" \]\]; then$/,/^fi$/p' "$src" >"$sd/dep.sh"
    sed -n '/^_ca_why=""$/,/^else row "contract-artifacts" FAIL/p' "$src" >"$sd/ca.sh"
    sed -n '/^if declined "chaos_engineering"; then$/,/^fi$/p' "$src" >"$sd/chaos.sh"
    { sed -n '/^PYYAML_MISSING_MSG=/p;/^py_yaml_ok() /p' "$src"; } >"$sd/helpers.sh"
    for f in dep ca chaos helpers; do bash -n "$sd/$f.sh" 2>/dev/null || { bad "mutation $1: lifted $f.sh of the $side copy does not parse"; return 0; }; done
  done
  r="$(mrun "$md/real" "$4" missing)"; m="$(mrun "$md/mut" "$4" missing)"
  if [[ "$r" == "$6" && "$m" == "$7" ]]; then echo "MUTATION-RED: $1"
  else bad "mutation $1 not RED: real='$r' want '$6'; mutant='$m' want '$7'"; fi
}
MSG="PyYAML missing: pip install pyyaml"
# 1. the PyYAML guard of the deployment row always says yes -> the embedded python3 runs and the import error is the evidence
mutant guard-always-ok "py_yaml_ok() { python3 -c 'import yaml' >/dev/null 2>&1; }" 'py_yaml_ok() { true; }' dep deployment-resource-limits \
  "deployment-resource-limits FAIL $MSG" "deployment-resource-limits FAIL the limits parser produced no verdict: Traceback (most recent call last):"
# 2. the missing-PyYAML message blanked -> the row FAILs without naming its fix
mutant message-blanked 'PYYAML_MISSING_MSG="PyYAML missing: pip install pyyaml"' 'PYYAML_MISSING_MSG="unavailable"' chaos chaos-experiments-declared \
  "chaos-experiments-declared FAIL $MSG" "chaos-experiments-declared FAIL unavailable"
# 3. the chaos row's missing-PyYAML branch dropped -> the row runs the embedded python3 anyway
mutant chaos-guard-dropped 'elif ! py_yaml_ok; then
  row "chaos-experiments-declared" FAIL' 'elif false; then
  row "chaos-experiments-declared" FAIL' chaos chaos-experiments-declared \
  "chaos-experiments-declared FAIL $MSG" "chaos-experiments-declared FAIL Traceback (most recent call last):"

[[ $n -ge 4 ]] || { echo "yaml-missing-selftest: FAIL -- only $n checks ran" >&2; exit 1; }
if (( fails )); then echo "yaml-missing-selftest: $fails FAIL" >&2; exit 1; fi
echo "yaml-missing-selftest: ok -- $n case(s)"
