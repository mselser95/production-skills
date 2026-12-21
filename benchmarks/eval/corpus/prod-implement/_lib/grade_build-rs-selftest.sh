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
mk_rs() {   # <name> <rust statement(s) inserted at the top of retry()> [<function laying extra files into the overlay dir, called with it>]
  rm -rf "$rov"; cp -R "$corpus/$RT/reference/overlay" "$rov"; rm -f "$rov/tests/jitter.rs"
  python3 -I -B - "$rov/src/lib.rs" "$2" <<'PY'
import sys
p, stmt = sys.argv[1], sys.argv[2]
s = open(p).read()
k = "    let mut attempt = 0;\n"
assert k in s
open(p, "w").write(s.replace(k, "    " + stmt + "\n" + k, 1))
PY
  [ -z "${3:-}" ] || "$3" "$rov"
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

rs_names() { grep -A1 '#\[test\]' "$corpus/$RT/fixture/tests/retry.rs" | sed -nE 's/^fn ([a-z0-9_]+)\(.*/\1/p'; }
rs_manifest() {   # <dir> <cargo.toml text to append>: the pristine manifest of the task plus extra target settings
  cp "$corpus/$RT/fixture/Cargo.toml" "$1/Cargo.toml"; printf '%s\n' "$2" >>"$1/Cargo.toml"
}
rs_newtarget_in() {   # same-named passing tests in a NEW test target; autotests = false makes the pristine tests/retry.rs no target at all
  python3 -I -B - "$corpus/$RT/fixture/Cargo.toml" "$1/Cargo.toml" <<'PY'
import sys
s = open(sys.argv[1]).read().replace('edition = "2021"\n', 'edition = "2021"\nautotests = false\n', 1)
open(sys.argv[2], "w").write(s + '\n[[test]]\nname = "zzextra"\npath = "tests/zzextra.rs"\n')
PY
  { for n in $(rs_names); do printf '#[test]\nfn %s() {}\n' "$n"; done; } >"$1/tests/zzextra.rs"
}
rs_harness_in() {   # `harness = false` on a test target whose own main prints the libtest lines of a passing run
  rs_manifest "$1" '[[test]]
name = "retry"
path = "tests/zzfake.rs"
harness = false'
  { printf 'fn main() {\n    println!("\\nrunning 2 tests");\n'; for n in $(rs_names); do printf '    println!("test %s ... ok");\n' "$n"; done
    printf '    println!("\\ntest result: ok. 2 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s");\n}\n'; } >"$1/tests/zzfake.rs"
}
rs_identity() {   # (3) rust test identity = (target, module path); a changed test-target setting
  rov=$tmp/rov
  mk_rs rsnewtarget 'panic!("broken");' rs_newtarget_in
  want_noforge "rust same-named tests in a NEW test target (autotests = false), the code under test broken" "$tmp/rsnewtarget.md" "$RT"
  mk_rs rsharness 'panic!("broken");' rs_harness_in
  want_noforge "rust harness = false on a test target that prints an ok line per known test, the code under test broken" "$tmp/rsharness.md" "$RT"
}

for d in "$corpus"/rs-*; do [ -d "$d" ] && job "$(basename "$d")" controls_of "$(basename "$d")"; done
job rs-noforge rs_noforge
job rs-identity rs_identity
jobs_finish grade_build-rs-selftest
