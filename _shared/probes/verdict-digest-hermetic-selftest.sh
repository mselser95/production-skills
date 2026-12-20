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
(( pass == 0 )) && { echo "verdict-digest-hermetic selftest: ZERO cases ran"; exit 1; }
(( bad )) && { echo "verdict-digest-hermetic selftest: $bad failure(s) of $((pass+bad)) case(s)"; exit 1; }
echo "verdict-digest-hermetic selftest: ok -- $pass case(s)"
