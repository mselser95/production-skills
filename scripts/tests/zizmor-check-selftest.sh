#!/usr/bin/env bash
# zizmor-check-selftest.sh -- scripts/zizmor-check.sh (real zizmor, pinned) is GREEN on a clean workflow and on the repo's tree, RED on a
# planted template injection (`${{ github.event.issue.title }}` in a run:) and on a planted pull_request_target checkout, GREEN again
# once the baseline accepts the planted finding, and RED when it analysed nothing.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); chk="$here/../zizmor-check.sh"
S="$(mktemp -d "${TMPDIR:-/tmp}/zizck.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
t() { # name want_rc args...
  local name=$1 want=$2; shift 2
  bash "$chk" "$@" >"$S/o" 2>&1; local rc=$?
  if { [[ $want == 0 && $rc -eq 0 ]] || [[ $want == 1 && $rc -eq 1 ]]; }; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $name (rc=$rc, want $want)"; cat "$S/o"; fi
}
printf '# empty\n' >"$S/empty.tsv"
for d in clean inj prt none; do mkdir -p "$S/$d/.github/workflows"; done
cat >"$S/clean/.github/workflows/w.yaml" <<'Y'
name: clean
on: pull_request
permissions: {}
jobs:
  j:
    name: j
    runs-on: ubuntu-latest
    steps:
      - run: echo hello
Y
cat >"$S/inj/.github/workflows/w.yaml" <<'Y'
name: inj
on: issues
permissions: {}
jobs:
  j:
    name: j
    runs-on: ubuntu-latest
    steps:
      - run: echo "${{ github.event.issue.title }}"
Y
cat >"$S/prt/.github/workflows/w.yaml" <<'Y'
name: prt
on: pull_request_target
permissions: {}
jobs:
  j:
    name: j
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262
        with:
          ref: ${{ github.event.pull_request.head.sha }}
Y
t clean-green 0 --baseline "$S/empty.tsv" "$S/clean"
t injection-red 1 --baseline "$S/empty.tsv" "$S/inj"
t pull-request-target-red 1 --baseline "$S/empty.tsv" "$S/prt"
bash "$chk" --baseline "$S/acc.tsv" --update "$S/inj" >/dev/null 2>&1
t baselined-injection-green 0 --baseline "$S/acc.tsv" "$S/inj"
t nothing-analysed-red 1 --baseline "$S/empty.tsv" "$S/none"
t real-tree-green 0
# CI forces colour (GITHUB_ACTIONS); the analysed-file count must not depend on it (master red fdef8f94: ANSI codes hid "audit: zizmor:")
CLICOLOR_FORCE=1 GITHUB_ACTIONS=true t forced-colour-green 0 --baseline "$S/empty.tsv" "$S/clean"
# --online (p337) needs a token: without one it is exit 2, never a silent offline run (the online audits are what it exists for); the
# network audits themselves are proven by hand with a read-only token (notes/cycles/2026-12-16-zizmor-audit.md), CI has no token here.
env -u GH_TOKEN -u GITHUB_TOKEN bash "$chk" --online --baseline "$S/empty.tsv" "$S/clean" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 2 ]] && grep -q "needs GH_TOKEN" "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL online-without-token-exit-2 (rc=$rc)"; cat "$S/o"; fi
env -u GH_TOKEN -u GITHUB_TOKEN bash "$chk" --online --update --baseline "$S/empty.tsv" "$S/clean" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 2 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL online-update-without-token-exit-2 (rc=$rc)"; cat "$S/o"; fi
env -u GH_TOKEN -u GITHUB_TOKEN bash "$chk" --baseline "$S/empty.tsv" "$S/clean" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 0 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL offline-needs-no-token (rc=$rc)"; cat "$S/o"; fi
echo "zizmor-check-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
