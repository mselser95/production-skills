#!/usr/bin/env bash
# template-digest-selftest.sh — the verifier of scripts/template-digest.sh.
#
# The subject decides what VERSION every scaffolded repo pins to, and whether a
# change to the vended surface can land unannounced. Both are properties nobody
# downstream can check for themselves, so the cases below are the only place
# they are held to anything.
#
# Fixtures copy the subject into the fixture tree: it resolves its root with
# `cd "$(dirname "$BASH_SOURCE")/.."`, so a fixture built anywhere else would
# make every case measure the real repository instead.
set -uo pipefail

SUBJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/template-digest.sh"
[[ -r "$SUBJECT" ]] || { echo "selftest: cannot read $SUBJECT" >&2; exit 2; }

ok=0; failed=0
work="$(mktemp -d)" || exit 2
trap 'rm -rf "$work"' EXIT

# A minimal repo shaped like this one: a stamper declaring a VENDORED list, the
# files it names, and the subject.
fixture() { # name file1 file2 ... -> prints dir
  local d="$work/$1"; shift
  rm -rf "$d"; mkdir -p "$d/scripts" "$d/prod-new/template/scripts"
  cp "$SUBJECT" "$d/scripts/template-digest.sh"
  { echo 'VENDORED=('
    for f in "$@"; do echo "  $f"; done
    echo ')'
  } > "$d/prod-new/template/scripts/stamp-template-provenance.sh"
  for f in "$@"; do
    mkdir -p "$d/prod-new/template/$(dirname "$f")"
    printf '#!/usr/bin/env bash\necho %s\n' "$f" > "$d/prod-new/template/$f"
  done
  echo "$d"
}

check() { # name want-rc dir [needle] [args...]
  local name="$1" want="$2" dir="$3" needle="${4:-}"; shift 4 2>/dev/null || shift 3
  local out rc why=""
  out=$( cd "$dir" && bash scripts/template-digest.sh "$@" 2>&1 ); rc=$?
  (( rc == want )) || why="rc=$rc want=$want"
  if [[ -z "$why" && -n "$needle" ]] && ! grep -qF "$needle" <<<"$out"; then
    why="output did not mention '$needle'"
  fi
  if [[ -z "$why" ]]; then printf '  ok    %-58s\n' "$name"; ok=$((ok+1))
  else printf '  FAIL  %-58s %s\n' "$name" "$why"; printf '%s\n' "$out" | sed 's/^/          /'; failed=$((failed+1)); fi
}

echo "template-digest selftest"

# 1. NO DIGEST AT ALL is a finding, not a pass. Before anything else, because a
#    subject that reports "in step" over a missing version file would make every
#    case below meaningless.
d=$(fixture nodigest scripts/a.sh scripts/b.sh)
check "no TEMPLATE-DIGEST -> 1, says there is no version" 1 "$d" "the vended template has no version"

# 2. ROUND TRIP: --write then check must agree. This is the green baseline, and
#    without it every red case below could be passing because the subject fails
#    on everything.
d=$(fixture roundtrip scripts/a.sh scripts/b.sh)
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
check "after --write, the gate is in step -> 0" 0 "$d" "in step"

# 3. THE POINT OF THE WHOLE THING: a vendored file changes and the digest does
#    not. Must fail AND NAME the file -- a digest that only says "something
#    moved" sends the reader to diff the whole list by hand.
d=$(fixture changed scripts/a.sh scripts/b.sh)
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
printf '\n# edited\n' >> "$d/prod-new/template/scripts/b.sh"
check "a vendored file changed -> 1, naming it" 1 "$d" "CHANGED  scripts/b.sh"

# 4. A file ADDED to the vendored list is also a change downstream must see.
d=$(fixture added scripts/a.sh)
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
printf '#!/usr/bin/env bash\necho c\n' > "$d/prod-new/template/scripts/c.sh"
sed -i.bak 's|^)|  scripts/c.sh\n)|' "$d/prod-new/template/scripts/stamp-template-provenance.sh"
check "a file added to the vendored list -> 1, marked ADDED" 1 "$d" "ADDED    scripts/c.sh"

# 5. And a file REMOVED from the list, which the per_file block is what makes
#    visible at all.
d=$(fixture removed scripts/a.sh scripts/b.sh)
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
sed -i.bak '/scripts\/b.sh/d' "$d/prod-new/template/scripts/stamp-template-provenance.sh"
check "a file removed from the list -> 1, marked REMOVED" 1 "$d" "REMOVED  scripts/b.sh"

# 6. A DECLARED FILE THAT DOES NOT EXIST is a refusal, not a smaller digest.
#    Hashing what remains would produce a value that looks fine while describing
#    a set nobody has.
d=$(fixture missing scripts/a.sh scripts/b.sh)
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
rm -f "$d/prod-new/template/scripts/b.sh"
check "a declared file that does not exist -> 2, not a digest" 2 "$d" "do not exist"

# 7. ZERO vendored files is a refusal. A digest over nothing is a constant, and a
#    constant reports "in step" for every future edit forever.
d=$(fixture empty)
check "empty VENDORED list -> 2, not a constant digest" 2 "$d" "ZERO vendored files"

# 8. A DIGEST FILE WITH NO per_file BLOCK -- an older one -- must say it cannot
#    name what moved, not list every file as ADDED. Without the guard, `was` is
#    empty for all of them and the report is a wall of bogus additions with the
#    one real change hidden inside it. Found by mutating the subject and noticing
#    case 4 passed for the wrong reason.
d=$(fixture legacydigest scripts/a.sh scripts/b.sh)
printf 'digest: %064d\nshort: %012d\nfiles: 2\n' 0 0 > "$d/prod-new/TEMPLATE-DIGEST"
check "digest with no per_file block -> 1, says it cannot name" 1 "$d" "predates the per_file block"

# 5. A SORT THAT ABORTS (the Rust coreutils sort panics, rc 134, when it cannot start a thread under a low container pids limit) is a FAILURE, never an empty or
#    partial list hashed into a digest. Two stubs: nothing printed, and one line printed first. --write must REFUSE and leave an existing digest file untouched.
stubs="$work/stubs"; mkdir -p "$stubs/empty" "$stubs/partial"
printf '#!/bin/bash\nexit 134\n' > "$stubs/empty/sort"
printf '#!/bin/bash\nIFS= read -r l; printf "%%s\\n" "$l"; exit 134\n' > "$stubs/partial/sort"
chmod +x "$stubs"/*/sort
d=$(fixture sortabort scripts/a.sh scripts/b.sh)
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
for mode in empty partial; do
  PATH="$stubs/$mode:$PATH" check "a sort that aborts ($mode output): the check REFUSES (rc 2), naming the sort and the pids limit" 2 "$d" "sort aborted (rc 134): the container's pids limit is probably too low"
  cp "$d/prod-new/TEMPLATE-DIGEST" "$work/digest.keep"
  PATH="$stubs/$mode:$PATH" check "a sort that aborts ($mode output): --write REFUSES (rc 2)" 2 "$d" "sort aborted" --write
  if cmp -s "$work/digest.keep" "$d/prod-new/TEMPLATE-DIGEST"; then printf '  ok    %-58s\n' "a sort that aborts ($mode output): the digest file is untouched"; ok=$((ok+1))
  else printf '  FAIL  %-58s\n' "a sort that aborts ($mode output): the digest file was rewritten"; failed=$((failed+1)); fi
done
# 6. A HASH PROGRAM THAT FAILS TO SPAWN yields an EMPTY or SHORT hash, which must never become a digest, a per-file entry, or a "match". Stubs for shasum: prints nothing and
#    exits 1; prints a truncated hash and exits 0; fails only on the 2nd call. Both modes refuse (rc 2, naming the program), and an existing digest file stays byte-identical
#    with no .tmp left beside it.
realsha=$(command -v shasum)
mkdir -p "$stubs/nohash" "$stubs/short" "$stubs/nth"
printf '#!/bin/bash\nexit 1\n' > "$stubs/nohash/shasum"
printf '#!/bin/bash\ncat >/dev/null 2>&1 </dev/null; echo "abc123  -"; exit 0\n' > "$stubs/short/shasum"
printf '#!/bin/bash\nn=$(cat "%s/nth.count" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "%s/nth.count"\nif [ "$n" = 2 ]; then exit 1; fi\nexec "%s" "$@"\n' "$work" "$work" "$realsha" > "$stubs/nth/shasum"
chmod +x "$stubs"/*/shasum
d=$(fixture hashfail scripts/a.sh scripts/b.sh scripts/c.sh)
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
for mode in nohash short nth; do
  for m in check write; do
    cp "$d/prod-new/TEMPLATE-DIGEST" "$work/digest.keep"; rm -f "$work/nth.count"
    if [[ $m = write ]]; then args=(--write); else args=(); fi
    PATH="$stubs/$mode:$PATH" check "a hash program that fails ($mode), $m mode: REFUSES (rc 2) naming shasum" 2 "$d" "shasum" ${args[@]+"${args[@]}"}
    if cmp -s "$work/digest.keep" "$d/prod-new/TEMPLATE-DIGEST" && ! compgen -G "$d/prod-new/TEMPLATE-DIGEST.*" >/dev/null; then printf '  ok    %-58s\n' "hash failure ($mode), $m: the digest file is byte-identical and no .tmp is left"; ok=$((ok+1))
    else printf '  FAIL  %-58s\n' "hash failure ($mode), $m: the digest file changed or a .tmp was left"; failed=$((failed+1)); fi
  done
done
# mutation: with the hash-shape check removed a truncated hash is accepted (the short stub no longer refuses with 2)
mut2="$work/mut2"; rm -rf "$mut2"; cp -R "$d" "$mut2"
if sed -i.bak -e 's/^  \[\[ "\$h" =~ \$HEX64 \]\] || .*$/  :/' -e 's/^\[\[ "\$digest" =~ \$HEX64 \]\] || .*$/:/' "$mut2/scripts/template-digest.sh" && ! cmp -s "$mut2/scripts/template-digest.sh" "$d/scripts/template-digest.sh"; then
  ( cd "$mut2" && PATH="$stubs/short:$PATH" bash scripts/template-digest.sh >/dev/null 2>&1 ); rc=$?
  # p693 guard: the mutant must parse and show its EXACT degraded outcome (rc 1, it accepted the truncated hash and reports the digest it built from it); a crash is neither.
  _mo=$( cd "$mut2" && PATH="$stubs/short:$PATH" bash scripts/template-digest.sh 2>&1 )
  if ! { bash -n "$mut2/scripts/template-digest.sh" && (( rc == 1 )) && grep -qF "THE VENDED TEMPLATE CHANGED" <<<"$_mo" && grep -qF "actual:   abc123" <<<"$_mo"; }; then printf '  FAIL  %-58s\n' "mutation: hash-shape-check mutant does not parse or crashed (guard), not counted as caught"; echo "$ok ok, $((failed+1)) failed"; exit 1; fi
  if (( rc != 2 )); then printf '  ok    %-58s\n' "mutation: the per-file hash-shape check removed -> a truncated hash is accepted (RED)"; ok=$((ok+1))
  else printf '  FAIL  %-58s\n' "mutation: the hash-shape check removed still refuses"; failed=$((failed+1)); fi
  (( rc != 2 )) && echo "MUTATION-RED: hash-shape-check"
else printf '  FAIL  %-58s\n' "mutation not applied (hash shape)"; failed=$((failed+1)); fi
# 7. THE TEMP NAME IS UNIQUE AND EXCLUSIVE: a symlink planted at the old fixed name (TEMPLATE-DIGEST.tmp) is not followed, and two --write runs in parallel both end with a correct digest.
d=$(fixture tmpname scripts/a.sh scripts/b.sh)
printf 'victim\n' > "$work/victim"; ln -s "$work/victim" "$d/prod-new/TEMPLATE-DIGEST.tmp"
( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 )
if [[ "$(cat "$work/victim")" == victim ]]; then printf '  ok    %-58s\n' "a planted TEMPLATE-DIGEST.tmp symlink is not followed (the victim is untouched)"; ok=$((ok+1))
else printf '  FAIL  %-58s\n' "the planted symlink was followed"; failed=$((failed+1)); fi
check "...and the written digest is in step" 0 "$d" "in step"
rm -f "$d/prod-new/TEMPLATE-DIGEST.tmp"
d=$(fixture parallel scripts/a.sh scripts/b.sh scripts/c.sh)
pids=(); for _ in 1 2 3 4 5 6; do ( cd "$d" && bash scripts/template-digest.sh --write >/dev/null 2>&1 ) & pids+=($!); done
bad=0; for p in ${pids[@]+"${pids[@]}"}; do wait "$p" || bad=$((bad+1)); done
if (( bad == 0 )) && ! compgen -G "$d/prod-new/TEMPLATE-DIGEST.*" >/dev/null; then printf '  ok    %-58s\n' "six parallel --write runs all succeed and leave no temp file"; ok=$((ok+1))
else printf '  FAIL  %-58s\n' "parallel --write: $bad failed or a temp was left"; failed=$((failed+1)); fi
check "...and the digest they left is in step" 0 "$d" "in step"
# mutation: without the status check the same stub cases must turn red (a copy of the subject with the check disabled)
mut="$work/mut"; rm -rf "$mut"; cp -R "$d" "$mut"
if sed -i.bak -e 's/^if (( sort_rc != 0 )).*$/if false; then/' -e 's/^(( ${#HH\[@\]} == ${#FILES\[@\]} )).*$/:/' "$mut/scripts/template-digest.sh" && ! cmp -s "$mut/scripts/template-digest.sh" "$d/scripts/template-digest.sh"; then
  ( cd "$mut" && PATH="$stubs/empty:$PATH" bash scripts/template-digest.sh >/dev/null 2>&1 ); rc=$?
  # p693 guard: parse + EXACT degraded outcome (rc 1, the aborted sort is accepted and the digest of nothing is reported); a crash is neither.
  _mo=$( cd "$mut" && PATH="$stubs/empty:$PATH" bash scripts/template-digest.sh 2>&1 )
  if ! { bash -n "$mut/scripts/template-digest.sh" && (( rc == 1 )) && grep -qF "THE VENDED TEMPLATE CHANGED" <<<"$_mo" && grep -qF "actual:   e3b0c44298fc" <<<"$_mo"; }; then printf '  FAIL  %-58s\n' "mutation: status-check mutant does not parse or crashed (guard), not counted as caught"; echo "$ok ok, $((failed+1)) failed"; exit 1; fi
  if (( rc != 2 )); then printf '  ok    %-58s\n' "mutation: the status check removed -> the abort is no longer refused (RED)"; ok=$((ok+1))
  else printf '  FAIL  %-58s\n' "mutation: the status check removed still refuses"; failed=$((failed+1)); fi
  (( rc != 2 )) && echo "MUTATION-RED: status-check"
else printf '  FAIL  %-58s\n' "mutation not applied"; failed=$((failed+1)); fi

echo
echo "$ok ok, $failed failed"
(( failed == 0 )) || exit 1
