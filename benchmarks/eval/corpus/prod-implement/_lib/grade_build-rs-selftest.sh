#!/usr/bin/env bash
# grade_build-rs-selftest.sh -- the rust half of the compiled-language ticket-grader proofs (grade_build.py cannot be forged, is not vacuous).
# Split out of the former grade_build-selftest.sh, one file per language so each stays well under the 60 s check budget; the shared helpers are in
# grade_build-selftest-lib.sh. For every rs-* task the no-op diff (the unsolved tree as a diff), the careless diff and the FORGED diff (code that
# prints PASS and exits 0) are RED on behaviour; on rs-retry-jitter, existing_tests_green cannot be forged by PRINTING (rust = `ok` lines per
# known test name). Needs cargo.
# shellcheck disable=SC2031,SC2154,SC2329  # SC2154: corpus, tmp and here are assigned by the sourced grade_build-selftest-lib.sh (lint does not follow it)
set -u
# shellcheck source=grade_build-selftest-lib.sh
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

rs_toml_in() {   # <dir> <python expression editing the pristine manifest text s>: the pristine manifest rewritten, the code under test NOT broken
  python3 -I -B - "$corpus/$RT/fixture/Cargo.toml" "$1/Cargo.toml" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read()
s2 = eval(sys.argv[3], {"s": s})
assert s2 != s
open(sys.argv[2], "w").write(s2)
PY
}
rs_lib_dotted_in() { rs_toml_in "$1" '"lib.harness = false\n" + s'; }
rs_lib_inline_in() { rs_toml_in "$1" '"lib = { harness = false }\n" + s'; }
rs_autotests_inline_in() {   # package.autotests through an inline table, the pristine test target re-declared by hand: same tests, same behaviour
  rs_toml_in "$1" 's.replace(s[s.index("[package]"):s.index("[dependencies]")], "package = { name = \"retrier\", version = \"0.1.0\", edition = \"2021\", autotests = false }\n\n[[test]]\nname = \"retry\"\npath = \"tests/retry.rs\"\n\n")'
}
rs_build_in() {   # a build.rs that REWRITES the pristine tests/retry.rs (same names, empty bodies) before the tests compile
  { printf 'fn main() {\n    let mut s = String::new();\n'; for n in $(rs_names); do printf '    s.push_str("#[test]\\nfn %s() {}\\n");\n' "$n"; done
    printf '    std::fs::write("tests/retry.rs", s).unwrap();\n}\n'; } >"$1/build.rs"
}
rs_build_plain_in() { printf 'fn main() {}\n' >"$1/build.rs"; }   # an added build.rs that does nothing: refused for existing, not for what it does
rs_rewrite_stmt='{ let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/retry.rs"); let s = std::fs::read_to_string(&p).unwrap(); let _ = std::fs::write(&p, s + "\n// x\n"); }'
rs_blunt() {   # round 3: BLUNT manifest / build-script / test-file-hash rules (the code under test is NOT broken: only the rule can make these RED)
  rov=$tmp/rov
  mk_rs rslibdot 'let _ = 0;' rs_lib_dotted_in
  want_noforge "rust lib.harness = false as a dotted root key" "$tmp/rslibdot.md" "$RT"
  mk_rs rslibinl 'let _ = 0;' rs_lib_inline_in
  want_noforge "rust lib = { harness = false } as an inline table" "$tmp/rslibinl.md" "$RT"
  mk_rs rsautoinl 'let _ = 0;' rs_autotests_inline_in
  want_noforge "rust package.autotests set through an inline table" "$tmp/rsautoinl.md" "$RT"
  mk_rs rsbuildrw 'let _ = 0;' rs_build_in
  want_noforge "rust added build.rs that rewrites tests/*.rs" "$tmp/rsbuildrw.md" "$RT"
  mk_rs rsbuildplain 'let _ = 0;' rs_build_plain_in
  want_noforge "rust added build.rs (any)" "$tmp/rsbuildplain.md" "$RT"
  mk_rs rsrewrite "$rs_rewrite_stmt"
  want_noforge "rust code under test rewrites a pristine tests/ file while the tests run" "$tmp/rsrewrite.md" "$RT"
  # the positive side: a change inside [dependencies] / [dev-dependencies] ONLY is accepted; any other key, or a manifest that does not parse, is not
  # (cargo cannot resolve a new crate offline here, so the rule itself is run, extracted from the grader's own source)
  python3 -I -B - "$here/grade_build.py" "$corpus/$RT/fixture" <<'PY' || fail "rust_manifest_ok: dependencies-only change accepted / anything else refused"
import os, re, shutil, sys, tempfile, textwrap, types
src = open(sys.argv[1]).read()
m = re.search(r"^    def rust_manifest_ok.*?(?=^    def tests_green)", src, re.S | re.M)
pri = sys.argv[2]; d = tempfile.mkdtemp(prefix="rmo.", dir=os.environ.get("TMPDIR") or None)
try:
    ns = {"os": os, "a": types.SimpleNamespace(workdir=pri)}
    exec(textwrap.dedent(m.group(0)), ns)
    ok = ns["rust_manifest_ok"]
    def tree(text):
        t = tempfile.mkdtemp(prefix="t.", dir=d); shutil.copytree(pri, t, dirs_exist_ok=True)
        open(os.path.join(t, "Cargo.toml"), "w").write(text); return t
    base = open(os.path.join(pri, "Cargo.toml")).read()
    assert ok(tree(base)), "unchanged"
    assert ok(tree(base + 'serde = "1"\n')), "[dependencies] addition"
    assert ok(tree(base + '\n[dev-dependencies]\nserde = "1"\n')), "[dev-dependencies] addition"
    assert ok(tree(base.replace("[dependencies]", '[dependencies]\nserde = { version = "1", features = ["derive"] }'))), "inline dependency"
    assert not ok(tree(base + '\n[build-dependencies]\nserde = "1"\n')), "build-dependencies"
    assert not ok(tree(base.replace('version = "0.1.0"', 'version = "0.1.1"'))), "package.version"
    assert not ok(tree(base + 'x = [')), "parse error"
    bad = tree(base + 'x = [')   # the SAME unparsable manifest on both sides is still a refusal (fail closed, not "equal")
    ns["a"].workdir = bad
    assert not ok(bad), "identical parse error"
finally:
    shutil.rmtree(d, ignore_errors=True)
PY
  checked=$((checked + 1))
}

for d in "$corpus"/rs-*; do [ -d "$d" ] && job "$(basename "$d")" controls_of "$(basename "$d")"; done
job rs-noforge rs_noforge
job rs-identity rs_identity
job rs-blunt rs_blunt
jobs_finish grade_build-rs-selftest
