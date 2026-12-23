#!/usr/bin/env bash
# prepush-summary-selftest.sh -- a selftest whose summary the mutation-trend gate cannot count is refused BEFORE the push.
# provenance: candidate; ttl: 2027-03-13; pinning: true
# Incident x2, 2026-12-13: secret-rules-selftest.sh and doctor-selftest.sh printed a summary `attest` could not parse (NO-COUNT on master).
# Pins: (1) `prepush-summary.sh output` accepts "12 ok, 0 failed" / "60 case(s), ..." and refuses "all good", naming the format, and takes
# the verdict from the same parser as the gate (run-once.sh count); (2) `lint` is RED on a fixture suite with no countable echo and green on
# one with it, following a sourced core; (3) the REAL registry passes the lint; (4) a real prepush-guard.sh run in a scratch repo blocks a
# changed suite ending "all good" and lets "12 ok, 0 failed" through; (5) the prepush-registry.sh check carries the lint.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset PREPUSH_SKILLWEIGHT PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_IN_WT CI GITHUB_ACTIONS
T=$(mktemp -d "${TMPDIR:-/tmp}/prepush-summary-selftest.XXXXXX") || exit 2
# hermetic: the guard's red-master check must never read live master state; a green stub (real exit contract) is what it sees. A selftest that tests the check itself lives in prepush-guard-selftest.sh.
printf '#!/usr/bin/env bash\necho success\nexit 0\n' > "$T/ci-green.sh"; export PREPUSH_CI_STATUS="$T/ci-green.sh" # MUT:hermetic
trap 'rm -rf "$T"' EXIT
export TMPDIR="$T" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-86s %s\n' "$1" "$3"
  else printf '  FAIL %-86s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }
S="$root/scripts/prepush-summary.sh"
out() { printf '%b' "$1" | bash "$S" output demo-selftest.sh 2>"$T/err"; echo $?; }

check "output: '12 ok, 0 failed' is accepted" 0 "$(out 'step\n12 ok, 0 failed\n')"
check "output: '60 case(s), 0 failed' is accepted" 0 "$(out '60 case(s), 0 failed\n')"
check "output: trailing blank lines do not hide the summary" 0 "$(out '12 ok, 0 failed\n\n  \n')"
check "output: 'all good' is refused" 1 "$(out 'x\nall good\n')"
check "output: the refusal names the expected format and the gate's NO-COUNT" "yes yes" "$(grep -q '<N> ok' "$T/err" && echo yes) $(grep -q 'NO-COUNT demo-selftest.sh' "$T/err" && echo yes)"
check "output: a count on an EARLIER line does not rescue a non-summary LAST line" 1 "$(out '12 ok, 0 failed\nbye\n')"
check "output: empty output is refused" 1 "$(out '')"
check "the parser is the gate's own (no regex of its own in prepush-summary.sh's output mode)" "yes" "$(sed -n '/^output)/,/^lint)/p' "$S" | grep -q 'run-once.sh count' && ! sed -n '/^output)/,/^lint)/p' "$S" | grep -q "grep -oE" && echo yes)"

# --- lint on fixtures
mkdir -p "$T/fx/scripts/tests" "$T/fx/lib"; cd "$T/fx" || exit 2
cp "$root/scripts/prepush-summary.sh" scripts/
printf '#!/usr/bin/env bash\necho "all good"\n' > scripts/tests/bad-selftest.sh
printf '#!/usr/bin/env bash\necho "$((N-F)) ok, $F failed"\n' > scripts/tests/good-selftest.sh
printf '#!/usr/bin/env bash\nexport P=a\n. "$(dirname "$0")/core.sh"\n' > scripts/tests/thin-selftest.sh
printf 'printf "%%s case(s), %%s failed\\n" "$C" "$F"\n' > scripts/tests/core.sh
bash scripts/prepush-summary.sh lint scripts/tests/bad-selftest.sh > "$T/l1" 2>&1; r1=$?
check "lint: a suite with no countable echo is RED, named, with the format" "1 yes yes" "$r1 $(grep -q 'NO SUMMARY SHAPE: scripts/tests/bad-selftest.sh' "$T/l1" && echo yes) $(grep -q '<N> ok' "$T/l1" && echo yes)"
bash scripts/prepush-summary.sh lint scripts/tests/good-selftest.sh scripts/tests/thin-selftest.sh > "$T/l2" 2>&1
check "lint: a counted echo, and a thin driver sourcing a core that has one, are green" 0 "$?"
bash scripts/prepush-summary.sh lint scripts/tests/good-selftest.sh scripts/tests/bad-selftest.sh >/dev/null 2>&1
check "lint: one bad suite among good ones is still RED" 1 "$?"
cd "$root" || exit 2
bash scripts/prepush-summary.sh lint > "$T/l3" 2>&1
check "lint: EVERY registered selftest of this repo carries a countable summary" 0 "$?"
check "registry check runs the lint" yes "$(grep -q 'prepush-summary.sh lint' scripts/prepush-registry.sh && echo yes)"

# --- the real guard, in a scratch repo
G="$T/g"; R="$T/g.git"; mkdir -p "$G/scripts/tests" "$G/benchmarks" "$G/.githooks"; git init -q --bare "$R"; git init -q -b master "$G"; cd "$G" || exit 2
cp "$root/scripts/prepush-guard.sh" "$root/scripts/prepush-registry.sh" "$root/scripts/prepush-summary.sh" "$root/scripts/run-once.sh" scripts/
cat > scripts/evidence-record.sh <<'X'
#!/usr/bin/env bash
[ "$1 $2" = "--list suites" ] && { ls scripts/tests/*-selftest.sh; exit 0; }; exit 2
X
printf '#!/usr/bin/env python3\nprint("counts: ok")\n' > scripts/counts.py
printf 'scripts/tests/new-selftest.sh\t5\n' > benchmarks/selftest-weights.tsv
printf 'scripts/tests/new-selftest.sh\t.\n' > benchmarks/suite-inputs.tsv
printf '| selftest | cases |\n|---|---|\n| `new-selftest.sh` | 1 |\n| **total** | **1** |\n' > benchmarks/mutation-baseline.md
printf '#!/usr/bin/env bash\necho "1 ok, 0 failed"\n' > scripts/tests/new-selftest.sh
git add -A && git commit -q --no-verify -m base || exit 2
base=$(git rev-parse HEAD)
guard() { # NAME LASTLINE: change the suite so it ends in LASTLINE, run the real guard on the commit
  # the source carries the shape in a comment so the STATIC lint passes: only the run-time check can refuse the last line
  printf '#!/usr/bin/env bash\n# summary: 12 ok, 0 failed\necho "%s"\n' "$2" > scripts/tests/new-selftest.sh; git add -A; git commit -q --no-verify -m "$1"
  bash scripts/prepush-guard.sh --base "$base" --head "$(git rev-parse HEAD)" > "$T/g.$1" 2>&1; echo $?; git reset -q --hard "$base"
}
check "guard: a changed suite ending 'all good' is refused (push blocked)" 1 "$(guard bad 'all good')"
check "guard: the refusal names the format" yes "$(grep -q 'Expected a final line containing "<N> ok"' "$T/g.bad" && echo yes)"
check "guard: a changed suite ending '12 ok, 0 failed' is allowed, the suite ran" "0 yes" "$(guard good '12 ok, 0 failed') $(grep -q 'ok   scripts/tests/new-selftest.sh' "$T/g.good" && echo yes)"
# the registry check (static, nothing runs): a registered suite whose source has no countable echo is refused
printf '#!/usr/bin/env bash\necho "all good"\n' > scripts/tests/new-selftest.sh
bash scripts/prepush-registry.sh > "$T/g.reg" 2>&1; rr=$?
check "registry: a registered suite with no countable summary echo is refused, named" "1 yes" "$rr $(grep -q 'NO SUMMARY SHAPE: scripts/tests/new-selftest.sh' "$T/g.reg" && echo yes)"
git reset -q --hard "$base"; bash scripts/prepush-registry.sh > "$T/g.reg2" 2>&1
check "registry: the same suite with '1 ok' is accepted" 0 "$?"
# --- MUTATION PROOFS (p744): one planted change per COPY of prepush-summary.sh, each copy inside its own fresh root
# (<T>/m-<name>.XXXXXX with scripts/run-once.sh beside it). The anchor must hit exactly once, the mutant must differ from the original and PARSE;
# the real gate must give EXACTLY <real-want> and the mutant EXACTLY <mut-want> ("rc|last line"). A crash or a neuter is never RED.
mprobe() { # root gate kind -> "rc|last line (first 100 chars)"
  local md="$1" g="$2" k="$3" o rc
  mkdir -p "$md/scripts/tests"; printf '#!/usr/bin/env bash\necho "all good"\n' > "$md/scripts/tests/bad-selftest.sh"
  case "$k" in
    out-bad)    o="$(cd "$md" && printf 'x\nall good\n' | bash "scripts/$g" output demo-selftest.sh 2>&1)"; rc=$? ;;
    lint-bad)   o="$(cd "$md" && bash "scripts/$g" lint scripts/tests/bad-selftest.sh 2>&1)"; rc=$? ;;
    lint-empty) o="$(cd "$md" && bash "scripts/$g" lint "" 2>&1)"; rc=$? ;;
  esac
  printf '%s|%s' "$rc" "$(printf '%s\n' "$o" | tail -n 1 | cut -c1-58)"
}
mutant() { # name anchor replacement kind real-want mut-want
  CASES=$((CASES+1))
  local md r m caught=0; md="$(mktemp -d "$T/m-$1.XXXXXX")" || { FAILED=$((FAILED+1)); return 1; }
  mkdir -p "$md/scripts"; cp "$root/scripts/run-once.sh" "$md/scripts/"; cp "$S" "$md/scripts/real.sh"
  if ! OLD="$2" NEW="$3" SRC="$md/scripts/real.sh" OUT="$md/scripts/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || [[ ! -s "$md/scripts/mut.sh" ]] || cmp -s "$md/scripts/real.sh" "$md/scripts/mut.sh"; then
    echo "  FAIL [mutation $1]: anchor not found exactly once, or the mutant is empty or identical to the original" >&2; FAILED=$((FAILED+1)); return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/scripts/mut.sh" 2>/dev/null; then echo "  FAIL [mutation $1]: the mutant does not parse" >&2; FAILED=$((FAILED+1)); return 0; fi
  r="$(mprobe "$md" real.sh "$4")"; m="$(mprobe "$md" mut.sh "$4")"
  if [[ "$r" == "$5" && "$m" == "$6" ]]; then caught=1; fi
  if (( caught )); then echo "MUTATION-RED: $1"
  else echo "  FAIL [mutation $1 not RED]: real='$r' want '$5'; mutant='$m' want '$6'" >&2; FAILED=$((FAILED+1)); fi
}
# every mutant is also run as a CRASH (a syntax error planted after its replacement) and as a NEUTER (replacement == original); neither may print MUTATION-RED
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n@@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"; CASES=$((CASES+1))
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "  FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}" >&2; FAILED=$((FAILED+1)); }
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"; CASES=$((CASES+1))
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "  FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}" >&2; FAILED=$((FAILED+1)); }
}
# 1. lint of a suite with no countable summary no longer sets the failing rc -> the gate exits 0 on a suite the trend gate cannot count
mcase lint-failure-rc-dropped 'rc=1; }' 'rc=0; }' lint-bad \
  '1|NO SUMMARY SHAPE: scripts/tests/bad-selftest.sh  (expected' \
  '0|prepush-summary: 1 suite(s) carry a countable summary line'
# 2. the zero-suites refusal exits 0 -> an empty lint list is a silent pass
mcase zero-suites-exit-dropped 'ZERO suites to lint" >&2; exit 2' 'ZERO suites to lint" >&2; exit 0' lint-empty \
  '2|prepush-summary: ZERO suites to lint' '0|prepush-summary: ZERO suites to lint'
# 3. the output-mode refusal exits 0 -> a summary line the trend gate cannot count is accepted after naming it
mcase output-refusal-exit-dropped 'exit 1 ;;' 'exit 0 ;;' out-bad \
  '1|  the mutation-trend gate cannot count it (attest would fa' \
  '0|  the mutation-trend gate cannot count it (attest would fa'
cd "$root" || exit 2
echo "$((CASES-FAILED)) ok, $FAILED failed"
[ "$FAILED" = 0 ]
