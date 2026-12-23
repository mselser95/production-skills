#!/usr/bin/env bash
# zizmor-check-selftest.sh -- scripts/zizmor-check.sh (real zizmor, pinned) is GREEN on a clean workflow and on the repo's tree, RED on a
# planted template injection (`${{ github.event.issue.title }}` in a run:) and on a planted pull_request_target checkout, GREEN again
# once the baseline accepts the planted finding, and RED when it analysed nothing.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); chk="$here/../zizmor-check.sh"
S="$(mktemp -d "${TMPDIR:-/tmp}/zizck.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
t() { # name want_rc args...
  local name=$1 want=$2; shift 2
  bash "$chk" "$@" >"$S/o" 2>&1; local rc=$?
  if { [[ $want == 0 && $rc -eq 0 ]] || [[ $want == 1 && $rc -eq 1 ]]; }; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $name (rc=$rc, want $want)"; cat "$S/o"; fi
}
printf '# empty\n' >"$S/empty.tsv"
for d in clean inj prt none; do mkdir -p "$S/$d/.github/workflows"; done
cat >"$S/clean/.github/workflows/w.yaml" <<'Y'
name: clean
on: pull_request
permissions: {}
jobs:
  j:
    name: j
    runs-on: ubuntu-latest
    steps:
      - run: echo hello
Y
cat >"$S/inj/.github/workflows/w.yaml" <<'Y'
name: inj
on: issues
permissions: {}
jobs:
  j:
    name: j
    runs-on: ubuntu-latest
    steps:
      - run: echo "${{ github.event.issue.title }}"
Y
cat >"$S/prt/.github/workflows/w.yaml" <<'Y'
name: prt
on: pull_request_target
permissions: {}
jobs:
  j:
    name: j
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262
        with:
          ref: ${{ github.event.pull_request.head.sha }}
Y
t clean-green 0 --baseline "$S/empty.tsv" "$S/clean"
t injection-red 1 --baseline "$S/empty.tsv" "$S/inj"
t pull-request-target-red 1 --baseline "$S/empty.tsv" "$S/prt"
bash "$chk" --baseline "$S/acc.tsv" --update "$S/inj" >/dev/null 2>&1
t baselined-injection-green 0 --baseline "$S/acc.tsv" "$S/inj"
t nothing-analysed-red 1 --baseline "$S/empty.tsv" "$S/none"
t real-tree-green 0
# CI forces colour (GITHUB_ACTIONS); the analysed-file count must not depend on it (master red fdef8f94: ANSI codes hid "audit: zizmor:")
CLICOLOR_FORCE=1 GITHUB_ACTIONS=true t forced-colour-green 0 --baseline "$S/empty.tsv" "$S/clean"
# --online (p337) needs a token: without one it is exit 2, never a silent offline run (the online audits are what it exists for); the
# network audits themselves are proven by hand with a read-only token (notes/cycles/2026-12-16-zizmor-audit.md), CI has no token here.
env -u GH_TOKEN bash "$chk" --online --baseline "$S/empty.tsv" "$S/clean" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 2 ]] && grep -q "needs GH_TOKEN" "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL online-without-token-exit-2 (rc=$rc)"; cat "$S/o"; fi
env -u GH_TOKEN bash "$chk" --online --update --baseline "$S/empty.tsv" "$S/clean" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 2 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL online-update-without-token-exit-2 (rc=$rc)"; cat "$S/o"; fi
env -u GH_TOKEN bash "$chk" --baseline "$S/empty.tsv" "$S/clean" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 0 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL offline-needs-no-token (rc=$rc)"; cat "$S/o"; fi
# MUTATION CASES (p747): the gate's own refusals (no zizmor pin, unknown flag, $ZIZMOR of the wrong version), each planted in its OWN copy of the gate
# inside its OWN fresh scratch root (fixture ci/zizmor-requirements.txt next to it, so a relative path cannot reach another copy). None of them reaches
# the real zizmor or the venv: all three refusals sit before that. The anchor must hit exactly once, the mutant must differ (cmp) and parse (bash -n).
# The real copy must print EXACTLY <real-want> and the mutant EXACTLY <mut-want> ("rc|output", root masked as <fx>). mcase also runs every mutant as a
# CRASH (syntax error planted on its own line) and as a NEUTER (replacement == original): neither may print MUTATION-RED.
mfail=0
mrun() { # root script envspec args... -> rc|output
  local d=$1 s=$2 e=$3 o r dp; shift 3; dp="$(cd "$d" && pwd -P)"
  local -a ev=(); [[ "$e" == - ]] || ev=("${e//@FX@/$d}")
  o="$(cd "$d" && env "${ev[@]}" bash "scripts/$s" "$@" 2>&1 </dev/null)"; r=$?
  o="${o//"$dp"/<fx>}"; printf '%s|%s' "$r" "${o//"$d"/<fx>}"
}
mutant() { # name anchor replacement real-want mut-want pin envspec args...
  local name=$1 md r m red=0; local -a margs=("${@:8}")
  md="$(mktemp -d "${TMPDIR:-/tmp}/zizmut-$name.XXXXXX")" || { echo "FAIL [mutation $name]: no scratch root"; mfail=$((mfail+1)); fail=$((fail+1)); return 0; }
  md="${md//\/\///}"; mkdir -p "$md/scripts" "$md/ci"; printf '%s\n' "$6" >"$md/ci/zizmor-requirements.txt"
  printf '#!/bin/sh\necho "zizmor 0.0.0"\n' >"$md/fakez"; chmod +x "$md/fakez"; cp "$chk" "$md/scripts/real.sh"
  if ! OLD="$2" NEW="$3" SRC="$md/scripts/real.sh" OUT="$md/scripts/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$md/scripts/real.sh" "$md/scripts/mut.sh" || [[ ! -s "$md/scripts/mut.sh" ]]; then
    echo "FAIL [mutation $name]: anchor not found exactly once, or the mutant is empty or identical to the original"; mfail=$((mfail+1)); fail=$((fail+1)); rm -rf "$md"; return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/scripts/mut.sh" 2>/dev/null; then
    echo "FAIL [mutation $name]: the mutant does not parse (a crash is not RED)"; mfail=$((mfail+1)); fail=$((fail+1)); rm -rf "$md"; return 0
  fi
  r="$(mrun "$md" real.sh "$7" "${margs[@]}")"; m="$(mrun "$md" mut.sh "$7" "${margs[@]}")"
  if [[ "$r" == "$4" && "$m" == "$5" ]]; then red=1; fi
  if (( red == 1 )); then ok=$((ok+1)); echo "MUTATION-RED: $name"
  else fail=$((fail+1)); mfail=$((mfail+1)); echo "FAIL [mutation $name not RED]: real='$r' want '$4'; mutant='$m' want '$5'"; fi
  rm -rf "$md"
}
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n    @@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { fail=$((fail+1)); echo "FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}"; }
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { fail=$((fail+1)); echo "FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}"; }
}
# 1. the "no zizmor== pin" refusal turned into a success -> a requirements file without a pin lets the gate end 0 having analysed nothing
mcase no-pin-exits-0 'no zizmor== pin in $req" >&2; exit 2; }' 'no zizmor== pin in $req" >&2; exit 0; }' \
  "2|zizmor-check: no zizmor== pin in <fx>/ci/zizmor-requirements.txt" \
  "0|zizmor-check: no zizmor== pin in <fx>/ci/zizmor-requirements.txt" '# no pin here' - 
# 2. the unknown-flag refusal turned into a success -> a typo'd flag (--updat) is swallowed and the gate reports success
mcase unknown-flag-exits-0 'unknown flag $1" >&2; exit 2 ;;' 'unknown flag $1" >&2; exit 0 ;;' \
  "2|zizmor-check: unknown flag --bogus" \
  "0|zizmor-check: unknown flag --bogus" 'zizmor==9.9.9' - --bogus
# 3. the "$ZIZMOR is not the pinned version" refusal turned into a success -> a wrong-version binary named by $ZIZMOR is trusted
mcase wrong-zizmor-exits-0 'is not zizmor $want" >&2; exit 2; }' 'is not zizmor $want" >&2; exit 0; }' \
  '2|zizmor-check: $ZIZMOR is not zizmor 9.9.9' \
  '0|zizmor-check: $ZIZMOR is not zizmor 9.9.9' 'zizmor==9.9.9' 'ZIZMOR=@FX@/fakez'
echo "zizmor-check-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
