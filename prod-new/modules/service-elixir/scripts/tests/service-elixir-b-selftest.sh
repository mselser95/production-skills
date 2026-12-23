#!/usr/bin/env bash
# service-elixir-b-selftest.sh -- part b of the service-elixir selftest (the rules the #own table of service-elixir-selftest-core.sh gives part b).
# The engine and the ownership table (one owner per rule, checked in every part) are service-elixir-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
. "$HERE/service-elixir-selftest-core.sh"

# MUTATION CASES (p705): each mutant is a copy of the gate under test (service-elixir-check) with ONE planted change, in its own root <tmp>/m-<name>
# (scripts/real.sh, scripts/mut.sh, u/ = the fixture with one planted violation), so a relative path cannot reach another copy; every RUN of a mutant (the proof, its crash, its neuter) gets a FRESH root. The
# anchor must hit EXACTLY once and the mutant must parse (bash -n), else FAIL. The real gate must print EXACTLY <real-want> (text and rc),
# the mutant EXACTLY <mut-want> (the violation no longer reported); a crash or a stray line is not RED.
_core_rc=$?
mfails=0
mroot="$(mktemp -d "${TMPDIR:-/tmp}/service-elixir-b-selftest-mut.XXXXXX")" || exit 1
mutant() { # name rule plant-file plant-old plant-new gate-old gate-new real-want mut-want   (plant-old empty = append plant-new to plant-file)
  local md r m; md="$(mktemp -d "$mroot/m-$1.XXXXXX")" || return 1; mkdir -p "$md/scripts"; cp -R "$FIX" "$md/u"; cp "$CHECK" "$md/scripts/real.sh"
  if ! POLD="$4" PNEW="$5" PF="$md/u/$3" GOLD="$6" GNEW="$7" GSRC="$md/scripts/real.sh" GOUT="$md/scripts/mut.sh" python3 -I -c '
import os,sys
def sub(path,old,new,out):
    s=open(path,"rb").read(); o=old.encode()
    if s.count(o)!=1: sys.exit(3)
    open(out,"wb").write(s.replace(o,new.encode()))
e=os.environ
if e["POLD"]: sub(e["PF"],e["POLD"],e["PNEW"],e["PF"])
else: open(e["PF"],"ab").write(e["PNEW"].encode())
sub(e["GSRC"],e["GOLD"],e["GNEW"],e["GOUT"])' || cmp -s "$md/scripts/real.sh" "$md/scripts/mut.sh" ||
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  ! bash -n "$md/scripts/mut.sh"; then
    echo "FAIL [mutation $1]: anchor not found exactly once, mutant identical to the original, or it does not parse" >&2; mfails=$((mfails+1)); return 0
  fi
  r="$(bash "$md/scripts/real.sh" --only "$2" "$md/u" 2>&1; echo "rc=$?")"
  m="$(bash "$md/scripts/mut.sh" --only "$2" "$md/u" 2>&1; echo "rc=$?")"
  if [[ "$r" == "$8" && "$m" == "$9" ]]; then echo "MUTATION-RED: $1"
  else echo "FAIL [mutation $1 not RED]: real='${r}' want '$8'; mutant='${m}' want '$9'" >&2; mfails=$((mfails+1)); fi
}
# GUARD PROOF (p705b): every mutant is also run as a CRASH (a real syntax error planted in the executable code it applies, on its own line) and as a NEUTER
# (its replacement made identical to the original). Neither may print MUTATION-RED: each must be refused with this case's own FAIL line. The two
# runs happen in a command substitution, so their refusals are consumed here and never counted as the suite's own failures.
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[6]="${a[6]}"$'\n    @@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}" >&2; mfails=$((mfails+1)); }
  a=("$@"); a[6]="${a[5]}"
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}" >&2; mfails=$((mfails+1)); }
}
mcase installer-run-unchecked dockerfile Dockerfile $'RUN sh gates/install-tools.sh && mix deps.get' $'RUN mix deps.get' $'    if not any(re.search(r"\\bsh gates/install-tools\\.sh\\b", x) and x.startswith("RUN") for x in code):' $'    if False:' $'FAIL dockerfile: the build does not RUN gates/install-tools.sh before it fetches packages\nservice-elixir-check: FAIL 1\nrc=1' $'service-elixir-check: ok\nrc=0'
mcase runbook-anchor-unchecked alert-rules observability/alerts/elixir.rules.yml $'runbook: "RUNBOOK.md#svcmetricsabsent"' $'runbook: "RUNBOOK.md#svcmetricsfake"' $'if rb != "RUNBOOK.md#" + name.lower():' $'if False:' $'FAIL alert-rules: alert SvcMetricsAbsent has no runbook annotation RUNBOOK.md#svcmetricsabsent (its own anchor) inside its annotations\nservice-elixir-check: FAIL 1\nrc=1' $'service-elixir-check: ok\nrc=0'
rm -rf "$mroot"
[ "$_core_rc" -eq 0 ] && [ "$mfails" -eq 0 ]
