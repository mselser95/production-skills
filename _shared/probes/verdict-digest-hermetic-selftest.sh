#!/usr/bin/env bash
# verdict-digest-hermetic-selftest.sh -- _shared/hooks/tests/verdict-digest.py prints the same bytes whatever the
# caller's cwd and fixture argument are, and those bytes are the golden verdict-digests.tsv.
# Found by a validator: a relative fixture dir (or one directly under a home) made the guard judge other paths.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
vd="${VD_UNDER_TEST:-$here/../hooks/tests/verdict-digest.py}"
hook="$here/../hooks/destructive-guard.py"; golden="$here/../hooks/tests/verdict-digests.tsv"
for f in "$vd" "$hook" "$golden"; do [[ -f "$f" ]] || { echo "verdict-digest-hermetic selftest: missing $f"; exit 1; }; done
tmp="$(mktemp -d "${TMPDIR:-/tmp}/vdh-selftest.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
# Every run below (cases AND mutants) writes its scratch under $tmp via VD_TMPDIR, so /tmp is never touched, except the
# one clean real-default case, which only runs against the unmutated script. A final check proves no vd.* appeared in /tmp.
vdlist() { ls -A /tmp 2>/dev/null | grep '^vd\.' | sort; }
before="$(vdlist)"
mkdir -p "$tmp/vdroot"; export VD_TMPDIR="$tmp/vdroot"
pass=0 bad=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
fail() { bad=$((bad+1)); printf '  FAIL  %s\n' "$1"; }
mkdir -p "$tmp/c1" "$tmp/c2/deep/er"
a=$(cd "$tmp/c1" && python3 -I "$vd" "$hook" fxrel 2>&1)             # relative fixture dir, cwd one
b=$(cd "$tmp/c2/deep/er" && python3 -I "$vd" "$hook" "$tmp/abs" 2>&1) # absolute fixture dir, another cwd
c=$(cd / && python3 -I "$vd" "$hook" fxroot 2>&1)                     # cwd is the root
[[ -n "$a" && "$a" == "$b" ]] && ok "digest identical from two cwds and two fixture arguments (relative, absolute)" || fail "digest depends on cwd or fixture dir"
[[ "$a" == "$c" ]] && ok "digest identical with cwd=/" || fail "digest differs with cwd=/"
[[ "$a" == "$(cat "$golden")" ]] && ok "digest equals the golden verdict-digests.tsv" || fail "digest differs from the golden"
rows1=$(cd "$tmp/c1" && python3 -I "$vd" "$hook" fxrel --rows 2>&1 | cut -f1-3)
rows2=$(cd "$tmp/c2" && python3 -I "$vd" "$hook" "$tmp/abs2" --rows 2>&1 | cut -f1-3)
[[ -n "$rows1" && "$rows1" == "$rows2" ]] && ok "--rows verdicts identical from two cwds" || fail "--rows output depends on cwd"
[[ ! -e "$tmp/c1/fxrel" && ! -e "$tmp/abs" ]] && ok "the fixture argument is not written to" || fail "fixture dir was written"
# The scratch dir must go on EVERY exit path. VD_TMPDIR (test seam; production default /tmp) points it at a private dir.
py=$(command -v python3); nogit="$tmp/nogit"; mkdir -p "$nogit" "$tmp/vdt-clean" "$tmp/vdt-crash" "$tmp/vdt-term"
VD_TMPDIR="$tmp/vdt-clean" "$py" -I "$vd" "$hook" x >/dev/null 2>&1
[[ -z "$(ls -A "$tmp/vdt-clean")" ]] && ok "a clean run leaves no vd.* scratch dir" || fail "a clean run leaked a scratch dir"
VD_TMPDIR="$tmp/vdt-crash" PATH="$nogit" "$py" -I "$vd" "$hook" x >/dev/null 2>&1; rc=$?
[[ $rc -ne 0 && -z "$(ls -A "$tmp/vdt-crash")" ]] && ok "a crash (git missing from PATH, rc=$rc) leaves no scratch dir" || fail "a crash leaked a scratch dir or did not crash (rc=$rc)"
printf '#!/bin/sh\nsleep 30\n' > "$nogit/git"; chmod +x "$nogit/git"
VD_TMPDIR="$tmp/vdt-term" PATH="$nogit:/usr/bin:/bin" "$py" -I "$vd" "$hook" x >/dev/null 2>&1 & vpid=$!
for _ in $(seq 1 50); do [[ -n "$(ls -A "$tmp/vdt-term")" ]] && break; sleep 0.1; done
seen=$(ls -A "$tmp/vdt-term"); kill -TERM "$vpid" 2>/dev/null; wait "$vpid" 2>/dev/null; rc=$?
[[ -n "$seen" && $rc -eq 143 && -z "$(ls -A "$tmp/vdt-term")" ]] && ok "SIGTERM mid-run (rc=$rc) leaves no scratch dir" || fail "SIGTERM leaked the scratch dir (seen='$seen' rc=$rc)"
# The real default (/tmp) path, on a clean run of the unmutated script only (a mutant must never write into /tmp).
if [[ -z "${VD_UNDER_TEST:-}" ]]; then
  d0="$(vdlist)"; env -u VD_TMPDIR "$py" -I "$vd" "$hook" x >/dev/null 2>&1; d1="$(vdlist)"
  [[ "$d0" == "$d1" ]] && ok "a clean run on the real default (/tmp) leaves no vd.* behind" || fail "the default /tmp path leaked a vd.* dir"
else ok "real-default /tmp case skipped for a mutant under test (VD_UNDER_TEST set)"; fi
after="$(vdlist)"
[[ "$before" == "$after" ]] && ok "no vd.* was created in /tmp during this selftest" || fail "vd.* appeared in /tmp during the selftest"
(( pass == 0 )) && { echo "verdict-digest-hermetic selftest: ZERO cases ran"; exit 1; }
(( bad )) && { echo "verdict-digest-hermetic selftest: $bad failure(s) of $((pass+bad)) case(s)"; exit 1; }
echo "verdict-digest-hermetic selftest: ok -- $pass case(s)"
