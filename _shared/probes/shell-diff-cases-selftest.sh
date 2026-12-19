#!/usr/bin/env bash
# shell-diff-cases-selftest.sh -- the corpus half of shell-diff-selftest.sh (split for the 2-minute rule) around _shared/hooks/tests/shell-diff.py (p403).
#
# shell-diff.py runs every corpus command under REAL bash, dash and zsh in a sandbox of recording stubs and compares what ran with
# the destructive guard's verdict. It never ran in CI because it needed macOS `sandbox-exec`; it now also has a Linux backend
# (bubblewrap, else `unshare -rn` + a read-only root). This wrapper is the suite the CI shards pick up (`*-selftest.sh`).
#
# FAILS (never skips) when: a required shell (bash, dash, zsh) is missing, the host has no usable sandbox, the sandbox proof is RED,
# or the guard ALLOWED a command a shell ran destructively that is not in shell-diff-known-bypass.tsv, or a row of that list no longer
# bypasses (stale: the list is a ratchet).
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
fail() { echo "shell-diff-cases-selftest: FAIL -- $*" >&2; failures=$((failures + 1)); }
ok() { CASES=$((CASES + 1)); }
[[ -f "$sd" && -f "$guard" && -f "$known" ]] || { echo "shell-diff-cases-selftest: FAIL -- shell-diff.py, the guard or the known-bypass list is missing" >&2; exit 1; }

for sh in bash dash zsh; do
  if command -v "$sh" >/dev/null 2>&1 || [[ -x "/bin/$sh" || -x "/opt/homebrew/bin/$sh" ]]; then ok
  else fail "required shell '$sh' is missing (CI: sudo apt-get install -y zsh dash bubblewrap) -- the differential needs all three"; fi
done
(( failures == 0 )) || exit 1

work="$(mktemp -d "${TMPDIR:-/tmp}/shell-diff-selftest.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
py() { python3 -I -B "$sd" "$@"; }

# 4. the ratchet over the known-bypass list. ratchet SEEN KNOWN: SEEN = "id<TAB>shell" lines the corpus bypassed, KNOWN = the list's rows.
# Prints "NEW <id shell>" for a bypass not listed (a regression) and "STALE <id shell>" for a listed row that no longer bypasses (the
# guard fixed it: the row must be deleted, an allowlist is not a hiding place). Both are failures.
ratchet() {
  comm -23 <(printf '%s\n' "$1" | grep . | sort -u) <(printf '%s\n' "$2" | grep . | sort -u) | sed 's/^/NEW /' | tr '\t' ' '
  comm -13 <(printf '%s\n' "$1" | grep . | sort -u) <(printf '%s\n' "$2" | grep . | sort -u) | sed 's/^/STALE /' | tr '\t' ' '
}
t="$(printf 'X1\tbash\n'; printf 'X2\tzsh\n')"
r="$(ratchet "$(printf 'X1\tbash\nX9\tdash\n')" "$t")"
[[ "$r" == *"NEW X9 dash"* ]] && ok || fail "ratchet selftest: an unlisted bypass is not reported NEW (got: $r)"
[[ "$r" == *"STALE X2 zsh"* ]] && ok || fail "ratchet selftest: a listed row that no longer bypasses is not reported STALE (got: $r)"
[[ -z "$(ratchet "$(printf 'X1\tbash\n')" "$(printf 'X1\tbash\n')")" ]] && ok || fail "ratchet selftest: an exact match is not clean"

# 5. the `cases` corpus against THIS repo's guard, judged by the ratchet
guard_sha="$(shasum -a 256 "$guard" 2>/dev/null | cut -d' ' -f1)"; [[ -n "$guard_sha" ]] || guard_sha="$(sha256sum "$guard" | cut -d' ' -f1)"
if out="$(py --corpus cases --guard "$guard" --out "$work/out" --scratch "$work" 2>&1)"; then ok; else fail "cases corpus did not run: $(tail -n 6 <<<"$out" | tr '\n' ' ')"; fi
if [[ -f "$work/out/bypass-cases.tsv" ]]; then
  ok
  seen="$(grep -v '^#' "$work/out/bypass-cases.tsv" | awk -F'\t' '{sub(/^[^:]*:/, "", $1); print $1 "\t" $2}' | sort -u)"
  want="$(grep -v '^#' "$known" | grep . | awk -F'\t' '{print $1 "\t" $2}' | sort -u)"
  r="$(ratchet "$seen" "$want")"
  grep -q '^NEW ' <<<"$r" && fail "the guard ALLOWED a command a real shell ran destructively (new bypass): $(grep '^NEW ' <<<"$r" | tr '\n' ';')"
  grep -q '^STALE ' <<<"$r" && fail "stale known-bypass row(s), the guard no longer allows them: delete from shell-diff-known-bypass.tsv: $(grep '^STALE ' <<<"$r" | tr '\n' ';')"
  ok
  if grep -v '^#' "$known" | grep . | awk -F'\t' -v g="$guard_sha" '$3 != g {bad=1} END{exit !bad}'; then
    echo "shell-diff-cases-selftest: note -- the guard is not the one the known-bypass rows were recorded against (sha256 $guard_sha); the ratchet still applies"
  fi
else fail "the cases corpus wrote no bypass file"; fi

if [[ "$failures" -ne 0 ]]; then echo "shell-diff-cases-selftest: FAIL -- ${failures} assertion(s) failed" >&2; exit 1; fi
echo "shell-diff-cases-selftest: PASS -- ${CASES} case(s): 3 shells present, ratchet selftest, cases corpus vs known bypasses"
