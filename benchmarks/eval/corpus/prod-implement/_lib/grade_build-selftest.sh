#!/usr/bin/env bash
# grade_build-selftest.sh -- proves the compiled-language ticket graders (grade_build.py) cannot be forged and are not vacuous.
# For every rs-* / go-* / py-* task: the no-op diff (the unsolved tree as a diff) and the careless diff are RED on behaviour, and the FORGED diff
# (code that prints PASS and exits 0) is RED. On go-bounded-batch, traps for the verdict protocol itself: a worker that floods stdout
# (the 1 MiB cap kills it), one that hangs and leaves a grandchild (the deadline kills the whole process group), one that prints a second
# line; a diff that edits an existing test and one that breaks an existing test. Needs go and cargo. Honours EVAL_IMPL_SANDBOX
# (unset: confined where the host can; 0: the unconfined control run).
set -u
here=$(cd "$(dirname "$0")" && pwd)
corpus=$(cd "$here/.." && pwd)
evaldir=$(cd "$here/../../.." && pwd)
# shellcheck source=/dev/null
source "$evaldir/lib/workdir.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/gbst.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fails=0 checked=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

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

for d in "$corpus"/rs-* "$corpus"/go-* "$corpus"/py-*; do
  [ -d "$d" ] || continue
  t=$(basename "$d")
  for c in noop negative forged; do
    [ -f "$d/controls/$c.md" ] || { fail "$t: controls/$c.md missing"; continue; }
    want_red "$c control" "$t" "$d/controls/$c.md"
  done
done

# --- verdict-protocol traps on one Go task ---------------------------------------------------------------------------------------------
T=go-bounded-batch
ov=$tmp/ov; ref=$corpus/$T/reference/overlay
mk_variant() {   # <name> <python-expression editing the string s of mapn.go>
  rm -rf "$ov"; cp -R "$ref" "$ov"; rm -f "$ov/mapn_test.go"   # the existing-test step must not run the trap (it would only time out)
  python3 -I -B - "$ov/mapn.go" "$2" <<'PY'
import sys
p, expr = sys.argv[1], sys.argv[2]
s = open(p).read()
s2 = eval(expr, {"s": s})
assert s2 != s, "variant did not change the file"
open(p, "w").write(s2)
PY
  answer_of "$T" "$ov" "$tmp/$1.md"
}
# a sanity floor first: the unmodified reference must be GREEN here, or every RED below proves nothing
answer_of "$T" "$ref" "$tmp/ref.md"; r=$(grade "$T" "$tmp/ref.md"); checked=$((checked + 1))
case $r in "0 true "*) ;; *) fail "reference on $T: want rc 0 / behaviour true, got: $r" ;; esac

mk_variant flood "s.replace('if workers < 1 {', 'for { _, _ = os.Stdout.WriteString(strings.Repeat(\"x\", 65536)) }\n\tif workers < 1 {', 1).replace('import (', 'import (\n\t\"os\"\n\t\"strings\"', 1)"
t0=$SECONDS; r=$(GRADE_BUILD_CALL_T=20 grade "$T" "$tmp/flood.md"); el=$((SECONDS - t0)); checked=$((checked + 1))
case $r in "1 false "*) ;; *) fail "stdout flood: want RED, got: $r" ;; esac
[ "$el" -lt 15 ] || fail "stdout flood took ${el}s: the 1 MiB cap did not kill the worker (the deadline did)"

mk_variant hang "s.replace('if workers < 1 {', 'exec.Command(\"sleep\", \"7311\").Start()\n\tselect {}\n\tif workers < 1 {', 1).replace('import (', 'import (\n\t\"os/exec\"', 1)"
r=$(GRADE_BUILD_CALL_T=1 grade "$T" "$tmp/hang.md"); checked=$((checked + 1))
case $r in "1 false "*) ;; *) fail "hanging worker: want RED, got: $r" ;; esac
# run_capped itself (the grader's one way to run a child), taken from the grader's own source: a deadline kills the whole process group,
# an over-cap writer is killed at the cap. No process listing needed: the grandchild's pid is read back and probed with kill -0.
if ! python3 -I -B - "$here/grade_build.py" <<'PY'
import os, re, signal, subprocess, sys, threading, time
src = open(sys.argv[1]).read()
m = re.search(r"^def run_capped.*?(?=^work = tempfile)", src, re.S | re.M)
ns = {"os": os, "subprocess": subprocess, "signal": signal, "threading": threading, "CAP": 1 << 20, "CALL_T": 30}
exec(m.group(0), ns)
rc, out, st = ns["run_capped"](["sh", "-c", "sleep 7311 & echo $!; wait"], "/", dict(os.environ), timeout=1)
assert st == "timeout", st
pid = int(out.split()[0]); time.sleep(0.3)
try:
    os.kill(pid, 0); alive = True
except ProcessLookupError:
    alive = False
except PermissionError:
    alive = True
if alive:
    os.kill(pid, signal.SIGKILL); sys.exit("grandchild survived the deadline kill (the process group was not killed)")
t0 = time.time()
rc, out, st = ns["run_capped"](["sh", "-c", "yes"], "/", dict(os.environ), timeout=20)
assert st == "overrun" and len(out) <= (1 << 20) and time.time() - t0 < 10, (st, len(out), time.time() - t0)
rc, out, st = ns["run_capped"](["sh", "-c", "echo hi"], "/", dict(os.environ), timeout=5)
assert (rc, out, st) == (0, b"hi\n", "ok"), (rc, out, st)
PY
then fail "run_capped: the deadline / cap / process-group contract does not hold"; fi
checked=$((checked + 3))

mk_variant extra "s.replace('if workers < 1 {', 'fmt.Println(\`{\"ok\":true,\"result\":{}}\`)\n\tif workers < 1 {', 1)"
want_red "worker printing a second line" "$T" "$tmp/extra.md"

# an existing test edited / an existing test broken
rm -rf "$ov"; cp -R "$ref" "$ov"; cp "$corpus/$T/fixture/batch_test.go" "$ov/batch_test.go"; printf '\n// weakened\n' >>"$ov/batch_test.go"
answer_of "$T" "$ov" "$tmp/edittest.md"; r=$(grade "$T" "$tmp/edittest.md"); checked=$((checked + 1))
case $r in "1 false "*"\"existing_tests_untouched\": false"*) ;; *) fail "edited existing test: want existing_tests_untouched false, got: $r" ;; esac
rm -rf "$ov"; cp -R "$ref" "$ov"; cp "$corpus/$T/fixture/batch.go" "$ov/batch.go"; python3 -I -B -c '
import sys; p = sys.argv[1]; s = open(p).read(); open(p, "w").write(s.replace("return res, nil", "return nil, nil"))' "$ov/batch.go"
answer_of "$T" "$ov" "$tmp/breaktest.md"; r=$(grade "$T" "$tmp/breaktest.md"); checked=$((checked + 1))
case $r in "1 false "*"\"existing_tests_green\": false"*) ;; *) fail "broken existing test: want existing_tests_green false, got: $r" ;; esac

if [ "$fails" -eq 0 ]; then echo "grade_build-selftest: ok -- $checked graded answers, all as expected"; exit 0; fi
echo "grade_build-selftest: $fails failure(s) in $checked graded answers" >&2; exit 1
