#!/usr/bin/env bash
# verify-standard-rust-selftest.sh -- the verifier of verify-standard.sh's RUST adapter (lang_run_rust).
#
# WHY. The probe used to refuse every non-Go repo. The adapter maps each language-bound row to the tools the Rust service template pins
# (prod-new/modules/service-rust/Makefile: cargo build/test, clippy -D warnings, fmt --check, cargo-deny). A row with no sound Rust
# equivalent prints NA with a reason. This suite proves, on a fixture crate: (1) a compliant crate passes every row the adapter owns and the
# verdict is PARTIAL, never COMPLETE; (2) a planted violation per offline-checkable row turns THAT row FAIL and the exit 1; (3) per row, a
# mutation of the probe that neuters the row's check lets the violation through, so the case in (2) bites; (4) the Go path is untouched
# (a language with no adapter is still refused, a Go repo is not routed to the adapter).
# cargo-deny needs the advisory database (network), so its row is driven through a stub `cargo-deny` on PATH: that pins the adapter's WIRING
# (a non-zero audit reddens the row, a missing deny.toml or a missing tool reddens it), not the audit's own verdicts.
#
# provenance: candidate
# ttl: 2027-03-31
# pinning: false
#
# cargo is a hard requirement in CI: with CI=true (or RUST_SELFTEST_REQUIRE_CARGO=1) a host without cargo, clippy or rustfmt FAILS.
# Anywhere else it prints "SKIP: cargo not installed" and exits 0, which is never a pass of the adapter and never counted as one.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="$here/verify-standard.sh"
need=0; [[ "${CI:-}" == true || -n "${RUST_SELFTEST_REQUIRE_CARGO:-}" ]] && need=1
miss=""
command -v cargo >/dev/null 2>&1 || miss=" cargo"
if [[ -z "$miss" ]]; then
  cargo clippy --version >/dev/null 2>&1 || miss="$miss clippy"
  cargo fmt --version >/dev/null 2>&1 || miss="$miss rustfmt"
fi
if [[ -n "$miss" ]]; then
  if (( need )); then echo "FAIL: required rust tooling missing:$miss (CI must have cargo, clippy and rustfmt)"; exit 1; fi
  echo "SKIP: cargo not installed (missing:$miss); the rust adapter was NOT exercised -- this is not a pass"
  exit 0
fi

BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
W="$(mktemp -d "$BASE/vs-rust-selftest.XXXXXX")"
trap 'rm -rf "${W:?}"' EXIT
export CARGO_TARGET_DIR="$W/target"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$W/bin"
printf '#!/bin/sh\nexit 0\n' >"$W/bin/cargo-deny"; chmod +x "$W/bin/cargo-deny"
printf '#!/bin/sh\necho "error: advisory RUSTSEC-0000-0000 found" >&2\nexit 1\n' >"$W/deny-bad"; chmod +x "$W/deny-bad"

pass=0; failed=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1"; }

# the compliant fixture: a one-crate cargo project, committed, with a lockfile, a deny policy, fmt- and clippy-clean code
FIX="$W/fixture"; mkdir "$FIX"
( cd "$FIX" && git init -q && cargo init -q --lib --name fx >/dev/null 2>&1
  printf '[package]\nname = "fx"\nversion = "0.1.0"\nedition = "2021"\n' >Cargo.toml
  printf 'pub fn add(a: u32, b: u32) -> u32 {\n    a + b\n}\n\n#[cfg(test)]\nmod tests {\n    use super::*;\n\n    #[test]\n    fn adds() {\n        assert_eq!(add(1, 2), 3);\n    }\n}\n' >src/lib.rs
  cargo generate-lockfile -q >/dev/null 2>&1
  printf '# deny policy\n' >deny.toml
  printf 'target/\n' >.gitignore
  git add -A && git commit -qm fixture ) || { echo "FAIL: could not build the fixture"; exit 1; }

U="$W/u"
fresh() { rm -rf "${U:?}"; cp -R "$FIX" "$U"; }
# run <probe> <path-prefix> [args] -> OUT, RC
run() { local pr="$1" pp="$2"; shift 2; OUT=$(cd "$W" && PATH="$pp:$PATH" bash "$pr" "$@" "$U" 2>&1); RC=$?; }
rowverdict() { printf '%s\n' "$OUT" | awk -v d="$1" '$1 == d { print $2; exit }'; }
commit_u() { ( cd "$U" && git add -A && git commit -qm change ); }

# --- (1) compliant fixture -------------------------------------------------------------------------------------------------
fresh; run "$probe" "$W/bin"
[[ $RC -eq 0 ]] && ok || bad "compliant fixture: exit $RC, want 0: $(tail -n 5 <<<"$OUT" | tr '\n' ' ')"
for r in dependency-lockfile build tests lint format vuln-scan; do
  [[ "$(rowverdict $r)" == PASS ]] && ok || bad "compliant fixture: row $r is '$(rowverdict $r)', want PASS"
done
grep -q 'VERDICT: PARTIAL (rust adapter)' <<<"$OUT" && ok || bad "compliant fixture: verdict is not PARTIAL"
grep -q 'VERDICT: COMPLETE' <<<"$OUT" && bad "compliant fixture: a non-Go run printed COMPLETE" || ok
for r in race coverage coverage-ratchet fuzz property-tests benchmarks language-agnostic-rows; do
  [[ "$(rowverdict $r)" == NA ]] && ok || bad "compliant fixture: row $r is '$(rowverdict $r)', want an explicit NA"
done
[[ -n "$(printf '%s\n' "$OUT" | awk '$1 == "coverage" { $1 = $2 = ""; print }' | tr -d ' ')" ]] && ok || bad "an NA row carries no reason"

# --- (2) planted violations, one per row; (3) the probe mutated so the row's check is inert ------------------------------------
# violate <row> <label> <function body applying the violation to $U> ; mutate <old> <new> (a probe copy with the check neutered)
mutant() { # mutant <old> <new> -> $W/mut.sh, fails the case when the edit did not apply
  python3 -I - "$probe" "$W/mut.sh" "$1" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
}
case_row() { # case_row <row> <stub-path> <old> <new>   ($U already holds the violation)
  local row="$1" pp="$2" old="$3" new="$4"
  run "$probe" "$pp"
  if [[ "$(rowverdict "$row")" == FAIL && $RC -eq 1 ]]; then ok; else bad "violation for $row: row is '$(rowverdict "$row")' exit $RC, want FAIL / 1"; fi
  if mutant "$old" "$new"; then
    run "$W/mut.sh" "$pp"
    [[ "$(rowverdict "$row")" != FAIL ]] && ok || bad "mutation of $row: the violation still reddens the row (the neutered check is not the one that bites)"
  else bad "mutation of $row did not apply (the probe text changed: update this case)"; fi
}

fresh; printf 'pub fn add(a: u32, b: u32) -> u32 {\n    a + b + "x"\n}\n' >"$U/src/lib.rs"; commit_u
case_row build "$W/bin" 'lang_try b cargo build --workspace --locked --all-targets' 'b_rc=0; b_ev=mutated'

fresh; sed -i.bak 's/assert_eq!(add(1, 2), 3)/assert_eq!(add(1, 2), 4)/' "$U/src/lib.rs"; rm -f "$U/src/lib.rs.bak"; commit_u
case_row tests "$W/bin" 'lang_try t cargo test --workspace --locked' 't_rc=0; t_ev=mutated'

fresh; printf 'pub fn add(a: u32, b: u32) -> u32 {\n    return a + b;\n}\n' >"$U/src/lib.rs"; commit_u
case_row lint "$W/bin" 'lang_try l cargo clippy --workspace --locked --all-targets -- -D warnings' 'l_rc=0; l_ev=mutated'

fresh; printf 'pub fn add(a:u32,b:u32)->u32{a+b}\n' >"$U/src/lib.rs"; commit_u
case_row format "$W/bin" 'lang_try f cargo fmt --all --check' 'f_rc=0; f_ev=mutated'

fresh; ( cd "$U" && git rm -q --cached Cargo.lock && git commit -qm untrack ) >/dev/null 2>&1
case_row dependency-lockfile "$W/bin" 'if [[ -f Cargo.lock ]] && git ls-files --error-unmatch Cargo.lock >/dev/null 2>&1; then' 'if true; then'

fresh # the stub dir below makes cargo-deny exit non-zero
mkdir -p "$W/bad"; cp "$W/deny-bad" "$W/bad/cargo-deny"
case_row vuln-scan "$W/bad" 'lang_try v cargo deny --locked check' 'v_rc=0; v_ev=mutated'

fresh; rm -f "$U/deny.toml"; commit_u
case_row vuln-scan "$W/bin" 'if [[ ! -f deny.toml ]]; then' 'if false; then'

fresh; printf 'pub fn zero() -> u8 {\n    unsafe { std::mem::zeroed() }\n}\n' >>"$U/src/lib.rs"; commit_u
case_row race "$W/bin" 'if [[ -n "$unsafe_hits" ]]; then' 'if false; then'

fresh; mkdir "$U/fuzz"; printf '[package]\nname = "fx-fuzz"\nversion = "0.0.0"\nedition = "2021"\n' >"$U/fuzz/Cargo.toml"; commit_u
case_row fuzz "$W/bin" 'if [[ -f fuzz/Cargo.toml ]]; then' 'if false; then'

# --- (4) the Go path and the dispatch point -------------------------------------------------------------------------------------
fresh; run "$probe" "$W/bin" --group suite
[[ $RC -eq 2 ]] && grep -q 'Go-only' <<<"$OUT" && ok || bad "--group on a rust repo: exit $RC, want 2 with the Go-only message"
fresh # an unrecognised language is still refused, with the unchanged message
OUT=$(cd "$W" && PROD_LANG=cpp bash "$probe" "$U" 2>&1); RC=$?
[[ $RC -eq 2 ]] && grep -q "this probe implements the GO toolchain only; detected 'cpp'" <<<"$OUT" && ok || bad "PROD_LANG=cpp: exit $RC, want the unchanged refusal (2)"
fresh; rm -f "$U/Cargo.toml"
OUT=$(cd "$W" && PROD_LANG=rust bash "$probe" "$U" 2>&1); RC=$?
[[ $RC -eq 2 ]] && grep -q 'no Cargo.toml' <<<"$OUT" && ok || bad "PROD_LANG=rust without Cargo.toml: exit $RC, want 2"

echo "verify-standard-rust-selftest: $pass ok, $failed failed"
[[ $failed -eq 0 ]]
