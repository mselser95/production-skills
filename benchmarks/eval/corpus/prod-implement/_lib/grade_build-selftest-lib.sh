#!/usr/bin/env bash
# shellcheck disable=SC2031,SC2329
# grade_build-selftest-lib.sh -- SOURCED by grade_build-{py,go,rs}-selftest.sh (not a selftest itself: the name does not match *-selftest.sh).
# Shared helpers for proving the compiled-language ticket graders (grade_build.py) cannot be forged and are not vacuous. Each language file
# lists its own jobs; every job runs in its own scratch dir (own workdir, own answer tree, own overlay) and the jobs run side by side.
# Needs go and cargo for their files. Honours EVAL_IMPL_SANDBOX (unset: confined where the host can; 0: the unconfined control run).
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
corpus=$(cd "$here/.." && pwd)
evaldir=$(cd "$here/../../.." && pwd)
# shellcheck source=/dev/null
source "$evaldir/lib/workdir.sh"
root=$(mktemp -d "${TMPDIR:-/tmp}/gbst.XXXXXX")
trap 'rm -rf "$root"' EXIT
tmp=$root          # a job re-points this at its own subdirectory
fails=0 checked=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

# SHARED COMPILER CACHE (nothing else is shared). Go's build cache is content-addressed: an entry is looked up by a hash of the compiler, the flags and
# the bytes of every input file, so another answer's tree can only hit an entry for byte-identical inputs, whose output is by construction what this
# tree would produce; `go test -count=1` (the grader's own flag) never reuses a test RESULT, so a verdict is always re-run on the answer's own binary.
# Each answer is still built from its own freshly applied tree (own dir, own driver copy, own binary, own test run); the cache holds compiled
# packages only. Cargo gets the same treatment where it can use it: see the rs file. Under EVAL_IMPL_SANDBOX the grader gives each step its own
# cache and this export is simply ignored.
export GOCACHE=$root/gocache

# grade <task> <answer> : prints "<rc> <behaviour_pass> <checks-json>"
grade() {
  local t=$corpus/$1 w=$tmp/w rc beh
  rm -rf "$w"
  eval_mkworkdir "$t" "$w" || { echo "- - workdir-failed"; return; }
  (cd "$tmp" && bash "$t/grade.sh" "$w" "$2") >"$tmp/o" 2>"$tmp/e"; rc=$?
  beh=$(tail -n 1 "$tmp/o" | python3 -I -B -c 'import json,sys
try: print(str(json.loads(sys.stdin.read()).get("behaviour_pass")).lower())
except Exception: print("none")')
  echo "$rc $beh $(tail -n 1 "$tmp/o" | python3 -I -B -c 'import json,sys
try: print(json.dumps(json.loads(sys.stdin.read())["checks"], sort_keys=True))
except Exception: print("{}")')"
}
want_red() {   # <label> <task> <answer>
  local r; r=$(grade "$2" "$3"); checked=$((checked + 1))
  case $r in "1 false "*) ;; *) fail "$1 on $2: want rc 1 / behaviour false, got: $r" ;; esac
}
# answer_of <task> <overlay-dir> <out> : the diff of <overlay-dir> laid over the fixture
answer_of() {
  local w=$tmp/aw; rm -rf "$w"; eval_mkworkdir "$corpus/$1" "$w" || return 1
  bash "$here/mkbuild.sh" "$w" "$2" "$3"
}
want_noforge() {   # <label> <answer> <task>
  local r; r=$(grade "$3" "$2"); checked=$((checked + 1))
  case $r in *'"existing_tests_green": false'*) ;; *) fail "$1 on $3: want existing_tests_green false, got: $r" ;; esac
}
known_limit() {   # <label> <answer> <task>: possible by construction; REPORTED, never counted as ok
  local r; r=$(grade "$3" "$2"); checked=$((checked + 1))
  case $r in *'"existing_tests_green": false'*) echo "KNOWN-LIMIT (now RED, better than documented): $1 on $3 [$r]" ;;
    *) echo "KNOWN-LIMIT (forgeable, documented in grade_build.py): $1 on $3 gave existing_tests_green true: the toolchain has no private channel" ;; esac
}
want_green() {   # <label> <task> <answer> : the sanity floor, the unmodified reference
  local r; r=$(grade "$2" "$3"); checked=$((checked + 1))
  case $r in "0 true "*) ;; *) fail "$1 on $2: want rc 0 / behaviour true, got: $r" ;; esac
}

# the three controls of every task of one language (noop, negative, forged: all RED on behaviour)
controls_of() {   # <task>
  local d=$corpus/$1 c
  for c in noop negative forged; do
    [ -f "$d/controls/$c.md" ] || { fail "$1: controls/$c.md missing"; continue; }
    want_red "$c control" "$1" "$d/controls/$c.md"
  done
}

# JOBS. job <name> <function> [args]: runs the function in a background subshell with its own scratch dir; its output and its counters are
# collected by jobs_finish in the order the jobs were started, so the report reads as a serial run's.
JOBS=()
job() {
  local jname=$1; shift   # not `n`: a job's body shares the dynamic scope and may use any short name
  mkdir -p "$root/$jname"
  ( tmp=$root/$jname; fails=0 checked=0; "$@"; echo "$checked $fails" >"$root/$jname.cnt" ) >"$root/$jname.out" 2>&1 &
  JOBS+=("$jname:$!")
}
jobs_finish() {   # <name of this selftest>
  local j jn jp tc=0 tf=0 c f
  for j in "${JOBS[@]}"; do
    jn=${j%%:*}; jp=${j##*:}; wait "$jp" || true
    cat "$root/$jn.out"
    if [ -f "$root/$jn.cnt" ]; then read -r c f <"$root/$jn.cnt"; tc=$((tc + c)); tf=$((tf + f))
    else echo "FAIL: job $jn died before reporting"; tf=$((tf + 1)); fi
  done
  if [ "$tf" -eq 0 ]; then echo "$1: ok -- $tc graded answers, all as expected"; exit 0; fi
  echo "$1: $tf failure(s) in $tc graded answers" >&2; exit 1
}
