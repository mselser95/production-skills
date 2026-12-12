#!/usr/bin/env bash
# verify-attestation-selftest.sh -- prove scripts/verify-attestation.sh can FAIL:
# drives the real script with a FAKE verifier (pass / fail / missing attestation
# / silent pass) and bad usage, both directions. Hermetic: no network, no gh.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="${VERIFY_ATTESTATION_GATE:-$here/verify-attestation.sh}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fails=0
printf 'bin' > "$tmp/art"; : > "$tmp/empty"
mkfake() { # name, exit code, stdout/err text
  printf '#!/usr/bin/env bash\necho "$*" >> "%s/%s.args"\n[ -n "%s" ] && echo "%s"\nexit %s\n' "$tmp" "$1" "$3" "$3" "$2" > "$tmp/$1"
  chmod +x "$tmp/$1"
}
mkfake v-pass 0 "Verification succeeded!"
mkfake v-fail 1 "verification failed: signature mismatch"
mkfake v-missing 1 "no attestations found for subject"
mkfake v-silent 0 ""

# case <name> <want-rc> <want-stderr-substring|-> <env verifier> args...
case_() {
  local name=$1 want=$2 sub=$3 ver=$4; shift 4
  local rc=0 err="$tmp/$name.err"
  ATTEST_VERIFIER="$ver" bash "$gate" "$@" >"$tmp/$name.out" 2>"$err" || rc=$?
  if [[ "$rc" -ne "$want" ]]; then
    printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1)); return
  fi
  if [[ "$sub" != - ]] && ! grep -qi -- "$sub" "$err"; then
    printf 'FAIL  %s: stderr lacks "%s"\n' "$name" "$sub" >&2; fails=$((fails+1)); return
  fi
  printf 'ok    %s\n' "$name"
}
case_ pass            0 -               "$tmp/v-pass"    "$tmp/art" --repo o/r
case_ fail            1 "FAILED"        "$tmp/v-fail"    "$tmp/art" --repo o/r
case_ missing         1 "NO attestation" "$tmp/v-missing" "$tmp/art" --repo o/r
case_ silent-pass     1 "empty verdict" "$tmp/v-silent"  "$tmp/art" --repo o/r
case_ artifact-absent 1 "missing or empty" "$tmp/v-pass"  "$tmp/nope" --repo o/r
case_ artifact-empty  1 "missing or empty" "$tmp/v-pass"  "$tmp/empty" --repo o/r
case_ no-repo         2 -               "$tmp/v-pass"    "$tmp/art"
case_ bad-repo        2 "OWNER/REPO"    "$tmp/v-pass"    "$tmp/art" --repo "o r"
case_ no-verifier     2 "not found"     "$tmp/nonexistent" "$tmp/art" --repo o/r
case_ signer-passes   0 -               "$tmp/v-pass"    "$tmp/art" --repo o/r --signer-workflow o/r/.github/workflows/pr.yaml
# the verifier must receive the repo binding and the signer pin
grep -q -- '--repo o/r' "$tmp/v-pass.args" || { echo "FAIL  repo-forwarded: verifier never saw --repo" >&2; fails=$((fails+1)); }
grep -q -- '--signer-workflow o/r/.github/workflows/pr.yaml' "$tmp/v-pass.args" || { echo "FAIL  signer-forwarded" >&2; fails=$((fails+1)); }
[[ "$fails" -eq 0 ]] || { printf 'verify-attestation-selftest: %s FAIL\n' "$fails" >&2; exit 1; }
echo "verify-attestation-selftest: all cases ok"
