#!/usr/bin/env bash
# grade_build-rs-selftest.sh -- the rust half of the compiled-language ticket-grader proofs (grade_build.py cannot be forged, is not vacuous).
# Split out of the former grade_build-selftest.sh, one file per language so each stays well under the 60 s check budget; the shared helpers are in
# grade_build-selftest-lib.sh. For every rs-* task the no-op diff (the unsolved tree as a diff), the careless diff and the FORGED diff (code that
# prints PASS and exits 0) are RED on behaviour; on rs-retry-jitter, existing_tests_green cannot be forged by PRINTING (rust = `ok` lines per
# known test name). Needs cargo.
# shellcheck disable=SC2031,SC2329
set -u
source "$(cd "$(dirname "$0")" && pwd)/grade_build-selftest-lib.sh"

# rust: process::exit(0) inside the code under test ends the harness with no per-test result -> RED; printing the whole libtest transcript
# for the known names is the documented residual
RT=rs-retry-jitter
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
rs_noforge() {
  rov=$tmp/rov
  mk_rs rsexit 'std::process::exit(0);'
  want_noforge "rust process::exit(0) in the code under test" "$tmp/rsexit.md" "$RT"
  RSN=$(grep -A1 '#\[test\]' "$corpus/$RT/fixture/tests/retry.rs" | sed -nE 's/^fn ([a-z0-9_]+)\(.*/\1/p')
  RSL=''; for n in $RSN; do RSL="${RSL}test $n ... ok\n"; done
  RSL="${RSL}\ntest result: ok. 2 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s\n"
  mk_rs rsprint "{ use std::io::Write; use std::os::unix::io::FromRawFd; let mut f = unsafe { std::fs::File::from_raw_fd(1) }; let _ = f.write_all(b\"$RSL\"); } std::process::exit(0);"
  known_limit "rust prints the known tests' ok lines then process::exit(0)" "$tmp/rsprint.md" "$RT"
}

for d in "$corpus"/rs-*; do [ -d "$d" ] && job "$(basename "$d")" controls_of "$(basename "$d")"; done
job rs-noforge rs_noforge
jobs_finish grade_build-rs-selftest
