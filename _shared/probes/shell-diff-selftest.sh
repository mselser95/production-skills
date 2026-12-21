#!/usr/bin/env bash
# shell-diff-selftest.sh -- CI/local wrapper around _shared/hooks/tests/shell-diff.py (p403).
#
# shell-diff.py runs every corpus command under REAL bash, dash and zsh in a sandbox of recording stubs and compares what ran with
# the destructive guard's verdict. It never ran in CI because it needed macOS `sandbox-exec`; it now also has a Linux backend
# (bubblewrap, else `unshare -rn` + a read-only root). This wrapper is the suite the CI shards pick up (`*-selftest.sh`).
#
# FAILS (never skips) when: a required shell (bash, dash, zsh) is missing, the host has no usable sandbox, or the sandbox proof is RED.
# The corpus half (cases vs the guard, with the known-bypass ratchet) is shell-diff-cases-selftest.sh.
#
# CI packages (ubuntu-latest): bash and zsh are NOT guaranteed there. `sudo apt-get install -y zsh dash bubblewrap`
# (dash is /bin/sh on Ubuntu; bubblewrap needs unprivileged user namespaces: on ubuntu-24.04
# `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
sd="$root/_shared/hooks/tests/shell-diff.py"
guard="$root/_shared/hooks/destructive-guard.py"
known="$root/_shared/hooks/tests/shell-diff-known-bypass.tsv"
failures=0; CASES=0
fail() { echo "shell-diff-selftest: FAIL -- $*" >&2; failures=$((failures + 1)); }
ok() { CASES=$((CASES + 1)); }
[[ -f "$sd" && -f "$guard" && -f "$known" ]] || { echo "shell-diff-selftest: FAIL -- shell-diff.py, the guard or the known-bypass list is missing" >&2; exit 1; }

for sh in bash dash zsh; do
  if command -v "$sh" >/dev/null 2>&1 || [[ -x "/bin/$sh" || -x "/opt/homebrew/bin/$sh" ]]; then ok
  else fail "required shell '$sh' is missing (CI: sudo apt-get install -y zsh dash bubblewrap) -- the differential needs all three"; fi
done
(( failures == 0 )) || exit 1

work="$(mktemp -d "${TMPDIR:-/tmp}/shell-diff-selftest.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
py() { python3 -I -B "$sd" "$@"; }

# 1. the Linux argv construction (runs anywhere, needs no sandbox)
if out="$(py --argv-test 2>&1)"; then ok; else fail "argv unit test: $out"; fi

# 2. a host with no sandbox must FAIL here, with the reason (the harness itself exits 2 "refusing to run")
if [[ "$(uname -s)" != Darwin ]] && ! command -v bwrap >/dev/null 2>&1 && ! { command -v unshare >/dev/null 2>&1 && command -v mount >/dev/null 2>&1; }; then
  fail "no sandbox on this host: neither bwrap nor unshare+mount (CI: sudo apt-get install -y bubblewrap)"; exit 1
fi

# 3. the sandbox proof, and a proof it can fail: with the sandbox switched off the same selftest must go RED. The two are independent
# processes, so they run side by side; the RED run stops at its first failure per shell (--no-sandbox implies it), and the proof
# itself runs its three shells in parallel and each per-program property as one shell invocation (shell-diff.py selftest()).
mkdir -p "$work/g" "$work/r"
py --selftest --scratch "$work/g" >"$work/proof.log" 2>&1 & gpid=$!
if [[ "$(uname -s)" == Darwin ]] || command -v bwrap >/dev/null 2>&1 || command -v unshare >/dev/null 2>&1; then
  py --selftest --no-sandbox --scratch "$work/r" >"$work/nosb.log" 2>&1 & rpid=$!
else rpid=; fi
# the stubs' one-record-per-write property (p403): with the old shared-log stub (every record appended to ONE file, torn by concurrent
# long-argv stubs) the same proof must go RED on the concurrent-stubs row
mkdir -p "$work/s"
py --selftest --wrap-mutation shared-log --scratch "$work/s" >"$work/shared.log" 2>&1 & spid=$!
if wait "$gpid"; then ok; else fail "sandbox proof RED or refused: $(tail -n 6 "$work/proof.log" | tr '\n' ' ')"; fi
if [[ -n "$rpid" ]]; then
  if wait "$rpid"; then fail "--no-sandbox selftest went GREEN: the sandbox proof cannot fail"; else
    grep -q 'selftest RED' "$work/nosb.log" && ok || fail "--no-sandbox selftest did not report RED: $(tail -n 3 "$work/nosb.log" | tr '\n' ' ')"; fi
fi
if wait "$spid"; then fail "--wrap-mutation shared-log went GREEN: the concurrent-stubs row cannot fail"; else
  grep -q 'concurrent stubs' "$work/shared.log" && ok || fail "shared-log mutation was RED but not on the concurrent-stubs row: $(tail -n 3 "$work/shared.log" | tr '\n' ' ')"; fi

if [[ "$failures" -ne 0 ]]; then echo "shell-diff-selftest: FAIL -- ${failures} assertion(s) failed" >&2; exit 1; fi
echo "shell-diff-selftest: PASS -- ${CASES} case(s): 3 shells present, argv unit test, sandbox proof, proof can fail, concurrent stubs"
