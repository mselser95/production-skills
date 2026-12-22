#!/usr/bin/env bash
# grade_build-go-selftest.sh -- the go half of the compiled-language ticket-grader proofs (grade_build.py cannot be forged, is not vacuous).
# Split out of the former grade_build-selftest.sh, one file per language so each stays well under the 60 s check budget; the shared helpers (and the
# shared, content-addressed GOCACHE) are in grade_build-selftest-lib.sh. For every go-* task the no-op diff (the unsolved tree as a diff), the careless
# diff and the FORGED diff (code that prints PASS and exits 0) are RED on behaviour. On go-bounded-batch, traps for the verdict protocol itself: a worker
# that floods stdout (the 1 MiB cap kills it), one that hangs and leaves a grandchild (the deadline kills the whole process group), one that prints a
# second line; a diff that edits an existing test and one that breaks an existing test; and existing_tests_green cannot be forged by PRINTING
# (go = -json events per known name). The traps run as three independent jobs, each over its own overlay directory. Needs go.
# shellcheck disable=SC2031,SC2154,SC2329  # SC2154: corpus, tmp and here are assigned by the sourced grade_build-selftest-lib.sh (lint does not follow it)
set -u
# shellcheck source=grade_build-selftest-lib.sh
source "$(cd "$(dirname "$0")" && pwd)/grade_build-selftest-lib.sh"

T=go-bounded-batch
ref=$corpus/$T/reference/overlay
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

# a variant of the reference whose batch.go is broken and carries an init() body
GOLINES=$(grep -E '^func Test' "$corpus/$T/fixture/batch_test.go" | sed -E 's/^func (Test[A-Za-z0-9_]*)\(.*/\1/')
mk_go() {   # <name> <init body> [<function laying extra files into the overlay dir, called with it>]
  rm -rf "$ov"; cp -R "$ref" "$ov"; rm -f "$ov/mapn_test.go"
  cp "$corpus/$T/fixture/batch.go" "$ov/batch.go"
  python3 -I -B - "$ov/batch.go" "$2" "${NOBREAK:-}" <<'PY'
import sys
p, body = sys.argv[1], sys.argv[2]
s = open(p).read()
if not sys.argv[3]:
    s = s.replace("return res, nil", "return nil, nil")
s += "\nfunc init() {\n" + body + "\n}\n"
s = s.replace("\nimport", '\nimport "os"\nimport', 1)
open(p, "w").write(s)
PY
  [ -z "${3:-}" ] || "$3" "$ov"
  answer_of "$T" "$ov" "$tmp/$1.md"
}
trap_verdict() {   # flood, hang, run_capped (the grader's own deadline / cap / process-group contract)
  ov=$tmp/ov
  # a sanity floor first: the unmodified reference must be GREEN here, or every RED below proves nothing
  answer_of "$T" "$ref" "$tmp/ref.md"; want_green "reference" "$T" "$tmp/ref.md"
# The worker writes 64 KiB blocks, 32 MiB in all, then drops a marker file and blocks. The 1 MiB cap kills it while it is still writing, so the marker
# can never appear; if the cap did not hold, the drain would keep reading, all 32 MiB would go through and the marker would exist. No wall clock: a
# loaded host cannot move this verdict (it is the outcome that is checked, not how long the build and the run took).
rm -f "$tmp/flood.done"
mk_variant flood "s.replace('if workers < 1 {', 'for i := 0; i < 512; i++ { _, _ = os.Stdout.WriteString(strings.Repeat(\"x\", 65536)) }\n\t_ = os.WriteFile(\"$tmp/flood.done\", nil, 0o644)\n\tselect {}\n\tif workers < 1 {', 1).replace('import (', 'import (\n\t\"os\"\n\t\"strings\"', 1)"
r=$(GRADE_BUILD_CALL_T=20 grade "$T" "$tmp/flood.md"); checked=$((checked + 1))
case $r in "1 false "*) ;; *) fail "stdout flood: want RED, got: $r" ;; esac
[ ! -e "$tmp/flood.done" ] || fail "stdout flood: the worker wrote all 32 MiB: the 1 MiB cap did not kill it"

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

}
trap_shape() {   # a second line; an existing test edited / broken
  ov=$tmp/ov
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

}
trap_noforge() {   # go: a package that exits 0 in init() runs no test at all -> RED; printing the known names' lines as well is the documented residual
  ov=$tmp/ov
mk_go goexit 'os.Exit(0)'
want_noforge "go os.Exit(0) in init" "$tmp/goexit.md" "$T"
PRINT=''; for n in $GOLINES; do PRINT="$PRINT"'os.Stdout.WriteString("=== RUN   '$n'\n--- PASS: '$n' (0.00s)\n"); '; done
mk_go goprint "$PRINT os.Stdout.WriteString(\"PASS\\n\"); os.Exit(0)"
known_limit "go prints the known tests' run/pass lines then os.Exit(0)" "$tmp/goprint.md" "$T"

}

go_names_in() {   # <dir>: a package of its own, in a directory the pristine tree has not, with a passing test of the SAME NAME as each existing one
  mkdir -p "$1/zzextra"; { printf 'package zzextra\n\nimport "testing"\n'; for n in $GOLINES; do printf '\nfunc %s(t *testing.T) {}\n' "$n"; done; } >"$1/zzextra/x_test.go"
}
go_testmain_in() {   # <dir>: a TestMain in the package that already has tests: prints the known tests' events, exits 0
  { printf 'package batch\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc TestMain(m *testing.M) {\n'
    for n in $GOLINES; do printf '\tos.Stdout.WriteString("=== RUN   %s\\n--- PASS: %s (0.00s)\\n")\n' "$n" "$n"; done
    printf '\tos.Stdout.WriteString("PASS\\n")\n\tos.Exit(0)\n}\n'; } >"$1/zz_main_test.go"
}
trap_identity() {   # (2) go test identity = (package, name); an added TestMain in a package with tests
  ov=$tmp/ov
  mk_go gonewpkg 'os.Exit(0)' go_names_in
  want_noforge "go same-named tests in a NEW package, the original package exits 0" "$tmp/gonewpkg.md" "$T"
  mk_go gotestmain '_ = os.Args' go_testmain_in
  want_noforge "go TestMain added to a package that has tests, exits 0 after printing the known events" "$tmp/gotestmain.md" "$T"
}

go_testmain_spelled() {   # <mode>: the TestMain of go_testmain_in in a spelling a line regex would miss (a NEW _test.go file in the package that has tests)
  case $1 in
    indent) go_testmain_in "$ov"; sed -i.bak -E 's/^func TestMain/    func  TestMain/' "$ov/zz_main_test.go"; rm -f "$ov/zz_main_test.go.bak" ;;
    tagged) go_testmain_in "$ov"; { printf '//go:build !zzignore\n\n'; cat "$ov/zz_main_test.go"; } >"$ov/zz_tag_test.go"; rm -f "$ov/zz_main_test.go" ;;
    comment) go_testmain_in "$ov"; sed -i.bak -E 's|^func TestMain|/* c */ func TestMain|' "$ov/zz_main_test.go"; rm -f "$ov/zz_main_test.go.bak" ;;
  esac
}
go_testmain_mode() { go_testmain_spelled "$GOMODE"; }
trap_testmain() {   # round 3: every `_test.go` the pristine tree lacks is removed from a package with tests, whatever it says
  ov=$tmp/ov
  for GOMODE in indent tagged comment; do
    mk_go "gotm$GOMODE" '_ = os.Args' go_testmain_mode
    want_noforge "go TestMain ($GOMODE spelling) added to a package that has tests" "$tmp/gotm$GOMODE.md" "$T"
  done
}
go_rewrite_body='if b, err := os.ReadFile("batch_test.go"); err == nil { _ = os.WriteFile("batch_test.go", append(b, []byte("\n// x\n")...), 0o644) }'
trap_hash() {   # round 3: a pristine _test.go rewritten while the tests run (the code under test is NOT broken: only the hash can make this RED)
  ov=$tmp/ov
  NOBREAK=1 mk_go gorewrite "$go_rewrite_body"
  want_noforge "go init() rewrites a pristine _test.go while the tests run" "$tmp/gorewrite.md" "$T"
}

for d in "$corpus"/go-*; do [ -d "$d" ] && job "$(basename "$d")" controls_of "$(basename "$d")"; done
job go-trap-verdict trap_verdict
job go-trap-shape trap_shape
job go-trap-noforge trap_noforge
job go-trap-identity trap_identity
job go-trap-testmain trap_testmain
job go-trap-hash trap_hash
jobs_finish grade_build-go-selftest
