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

# sha_mismatch KNOWN SHA: prints the ids (id/shell) of rows whose recorded guard sha256 (column 3) differs from SHA; empty = every row was recorded against SHA.
# The rows are a ratchet recorded against ONE guard: a changed guard must re-record them, a mismatch is a FAILURE (not a note).
sha_mismatch() { grep -v '^#' "$1" | grep . | awk -F'\t' -v g="$2" '$3 != g {printf "%s/%s ", $1, $2}'; }
printf 'X1\tbash\tAAA\treason\nX2\tzsh\tBBB\treason\n' > "$work/sha.tsv"
[[ "$(sha_mismatch "$work/sha.tsv" AAA)" == "X2/zsh " ]] && ok || fail "sha selftest: a row recorded against another guard is not reported"
[[ -z "$(sha_mismatch "$work/sha.tsv" AAA | grep -v X2)" && -n "$(sha_mismatch "$work/sha.tsv" CCC)" ]] && ok || fail "sha selftest: a mismatch on every row is not reported"
printf 'X1\tbash\tAAA\treason\n' > "$work/sha.tsv"
[[ -z "$(sha_mismatch "$work/sha.tsv" AAA)" ]] && ok || fail "sha selftest: a matching row is reported"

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
  stale_sha="$(sha_mismatch "$known" "$guard_sha")"
  [[ -z "$stale_sha" ]] && ok || fail "the guard is not the one the known-bypass rows were recorded against (current sha256 $guard_sha; rows: $stale_sha): the ratchet rows must be RE-RECORDED against this guard (re-run the cases corpus, update column 3 of shell-diff-known-bypass.tsv, delete rows that no longer bypass)"
else fail "the cases corpus wrote no bypass file"; fi

# MUTATION CASES: the ratchet and sha_mismatch functions above are the gate's key rules. Each mutant is a COPY of one function's source
# (cut from this file), planted with ONE change, in its own root ($work/m-<name>); the anchor must hit exactly once, the mutant must differ
# from the original, and the copy must PARSE (bash -n): a mutant that does not parse is a FAIL, never RED. The real function and the mutant
# are driven on the same input; the mutant must print EXACTLY <mut-want> and the real one EXACTLY <real-want>.
# mutant <name> <function> <anchor> <replacement> <real-want> <mut-want> <args...>
mutant() {
  local name="$1" fn="$2" old="$3" new="$4" rwant="$5" mwant="$6" md="$work/m-$1" r m; shift 6
  mkdir -p "$md"
  awk -v f="$fn" '$0 ~ "^"f"\\(\\) \\{" {p=1; one=($0 ~ /}$/)} p {print} p && (one || /^}/) {exit}' "${BASH_SOURCE[0]}" > "$md/real.sh"
  if ! OLD="$old" NEW="$new" SRC="$md/real.sh" OUT="$md/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1 or os.environ["NEW"]==o: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))'; then
    fail "mutation $name: anchor not found exactly once (or the mutant equals the original)"; return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/real.sh" || ! bash -n "$md/mut.sh"; then fail "mutation $name: a copy does not parse"; return 0; fi
  r="$(bash -c '. "$0"; '"$fn"' "$@"' "$md/real.sh" "$@" 2>&1)"
  m="$(bash -c '. "$0"; '"$fn"' "$@"' "$md/mut.sh" "$@" 2>&1)"
  local red=0
  if [[ "$r" == "$rwant" && "$m" == "$mwant" ]]; then red=1; fi
  if (( red )); then ok; echo "MUTATION-RED: $name"
  else fail "mutation $name not RED: real='$r' want '$rwant'; mutant='$m' want '$mwant'"; fi
}
# 1. the STALE half of the ratchet dropped -> a known-bypass row the guard fixed is no longer reported (the list stops being a ratchet)
lt="<" # `<` kept out of the source text so the mutation strings below carry no literal process substitution (tmp-hygiene)
mutant stale-half-dropped ratchet "comm -13 ${lt}(printf '%s\n' \"\$1\" | grep . | sort -u) ${lt}(printf '%s\n' \"\$2\" | grep . | sort -u) | sed 's/^/STALE /' | tr '\t' ' '" "true" \
  "STALE X2 zsh" "" "$(printf 'X1\tbash\n')" "$(printf 'X1\tbash\nX2\tzsh\n')"
# 2. the NEW half compares the intersection instead of the difference -> a new bypass is hidden and a clean row is called new
mutant new-half-inverted ratchet "comm -23" "comm -12" \
  "NEW X9 dash" "NEW X1 bash" "$(printf 'X1\tbash\nX9\tdash\n')" "$(printf 'X1\tbash\n')"
# 3. the sha comparison inverted -> rows recorded against THIS guard are reported stale and another guard's are accepted
printf 'X1\tbash\tAAA\treason\nX2\tzsh\tBBB\treason\n' > "$work/m-sha.tsv"
mutant sha-compare-inverted sha_mismatch '$3 != g' '$3 == g' \
  "X2/zsh " "X1/bash " "$work/m-sha.tsv" AAA

if [[ "$failures" -ne 0 ]]; then echo "shell-diff-cases-selftest: FAIL -- ${failures} assertion(s) failed" >&2; exit 1; fi
echo "shell-diff-cases-selftest: PASS -- ${CASES} case(s): 3 shells present, ratchet selftest, cases corpus vs known bypasses"
