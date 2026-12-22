#!/usr/bin/env bash
# suite-stamp-selftest.sh -- PREPUSH_HEAVY=ok is evidence, not a claim: the pre-push guard accepts it only for listed suites that have a PASSING
# stamp (scripts/suite-stamp.sh) for the CURRENT input digest; stale / failed / missing is refused by suite name with the command to run; a
# host-incapable suite is deferred to CI, never refused. Fixture repo with the REAL suite-stamp.sh, run-suite.sh and (GUARD=<file> swaps it for
# a mutation proof) the real guard. Provenance: derived from the task "replace trust with evidence" of 2026-12-13 (three PREPUSH_HEAVY=ok pushes
# by agents that had not run every listed suite).
# provenance: candidate; ttl: 2027-03-13; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
guard="${GUARD:-$root/scripts/prepush-guard.sh}"
[[ -f "$guard" && -f "$root/scripts/suite-stamp.sh" && -f "$root/scripts/run-suite.sh" ]] || { echo "FAIL: missing guard or stamp scripts" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_WALL_BUDGET PREPUSH_IN_WT SUITE_STAMP_DIR CI GITHUB_ACTIONS
T="$(mktemp -d "${TMPDIR:-/tmp}/suite-stamp.XXXXXX")" || exit 2
# hermetic: the guard's red-master check must never read live master state; a green stub (real exit contract) is what it sees. A selftest that tests the check itself lives in prepush-guard-selftest.sh.
printf '#!/usr/bin/env bash\necho success\nexit 0\n' > "$T/ci-green.sh"; export PREPUSH_CI_STATUS="$T/ci-green.sh" # MUT:hermetic
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-92s %s\n' "$1" "$3"; else printf '  FAIL %-92s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }
has() { grep -qF -e "$2" "$1" && echo yes || echo no; }

F="$T/f"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts benchmarks src s
cp "$guard" scripts/prepush-guard.sh; cp "$root/scripts/suite-stamp.sh" "$root/scripts/run-suite.sh" scripts/
# heavy (999 s) suites: h reads src/ only; f always fails; c needs a tool this host cannot have; u is unmeasured (`.`)
printf 's/h-selftest.sh\t999\ns/f-selftest.sh\t999\ns/c-selftest.sh\t999\ns/u-selftest.sh\t999\n' > benchmarks/selftest-weights.tsv
printf 's/h-selftest.sh\tsrc\ns/f-selftest.sh\tsrc\ns/c-selftest.sh\tsrc\ns/u-selftest.sh\t.\n' > benchmarks/suite-inputs.tsv
printf 's/c-selftest.sh\tzz-no-such-tool-for-this-host\n' > benchmarks/prepush-host-needs.tsv
# u is unmeasured (`.`) in suite-inputs; the extra-inputs row only makes the guard LIST it for a src/ change (its stamp is still keyed on the whole repo)
printf 's/u-selftest.sh\tsrc\n' > benchmarks/prepush-extra-inputs.tsv
for n in h c u; do printf '#!/usr/bin/env bash\ncat src/a >/dev/null\nexit 0\n' > "s/$n-selftest.sh"; done
printf '#!/usr/bin/env bash\n[ -f src/failflag ] && exit 7\nexit 0\n' > s/f-selftest.sh
touch src/failflag
echo a > src/a; echo x > other.txt; git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)
commit() { git add -A && git commit -q -m "$1"; }
rcof() { cat "$T/$1.rc"; }
guardrun() { OUTN=$1; shift; PREPUSH_SUITE_BUDGET=120 env "$@" bash scripts/prepush-guard.sh --base "$base" --head HEAD > "$T/$OUTN" 2>&1; echo $? > "$T/$OUTN.rc"; }

# the change under push touches src/: h, f, c and u (every row reads it or is `.`) are listed, 999 s each, over the budget
echo b >> src/a; commit touch
guardrun nostamp PREPUSH_HEAVY=ok
check "no stamp at all: PREPUSH_HEAVY=ok is REFUSED (exit 1)" 1 "$(rcof nostamp)"
check "no stamp: every listed suite is named with the command to run it" "yes yes yes" "$(has "$T/nostamp" 's/h-selftest.sh: missing stamp  run: bash scripts/run-suite.sh s/h-selftest.sh') $(has "$T/nostamp" 's/f-selftest.sh: missing stamp') $(has "$T/nostamp" 's/u-selftest.sh: missing stamp')"
check "no stamp: the host-incapable suite is NOT refused, it is deferred to CI by name" "yes no" "$(has "$T/nostamp" "deferred: s/c-selftest.sh -- this host lacks 'zz-no-such-tool-for-this-host'; CI runs it") $(has "$T/nostamp" 's/c-selftest.sh: missing')"
guardrun noack
check "no PREPUSH_HEAVY at all: still BLOCKED, and the message points at run-suite.sh" "1 yes" "$(rcof noack) $(has "$T/noack" 'bash scripts/run-suite.sh <suite>')"

bash scripts/run-suite.sh s/h-selftest.sh >/dev/null 2>&1; echo "h rc=$?" > "$T/h.run"
bash scripts/run-suite.sh s/f-selftest.sh >/dev/null 2>&1; echo $? > "$T/f.rc"
bash scripts/run-suite.sh s/u-selftest.sh >/dev/null 2>&1
check "run-suite.sh passes the suite's exit status through (the failing suite exits 7)" 7 "$(cat "$T/f.rc")"
check "a stamp is not part of the work tree (stamps live in .git, nothing to commit)" "" "$(git status --porcelain)"
guardrun failed PREPUSH_HEAVY=ok
check "a FAILED stamp (suite exited 7) does not count: refused, f named as failed, h and u accepted" "1 yes no no" "$(rcof failed) $(has "$T/failed" 's/f-selftest.sh: failed stamp') $(has "$T/failed" 's/h-selftest.sh: ') $(has "$T/failed" 's/u-selftest.sh: ')"

# make f pass (the flag it reads is an input: removing it changes the digest), re-run, everything is stamped
rm src/failflag; commit fixf
for s in h f u; do bash scripts/run-suite.sh "s/$s-selftest.sh" >/dev/null 2>&1; done
guardrun good PREPUSH_HEAVY=ok
check "every listed suite stamped passing for the current inputs (c deferred to CI): ACCEPTED, exit 0" "0 yes yes" "$(rcof good) $(has "$T/good" 'accepted on evidence: 3 suite(s)') $(has "$T/good" '1 deferred to CI')"

echo c >> src/a; commit editinput
guardrun stale PREPUSH_HEAVY=ok
check "an input changed after the stamps: STALE, refused, every stamped suite that reads it is named" "1 yes yes yes" "$(rcof stale) $(has "$T/stale" 's/h-selftest.sh: stale stamp') $(has "$T/stale" 's/f-selftest.sh: stale stamp') $(has "$T/stale" 's/u-selftest.sh: stale stamp')"
for s in h f u; do bash scripts/run-suite.sh "s/$s-selftest.sh" >/dev/null 2>&1; done
guardrun restamped PREPUSH_HEAVY=ok
check "re-run after the change: accepted again" 0 "$(rcof restamped)"

echo y > other.txt; commit unrelated
guardrun unrel PREPUSH_HEAVY=ok
check "an UNRELATED file changed: the narrow-row suites (h, f) keep their stamp, the unmeasured (.) suite u goes stale" "1 no no yes" "$(rcof unrel) $(has "$T/unrel" 's/h-selftest.sh: stale') $(has "$T/unrel" 's/f-selftest.sh: stale') $(has "$T/unrel" 's/u-selftest.sh: stale')"

# an edit to the suite file itself invalidates its stamp (the suite is its own input); an uncommitted edit counts too (working tree content)
printf '#!/usr/bin/env bash\n# edited\nexit 0\n' > s/h-selftest.sh
check "an unstaged edit of the suite file makes its stamp stale" "stale" "$(bash scripts/suite-stamp.sh check s/h-selftest.sh)"
git checkout -q -- s/h-selftest.sh
check "check output on the restored suite: valid" "valid" "$(bash scripts/suite-stamp.sh check s/h-selftest.sh)"
hi=$(bash scripts/suite-stamp.sh check s/c-selftest.sh); hrc=$?
check "check on a host-incapable suite: exit 4 and the missing tool is named" "4 host-incapable zz-no-such-tool-for-this-host" "$hrc $hi"

# a suite the guard runs ITSELF (under budget) leaves a valid stamp
rm -rf "$(git rev-parse --git-common-dir)/suite-stamps"
PREPUSH_SUITE_BUDGET=100000 PREPUSH_WALL_BUDGET=100000 bash scripts/prepush-guard.sh --base "$base" --head HEAD > "$T/selfrun" 2>&1
check "a suite the guard runs itself is stamped (valid afterwards)" "valid" "$(bash scripts/suite-stamp.sh check s/h-selftest.sh)"
# MUTATION PROOFS (p758): a planted change to scripts/suite-stamp.sh must flip the verdict `check` gives. Each mutant lives in its own fresh scratch-directory root,
# is INSERT-ONLY (the original line stays), and goes through the shared lib (anchor exactly once, not identical, not a duplicate, parses). Each is also
# offered as a CRASH (a syntax error planted on its own line) and as a NEUTER (replacement == original): the lib must REFUSE both, so neither can print MUTATION-RED.
# shellcheck source=lib/mutant.sh
source "$root/scripts/tests/lib/mutant.sh"
mut_init || exit 2
scn_stamp() { # SCRIPT WRITE_RC EDIT(yes|no): fixture repo with SCRIPT as its suite-stamp.sh; stamp the suite, optionally edit its input, print `check`
  local sc=$1 wrc=$2 edit=$3 d; d=$(mktemp -d "$T/mm.XXXXXX") || return 99
  ( cd "$d" && git init -q -b master . && mkdir -p scripts benchmarks src s && cp "$sc" scripts/suite-stamp.sh \
    && printf 's/h-selftest.sh\tsrc\n' > benchmarks/suite-inputs.tsv && printf '#!/usr/bin/env bash\nexit 0\n' > s/h-selftest.sh && echo a > src/a \
    && git add -A && git commit -q -m base && bash scripts/suite-stamp.sh write s/h-selftest.sh "$wrc" >/dev/null 2>&1 \
    && { [[ $edit != yes ]] || echo b >> src/a; } && bash scripts/suite-stamp.sh check s/h-selftest.sh 2>/dev/null )
}
mcase() { # NAME ANCHOR REPLACEMENT WANT_RC WANT_TEXT SCENARIO_ARGS...: the proof, its crash, its neuter
  local name=$1 a=$2 r=$3 wrc=$4 wt=$5 d; shift 5
  d=$(mktemp -d "$T/mp.XXXXXX") || exit 2
  CASES=$((CASES + 1))
  if mut_make "$root/scripts/suite-stamp.sh" "$d/suite-stamp.sh" "$a" "$r"; then
    mut_expect "$name" "$wrc" "$wt" -- scn_stamp "$d/suite-stamp.sh" "$@" || FAILED=$((FAILED + 1))
  else FAILED=$((FAILED + 1)); fi
  d=$(mktemp -d "$T/mc.XXXXXX") || exit 2
  check "mutation $name: the CRASH variant (syntax error planted) is refused, never RED" refused "$(mut_make "$root/scripts/suite-stamp.sh" "$d/suite-stamp.sh" "$a" "$r"$'\n@@@ ( syntax error' >/dev/null 2>&1 && echo made || echo refused)"
  d=$(mktemp -d "$T/mn.XXXXXX") || exit 2
  check "mutation $name: the NEUTER variant (replacement == original) is refused, never RED" refused "$(mut_make "$root/scripts/suite-stamp.sh" "$d/suite-stamp.sh" "$a" "$a" >/dev/null 2>&1 && echo made || echo refused)"
}
ctl=$(scn_stamp "$root/scripts/suite-stamp.sh" 0 yes); check "control, the real script: an input edited after a passing stamp reads stale" stale "$ctl"
ctl=$(scn_stamp "$root/scripts/suite-stamp.sh" 7 no); check "control, the real script: a stamp of a failing run reads failed" failed "$ctl"
# 1. the digest ignores the inputs (a constant) -> an edit after the stamp still reads valid
mcase digest-constant 'local m; m=$(manifest "$1") || exit 2' 'local m; m=$(manifest "$1") || exit 2; m=constant' 0 valid 0 yes
# 2. a failing run's stamp accepted -> a suite that exited 7 reads valid (the guard would accept PREPUSH_HEAVY=ok on it)
mcase failed-stamp-accepted '[[ "$src" == 0 ]] || { echo failed; exit 1; }' 'src=0; [[ "$src" == 0 ]] || { echo failed; exit 1; }' 0 valid 7 no
mut_cleanup
echo
echo "suite-stamp-selftest: $CASES cases, $FAILED failed"
[[ $FAILED == 0 ]]
