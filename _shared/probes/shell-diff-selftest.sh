#!/usr/bin/env bash
# shell-diff-selftest.sh -- CI/local wrapper around _shared/hooks/tests/shell-diff.py (p403).
#
# shell-diff.py runs every corpus command under REAL bash, dash and zsh in a sandbox of recording stubs and compares what ran with
# the destructive guard's verdict. It never ran in CI because it needed macOS `sandbox-exec`; it now also has a Linux backend
# (bubblewrap, else `unshare -rn` + a read-only root). This wrapper is the suite the CI shards pick up (`*-selftest.sh`).
#
# FAILS (never skips) when: a required shell (bash, dash, zsh) is missing, the host has no usable sandbox, the sandbox proof is RED,
# or the guard ALLOWED a command a shell ran destructively that is not in shell-diff-known-bypass.tsv.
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

# 3. the sandbox proof, and a proof it can fail: with the sandbox switched off the same selftest must go RED
if out="$(py --selftest --scratch "$work" 2>&1)"; then ok; else fail "sandbox proof RED or refused: $(tail -n 6 <<<"$out" | tr '\n' ' ')"; fi
if [[ "$(uname -s)" == Darwin ]] || command -v bwrap >/dev/null 2>&1 || command -v unshare >/dev/null 2>&1; then
  if py --selftest --no-sandbox --scratch "$work" >"$work/nosb.log" 2>&1; then fail "--no-sandbox selftest went GREEN: the sandbox proof cannot fail"; else
    grep -q 'selftest RED' "$work/nosb.log" && ok || fail "--no-sandbox selftest did not report RED: $(tail -n 3 "$work/nosb.log" | tr '\n' ' ')"; fi
fi

# 4. the `cases` corpus against THIS repo's guard: no bypass outside the known list
if out="$(py --corpus cases --guard "$guard" --out "$work/out" --scratch "$work" 2>&1)"; then ok; else fail "cases corpus did not run: $(tail -n 6 <<<"$out" | tr '\n' ' ')"; fi
if [[ -f "$work/out/bypass-cases.tsv" ]]; then
  ok
  seen="$(grep -v '^#' "$work/out/bypass-cases.tsv" | awk -F'\t' '{sub(/^[^:]*:/, "", $1); print $1 "\t" $2}' | sort -u)"
  want="$(grep -v '^#' "$known" | grep . | sort -u)"
  new="$(comm -23 <(printf '%s\n' "$seen" | grep .) <(printf '%s\n' "$want") || true)"
  gone="$(comm -13 <(printf '%s\n' "$seen" | grep .) <(printf '%s\n' "$want") || true)"
  [[ -z "$new" ]] && ok || fail "the guard ALLOWED a command a real shell ran destructively (new bypass): $(tr '\t\n' ' /' <<<"$new")"
  [[ -z "$gone" ]] || echo "shell-diff-selftest: note -- known bypass no longer reproduces (delete from shell-diff-known-bypass.tsv): $(tr '\t\n' ' /' <<<"$gone")"
else fail "the cases corpus wrote no bypass file"; fi

if [[ "$failures" -ne 0 ]]; then echo "shell-diff-selftest: FAIL -- ${failures} assertion(s) failed" >&2; exit 1; fi
echo "shell-diff-selftest: PASS -- ${CASES} case(s): 3 shells present, argv unit test, sandbox proof, proof can fail, cases corpus vs known bypasses"
