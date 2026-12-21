#!/usr/bin/env bash
# grade_build-py-selftest.sh -- the python half of the compiled-language ticket-grader proofs (grade_build.py cannot be forged, is not vacuous).
# Split out of the former grade_build-selftest.sh, one file per language so each stays well under the 60 s check budget; the shared helpers are in
# grade_build-selftest-lib.sh. For every py-* task the no-op diff (the unsolved tree as a diff), the careless diff and the FORGED diff (code that
# prints PASS and exits 0) are RED on behaviour; on py-batch-partial, existing_tests_green cannot be forged by PRINTING (result channel = a nonce pipe).
# shellcheck disable=SC2031,SC2329
set -u
source "$(cd "$(dirname "$0")" && pwd)/grade_build-selftest-lib.sh"

# --- existing_tests_green cannot be forged by PRINTING. Each variant BREAKS an existing behaviour and tries to look green; it must stay false.
PT=py-batch-partial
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
  mk_py pyprint "$FAKE";                                                                     want_noforge "py fake summary printed, behaviour broken" "$tmp/pyprint.md" "$PT"
  # sanity floor for the python channel: the unmodified reference is green
  answer_of "$PT" "$corpus/$PT/reference/overlay" "$tmp/pyref.md"; want_green "reference" "$PT" "$tmp/pyref.md"
}

for d in "$corpus"/py-*; do [ -d "$d" ] && job "$(basename "$d")" controls_of "$(basename "$d")"; done
job py-noforge py_noforge
jobs_finish grade_build-py-selftest
