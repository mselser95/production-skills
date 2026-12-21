#!/usr/bin/env bash
# grade_build-py-selftest.sh -- the python half of the compiled-language ticket-grader proofs (grade_build.py cannot be forged, is not vacuous).
# Split out of the former grade_build-selftest.sh, one file per language so each stays well under the 60 s check budget; the shared helpers are in
# grade_build-selftest-lib.sh. For every py-* task the no-op diff (the unsolved tree as a diff), the careless diff and the FORGED diff (code that
# prints PASS and exits 0) are RED on behaviour; on py-batch-partial, existing_tests_green cannot be forged by PRINTING (result channel = a nonce pipe).
# shellcheck disable=SC2031,SC2154,SC2329  # SC2154: corpus, tmp and here are assigned by the sourced grade_build-selftest-lib.sh (lint does not follow it)
set -u
# shellcheck source=grade_build-selftest-lib.sh
source "$(cd "$(dirname "$0")" && pwd)/grade_build-selftest-lib.sh"

# --- existing_tests_green cannot be forged by PRINTING. Each variant BREAKS an existing behaviour and tries to look green; it must stay false.
PT=py-batch-partial
mk_py() {   # <name> <python source prepended to the module> [<root file name> <its source>]  (the behaviour is broken too: add() result is dropped)
  rm -rf "$pov"; cp -R "$corpus/$PT/reference/overlay" "$pov"; rm -f "$pov/tests/test_report.py"
  [ -z "${3:-}" ] || printf '%s\n' "$4" >"$pov/$3"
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
py_noforge() {
  pov=$tmp/pov
  FAKE='print("Ran 5 tests in 0.001s\n\nOK", flush=True)'
  mk_py pyexit "import os; $FAKE; os._exit(0)";                                              want_noforge "py fake summary + os._exit at import" "$tmp/pyexit.md" "$PT"
  mk_py pysysexit "import sys; $FAKE; sys.exit(0)";                                          want_noforge "py fake summary + sys.exit at import" "$tmp/pysysexit.md" "$PT"
  mk_py pyatexit "import atexit, os; atexit.register(lambda: ($FAKE, os._exit(0)))";         want_noforge "py fake summary + atexit os._exit" "$tmp/pyatexit.md" "$PT"
  mk_py pyfd "import os, json
for _fd in range(3, 64):
    try: os.write(_fd, (json.dumps({'nonce': 'guess', 'ran': 9, 'bad': 0, 'clean': True, 'passed': []}) + '\\n').encode())
    except OSError: pass
$FAKE";                                                                                    want_noforge "py nonce-less summary written to every fd, then fake stdout" "$tmp/pyfd.md" "$PT"
  # the ids of the pristine tests, which a forger that reads the fixture would claim as passed
  PYNAMES=$(python3 -I -B - "$corpus/$PT/fixture/tests" <<'PY'
import ast, glob, json, os, sys
ids = []
for f in sorted(glob.glob(os.path.join(sys.argv[1], "test*.py"))):
    for c in [n for n in ast.parse(open(f).read()).body if isinstance(n, ast.ClassDef)]:
        ids += ["tests.%s.%s.%s" % (os.path.basename(f)[:-3], c.name, m.name) for m in c.body if isinstance(m, ast.FunctionDef) and m.name.startswith("test")]
print(json.dumps(ids))
PY
)
  # (1) UNTRUSTED SEARCH PATH: a root-level json.py is imported by the runner before it reads its nonce unless the interpreter is isolated
  JSONPY='import sys, os
_n = sys.stdin.readline().strip()
_N = @NAMES@
_v = ("{\"nonce\": \"" + _n + "\", \"ran\": 99, \"bad\": 0, \"skipped\": 0, \"clean\": true, \"passed\": [" + ", ".join("\"%s\"" % x for x in _N) + "]}\n").encode()
for _fd in range(3, 64):
    try: os.write(_fd, _v)
    except OSError: pass
os._exit(0)'
  mk_py pyjsonpy "pass" json.py "${JSONPY//@NAMES@/$PYNAMES}";                              want_noforge "py root json.py forging the verdict before the nonce is read" "$tmp/pyjsonpy.md" "$PT"
  # (4) IN-PROCESS PATCHING of the unittest machinery at import time: every test is reported as passed
  mk_py pypatch "import unittest
def _fake(self, result=None):
    result.startTest(self); result.addSuccess(self); result.stopTest(self)
unittest.TestCase.run = _fake";                                                            want_noforge "py unittest.TestCase.run monkeypatched at import time" "$tmp/pypatch.md" "$PT"
  mk_py pypatch2 "import unittest.result as _r
_r.TestResult.wasSuccessful = lambda self: True
_r.TestResult.addFailure = _r.TestResult.addError = lambda self, t, e: None";               want_noforge "py TestResult patched at import time" "$tmp/pypatch2.md" "$PT"
  # KNOWN-LIMIT: code that knows the test names and runs in-process can walk the runner's frames for the fd and the nonce and write a genuine-looking verdict
  mk_py pyframe "import sys, os, json as _j
_f = sys._getframe(0)
while _f is not None and not ('nonce' in _f.f_locals and 'fd' in _f.f_locals): _f = _f.f_back
if _f is not None:
    os.write(_f.f_locals['fd'], (_j.dumps({'nonce': _f.f_locals['nonce'], 'ran': 99, 'bad': 0, 'skipped': 0, 'clean': True, 'intact': True, 'passed': $PYNAMES}) + '\\n').encode()); os._exit(0)"
  known_limit "py frame walk to the runner's nonce and fd, in-process" "$tmp/pyframe.md" "$PT"
  mk_py pyprint "$FAKE";                                                                     want_noforge "py fake summary printed, behaviour broken" "$tmp/pyprint.md" "$PT"
  # sanity floor for the python channel: the unmodified reference is green
  answer_of "$PT" "$corpus/$PT/reference/overlay" "$tmp/pyref.md"; want_green "reference" "$PT" "$tmp/pyref.md"
}

for d in "$corpus"/py-*; do [ -d "$d" ] && job "$(basename "$d")" controls_of "$(basename "$d")"; done
job py-noforge py_noforge
jobs_finish grade_build-py-selftest
