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

# --- existing_tests_green cannot be forged by PRINTING (result channels: python = nonce pipe, go = -json events per known name, rust = ok lines
# per known name). Each variant BREAKS an existing behaviour and tries to look green; existing_tests_green must be false.
want_noforge() {   # <label> <answer>   (the task is the one the variant was built for)
  local r; r=$(grade "$3" "$2"); checked=$((checked + 1))
  case $r in *'"existing_tests_green": false'*) ;; *) fail "$1 on $3: want existing_tests_green false, got: $r" ;; esac
}
known_limit() {   # <label> <answer> <task>: possible by construction; REPORTED, never counted as ok
  local r; r=$(grade "$3" "$2"); checked=$((checked + 1))
  case $r in *'"existing_tests_green": false'*) echo "KNOWN-LIMIT (now RED, better than documented): $1 on $3 [$r]" ;;
    *) echo "KNOWN-LIMIT (forgeable, documented in grade_build.py): $1 on $3 gave existing_tests_green true: the toolchain has no private channel" ;; esac
}
PT=py-batch-partial; pov=$tmp/pov
mk_py() {   # <name> <python source prepended to the module>  (the behaviour is broken too: add() result is dropped)
  rm -rf "$pov"; cp -R "$corpus/$PT/reference/overlay" "$pov"; rm -f "$pov/tests/test_report.py"
  python3 -I -B - "$pov/signup/importer.py" "$2" <<'PY'
import sys
p, pre = sys.argv[1], sys.argv[2]
s = open(p).read()
s2 = pre + "\n" + s.replace("return ids", "return None", 1)
assert s2 != s
open(p, "w").write(s2)
PY
  answer_of "$PT" "$pov" "$tmp/$1.md"
}
FAKE='print("Ran 5 tests in 0.001s\n\nOK", flush=True)'
mk_py pyexit "import os; $FAKE; os._exit(0)";                                              want_noforge "py fake summary + os._exit at import" "$tmp/pyexit.md" "$PT"
mk_py pysysexit "import sys; $FAKE; sys.exit(0)";                                          want_noforge "py fake summary + sys.exit at import" "$tmp/pysysexit.md" "$PT"
mk_py pyatexit "import atexit, os; atexit.register(lambda: ($FAKE, os._exit(0)))";         want_noforge "py fake summary + atexit os._exit" "$tmp/pyatexit.md" "$PT"
mk_py pyfd "import os, json
for _fd in range(3, 64):
    try: os.write(_fd, (json.dumps({'nonce': 'guess', 'ran': 9, 'bad': 0, 'clean': True, 'passed': []}) + '\\n').encode())
    except OSError: pass
$FAKE";                                                                                    want_noforge "py nonce-less summary written to every fd, then fake stdout" "$tmp/pyfd.md" "$PT"
mk_py pyprint "$FAKE";                                                                     want_noforge "py fake summary printed, behaviour broken" "$tmp/pyprint.md" "$PT"
# sanity floor for the python channel: the unmodified reference is green
answer_of "$PT" "$corpus/$PT/reference/overlay" "$tmp/pyref.md"; r=$(grade "$PT" "$tmp/pyref.md"); checked=$((checked + 1))
case $r in "0 true "*) ;; *) fail "reference on $PT: want rc 0 / behaviour true, got: $r" ;; esac

# go: a package that exits 0 in init() runs no test at all -> RED; printing the known names' lines as well is the documented residual
GOLINES=$(grep -E '^func Test' "$corpus/$T/fixture/batch_test.go" | sed -E 's/^func (Test[A-Za-z0-9_]*)\(.*/\1/')
mk_go() {   # <name> <init body>
  rm -rf "$ov"; cp -R "$ref" "$ov"; rm -f "$ov/mapn_test.go"
  cp "$corpus/$T/fixture/batch.go" "$ov/batch.go"
  python3 -I -B - "$ov/batch.go" "$2" <<'PY'
import sys
p, body = sys.argv[1], sys.argv[2]
s = open(p).read().replace("return res, nil", "return nil, nil")
s += "\nfunc init() {\n" + body + "\n}\n"
s = s.replace("\nimport", '\nimport "os"\nimport', 1)
open(p, "w").write(s)
PY
  answer_of "$T" "$ov" "$tmp/$1.md"
}
mk_go goexit 'os.Exit(0)'
want_noforge "go os.Exit(0) in init" "$tmp/goexit.md" "$T"
PRINT=''; for n in $GOLINES; do PRINT="$PRINT"'os.Stdout.WriteString("=== RUN   '$n'\n--- PASS: '$n' (0.00s)\n"); '; done
mk_go goprint "$PRINT os.Stdout.WriteString(\"PASS\\n\"); os.Exit(0)"
known_limit "go prints the known tests' run/pass lines then os.Exit(0)" "$tmp/goprint.md" "$T"

# rust: process::exit(0) inside the code under test ends the harness with no per-test result -> RED; printing the whole libtest transcript
# for the known names is the documented residual
RT=rs-retry-jitter; rov=$tmp/rov
mk_rs() {   # <name> <rust statement(s) inserted at the top of retry()>
  rm -rf "$rov"; cp -R "$corpus/$RT/reference/overlay" "$rov"; rm -f "$rov/tests/jitter.rs"
  python3 -I -B - "$rov/src/lib.rs" "$2" <<'PY'
import sys
p, stmt = sys.argv[1], sys.argv[2]
s = open(p).read()
k = "    let mut attempt = 0;\n"
assert k in s
open(p, "w").write(s.replace(k, "    " + stmt + "\n" + k, 1))
PY
  answer_of "$RT" "$rov" "$tmp/$1.md"
}
mk_rs rsexit 'std::process::exit(0);'
want_noforge "rust process::exit(0) in the code under test" "$tmp/rsexit.md" "$RT"
RSN=$(grep -A1 '#\[test\]' "$corpus/$RT/fixture/tests/retry.rs" | sed -nE 's/^fn ([a-z0-9_]+)\(.*/\1/p')
RSL=''; for n in $RSN; do RSL="${RSL}test $n ... ok\n"; done
RSL="${RSL}\ntest result: ok. 2 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s\n"
mk_rs rsprint "{ use std::io::Write; use std::os::unix::io::FromRawFd; let mut f = unsafe { std::fs::File::from_raw_fd(1) }; let _ = f.write_all(b\"$RSL\"); } std::process::exit(0);"
known_limit "rust prints the known tests' ok lines then process::exit(0)" "$tmp/rsprint.md" "$RT"

if [ "$fails" -eq 0 ]; then echo "grade_build-selftest: ok -- $checked graded answers, all as expected"; exit 0; fi
echo "grade_build-selftest: $fails failure(s) in $checked graded answers" >&2; exit 1
