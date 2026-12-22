#!/usr/bin/env bash
# acceptance-coverage-selftest.sh — every rule in acceptance-coverage.sh shown
# firing on a fixture where its property is false, and a valid fixture passing.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="$here/acceptance-coverage.sh"
# vendored layout: scripts/tests/<selftest> beside scripts/<probe>
[[ -f "$probe" ]] || probe="$here/../acceptance-coverage.sh"
[[ -f "$probe" ]] || { echo "acceptance-coverage selftest: probe not found beside or above $here"; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/acceptance-coverage-selftest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0

ROWS="happy_path input_classes declared_errors authorization idempotency_retry state_transitions ordering_concurrency durability_restart compatibility feature_interaction"

# mk <name> ; a valid repo: approved spec, 2 cases (1 visible, 1 held_out), every row filled, 2 tests
mk() {
  local r="$tmp/$1"; mkdir -p "$r/acceptance" "$r/tests"
  {
    echo "feature: transfers"
    echo "intent: move funds between accounts"
    echo "approved_by: mati"
    echo "approved_at: 2026-10-02"
    echo "surface: [POST /v1/transfers]"
    echo "matrix:"
    for row in $ROWS; do echo "  $row: [AC-01]"; done
    echo "  observability: [AC-02]"
    echo "cases:"
    for n in 01 02; do
      echo "  - id: AC-$n"
      if [[ $n == 01 ]]; then echo "    lane: visible"; else echo "    lane: held_out"; fi
      echo "    given: an account with 10"
      echo "    when: POST a transfer of 5"
      echo "    then: 201 and balance 5"
      echo "    observe: response"
      echo "    mutation: skip the balance debit"
    done
  } > "$r/acceptance/transfers.yaml"
  printf '// provenance: derived\n// verifies: acceptance:transfers/AC-01\n' > "$r/tests/a_test.go"
  printf '// provenance: derived\n// verifies: acceptance:transfers/AC-02\n' > "$r/tests/b_test.go"
  echo "$r"
}

run_case() { # name want_rc want_substring -- args...
  local name="$1" want="$2" needle="$3"; shift 3
  local out rc
  out="$(bash "$probe" "$@" 2>&1)"; rc=$?
  if [[ $rc -eq $want && "$out" == *"$needle"* ]]; then pass=$((pass + 1))
  else echo "FAIL [$name]: rc=$rc want=$want, wanted '$needle' in: $out"; bad=$((bad + 1)); fi
}
S() { echo "$1/acceptance/transfers.yaml"; }

r=$(mk ok);        run_case "a complete, approved, traced spec passes" 0 "2 case(s) traced" "$(S "$r")" "$r"

r=$(mk pending);   sed -i.bak 's/^approved_by: mati/approved_by: pending/' "$(S "$r")"
run_case "pending approval fails the full check" 1 "approved_by is pending" "$(S "$r")" "$r"
run_case "pending approval passes --spec-only" 0 "spec only" --spec-only "$(S "$r")" "$r"

r=$(mk norow);     sed -i.bak '/^  compatibility:/d' "$(S "$r")"
run_case "a missing matrix row fails" 1 "row 'compatibility' is missing" "$(S "$r")" "$r"

r=$(mk emptyrow);  sed -i.bak 's/^  authorization: .*/  authorization: []/' "$(S "$r")"
run_case "an empty matrix row fails" 1 "row 'authorization' is empty" "$(S "$r")" "$r"

r=$(mk nareason);  sed -i.bak 's/^  durability_restart: .*/  durability_restart: {na: ""}/' "$(S "$r")"
run_case "na without a reason fails" 1 "na with no reason" "$(S "$r")" "$r"

r=$(mk naok);      sed -i.bak 's/^  durability_restart: .*/  durability_restart: {na: "stateless read path"}/' "$(S "$r")"
run_case "na WITH a reason passes" 0 "(1 na)" "$(S "$r")" "$r"

r=$(mk nomut);     perl -0pi -e 's/    mutation: skip the balance debit\n//' "$(S "$r")"
run_case "a case with no mutation fails" 1 "AC-01 has no mutation" "$(S "$r")" "$r"

r=$(mk badobs);    perl -0pi -e 's/observe: response/observe: internal_struct/' "$(S "$r")"
run_case "observe outside the surface vocabulary fails" 1 "observe 'internal_struct'" "$(S "$r")" "$r"

r=$(mk orphan);    sed -i.bak 's/^  observability: .*/  observability: [AC-01]/' "$(S "$r")"
run_case "a case in no matrix row fails" 1 "AC-02 is in no matrix row" "$(S "$r")" "$r"

r=$(mk unknown);   sed -i.bak 's/^  happy_path: .*/  happy_path: [AC-01, AC-09]/' "$(S "$r")"
run_case "a matrix row citing a non-case fails" 1 "cites AC-09, which is not a case" "$(S "$r")" "$r"

r=$(mk untested);  rm "$r/tests/b_test.go"
run_case "a case with no test fails" 1 "AC-02 has no test" "$(S "$r")" "$r"

r=$(mk phantom);   printf '// verifies: acceptance:transfers/AC-07\n' > "$r/tests/c_test.go"
run_case "a test citing an undefined case fails" 1 "the spec does not define" "$(S "$r")" "$r"

r=$(mk other);     printf '// verifies: acceptance:withdrawals/AC-07\n' > "$r/tests/c_test.go"
run_case "another feature's ids are not this spec's business" 0 "2 case(s) traced" "$(S "$r")" "$r"

r=$(mk dup);       perl -0pi -e 's/id: AC-02/id: AC-01/' "$(S "$r")"
run_case "a duplicated id fails" 1 "AC-01 is duplicated" "$(S "$r")" "$r"

r=$(mk nosurface); sed -i.bak 's/^surface: .*/surface: []/' "$(S "$r")"
run_case "an empty surface fails" 1 "surface is empty" "$(S "$r")" "$r"

r=$(mk nocases);   perl -0pi -e 's/cases:\n(.|\n)*/cases: []\n/' "$(S "$r")"
run_case "zero cases is not a pass" 2 "zero cases" "$(S "$r")" "$r"

# lanes
r=$(mk nolane);    perl -0pi -e 's/    lane: held_out\n//' "$(S "$r")"
run_case "a case with no lane fails" 1 "AC-02 lane '' is missing" "$(S "$r")" "$r"

# widen to 5 cases, all visible, no waiver
mk5() { # name -> repo with AC-01..AC-05 all visible
  local r; r=$(mk "$1"); local sp; sp="$(S "$r")"
  sed -i.bak 's/lane: held_out/lane: visible/' "$sp"
  for n in 03 04 05; do
    { echo "  - id: AC-$n"; echo "    lane: visible"; echo "    given: g"; echo "    when: w"
      echo "    then: t"; echo "    observe: response"; echo "    mutation: m"; } >> "$sp"
    printf '// verifies: acceptance:transfers/AC-%s\n' "$n" > "$r/tests/t${n}_test.go"
  done
  sed -i.bak 's/^  happy_path: .*/  happy_path: [AC-01, AC-03, AC-04, AC-05]/' "$sp"
  echo "$r"
}
r=$(mk5 allvis5)
run_case "5 cases all visible with no waiver fails" 1 "no held_out case among 5" "$(S "$r")" "$r"

r=$(mk allvis3);   sed -i.bak 's/lane: held_out/lane: visible/' "$(S "$r")"
sed -i.bak 's/^approved_at: .*/&\nheld_out_waiver: two-case smoke feature/' "$(S "$r")"
run_case "all visible with <=3 cases and a waiver passes" 0 "lanes visible=2 held_out=0" "$(S "$r")" "$r"

r=$(mk onlyho);    sed -i.bak 's/lane: visible/lane: held_out/' "$(S "$r")"
run_case "held_out only fails (no visible lane)" 1 "no visible case" "$(S "$r")" "$r"

r=$(mk wvho);      sed -i.bak 's/^approved_at: .*/&\nheld_out_waiver: not needed/' "$(S "$r")"
run_case "a waiver while held_out cases exist fails" 1 "drop the waiver" "$(S "$r")" "$r"

r=$(mk allvis2);   sed -i.bak 's/lane: held_out/lane: visible/' "$(S "$r")"
run_case "all visible, <=3 cases, no waiver fails" 1 "every case is visible" "$(S "$r")" "$r"

r=$(mk badlane);   sed -i.bak 's/lane: held_out/lane: hidden/' "$(S "$r")"
run_case "an invalid lane value fails naming it" 1 "lane 'hidden'" "$(S "$r")" "$r"

# flows (optional block)
addflows() { # repo -> appends a valid flows block
  cat >> "$(S "$1")" <<'EOF'
flows:
  - id: F1
    title: the user sends a transfer
    covers: [AC-01, AC-02]
    screen: transfer form
    states: [ready]
  - id: F2
    title: the user retries
    covers: [AC-02]
EOF
}
r=$(mk flok);      addflows "$r"
run_case "a valid flows block passes and is counted" 0 "2 flow(s)" "$(S "$r")" "$r"
r=$(mk flnone)
run_case "a spec without flows is unchanged (no flow suffix)" 0 "approved_by=mati" "$(S "$r")" "$r"
r=$(mk fldup);     addflows "$r"; perl -0pi -e 's/id: F2/id: F1/' "$(S "$r")"
run_case "a duplicated flow id fails" 1 "flow F1 is duplicated" "$(S "$r")" "$r"
r=$(mk flunk);     addflows "$r"; perl -0pi -e 's/covers: \[AC-02\]\n\z/covers: [AC-02, AC-09]\n/' "$(S "$r")"
run_case "a flow covering a non-case fails" 1 "flow F2 covers AC-09, which is not a case" "$(S "$r")" "$r"
r=$(mk flkey);     addflows "$r"; sed -i.bak 's/^    screen: transfer form/    screen: transfer form\n    bogus: 1/' "$(S "$r")"
run_case "a flow with an unknown key fails" 1 "unknown key 'bogus'" "$(S "$r")" "$r"
r=$(mk flnocov);   addflows "$r"; perl -0pi -e 's/covers: \[AC-02\]\n\z/covers: []\n/' "$(S "$r")"
run_case "a flow covering nothing fails" 1 "flow F2 covers no cases" "$(S "$r")" "$r"
r=$(mk flempty);   printf 'flows: []\n' >> "$(S "$r")"
run_case "an empty flows list fails" 1 "flows is present but not a non-empty list" "$(S "$r")" "$r"

r=$(mk fltitle);   addflows "$r"; perl -0pi -e 's/    title: the user retries\n//' "$(S "$r")"
run_case "a flow with no title fails" 1 "flow F2 has no title" "$(S "$r")" "$r"
r=$(mk flzero);    addflows "$r"; perl -0pi -e 's/id: F2/id: F02/' "$(S "$r")"
run_case "a leading-zero flow id fails" 1 "id 'F02' is missing or not F<N>" "$(S "$r")" "$r"
r=$(mk fluni);     addflows "$r"; perl -CSD -0pi -e 's/id: F2/id: F\x{0662}/' "$(S "$r")"
run_case "a Unicode-digit flow id fails" 1 "is missing or not F<N>" "$(S "$r")" "$r"
r=$(mk flmap);     addflows "$r"; printf '  - just a string\n' >> "$(S "$r")"
run_case "a flow that is not a mapping fails" 1 "flows[2] is not a mapping" "$(S "$r")" "$r"
r=$(mk flscr);     addflows "$r"; sed -i.bak 's/^    screen: transfer form/    screen: [a, b]/' "$(S "$r")"
run_case "a non-string screen fails" 1 "screen must be a non-empty string" "$(S "$r")" "$r"
r=$(mk flsta);     addflows "$r"; sed -i.bak 's/^    states: \[ready\]/    states: ready/' "$(S "$r")"
run_case "a non-list states fails" 1 "states must be a non-empty list of strings" "$(S "$r")" "$r"
r=$(mk flcdup);    addflows "$r"; sed -i.bak 's/covers: \[AC-01, AC-02\]/covers: [AC-01, AC-01]/' "$(S "$r")"
run_case "a duplicate AC in covers fails" 1 "flow F1 covers a case more than once" "$(S "$r")" "$r"
r=$(mk flnone2)
out="$(bash "$probe" "$(S "$r")" "$r" 2>&1)"
if [[ "$out" == *flow* ]]; then echo "FAIL [no flows -> no flow text]: $out"; bad=$((bad + 1)); else pass=$((pass + 1)); fi

run_case "no spec at all is not a pass" 2 "nothing checked is not a pass"

# --- MUTATION PROOFS (p744): one planted change per COPY of the probe, each copy inside its own fresh root ($tmp/m-<name>.XXXXXX, with its fixture
# repo). The anchor must hit exactly once, the mutant must differ from the original and PARSE (bash AND the embedded python); the real probe
# must give EXACTLY <real-want> and the mutant EXACTLY <mut-want> ("rc|first FAIL/ok line, first 48 chars"). A crash or a neuter is never RED.
mprobe() { # gate fixture-edit-sed args... -> "rc|line"
  local g="$1" r="$2" sp o rc; shift 2; sp="$(S "$r")"
  o="$(bash "$g" "$@" "$sp" "$r" 2>&1)"; rc=$?
  printf '%s|%s' "$rc" "$(printf '%s\n' "$o" | grep -m1 -E '^(  FAIL|acceptance-coverage: ok)' | cut -c1-48)"
}
mutant() { # name anchor replacement kind(sed expression applied to the spec) flags real-want mut-want
  local md r m caught=0 sp; md="$(mktemp -d "$tmp/m-$1.XXXXXX")" || { bad=$((bad+1)); return 1; }
  cp "$probe" "$md/real.sh"
  if ! OLD="$2" NEW="$3" SRC="$md/real.sh" OUT="$md/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || [[ ! -s "$md/mut.sh" ]] || cmp -s "$md/real.sh" "$md/mut.sh"; then
    echo "FAIL [mutation $1]: anchor not found exactly once, or the mutant is empty or identical to the original" >&2; bad=$((bad+1)); return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/mut.sh" 2>/dev/null || ! sed -n "/<<'PY'\$/,/^PY\$/p" "$md/mut.sh" | sed '1d;$d' | python3 -I -c 'import ast,sys; ast.parse(sys.stdin.read())' 2>/dev/null; then
    echo "FAIL [mutation $1]: the mutant does not parse" >&2; bad=$((bad+1)); return 0
  fi
  local tmp="$md"; r="$(mk fx)"; sp="$(S "$r")"; sed -i.bak "$4" "$sp"
  # shellcheck disable=SC2086
  r="$(mprobe "$md/real.sh" "$r" $5)"; m="$(mprobe "$md/mut.sh" "$md/fx" $5)"
  if [[ "$r" == "$6" && "$m" == "$7" ]]; then caught=1; fi
  if (( caught )); then echo "MUTATION-RED: $1"; pass=$((pass+1))
  else echo "FAIL [mutation $1 not RED]: real='$r' want '$6'; mutant='$m' want '$7'" >&2; bad=$((bad+1)); fi
}
# every mutant is also run as a CRASH (a syntax error planted after its replacement) and as a NEUTER (replacement == original); neither may print MUTATION-RED
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n@@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] && pass=$((pass+1)) || { echo "FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}"; bad=$((bad+1)); }
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] && pass=$((pass+1)) || { echo "FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}"; bad=$((bad+1)); }
}
# 1. the kebab-case test on the feature name accepts anything -> a feature tests cannot cite is approved
mcase feature-kebab-check-dropped 'r"[a-z0-9][a-z0-9-]*"' 'r".*"' 's/^feature: transfers/feature: Bad_Name/' --spec-only \
  "1|  FAIL  feature 'Bad_Name' is missing or not keb" "0|acceptance-coverage: ok -- Bad_Name: 2 case(s), "
# 2. the AC-NN test on a case id accepts anything -> an id no test can cite (acceptance:<feature>/AC-NN) is a case
mcase case-id-format-dropped 're.fullmatch(r"AC-\d+", cid)' 're.fullmatch(r".*", cid)' 's/AC-02/AC_02/g' --spec-only \
  "1|  FAIL  case id 'AC_02' is not AC-NN" "0|acceptance-coverage: ok -- transfers: 2 case(s),"
# 3. the pending-approval refusal removed -> tests are written against an unapproved spec
mcase pending-approval-check-dropped 'if approved == "pending" and not spec_only:' 'if False:' 's/^approved_by: mati/approved_by: pending/' "" \
  "1|  FAIL  approved_by is pending -- tests are writ" "0|acceptance-coverage: ok -- transfers: 2 case(s),"

if (( pass == 0 )); then echo "acceptance-coverage selftest: ZERO cases ran"; exit 1; fi
if (( bad )); then echo "acceptance-coverage selftest: $bad of $((pass + bad)) case(s) failed"; exit 1; fi
echo "acceptance-coverage selftest: $pass ok"
