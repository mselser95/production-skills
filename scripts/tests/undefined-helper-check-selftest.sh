#!/usr/bin/env bash
# undefined-helper-check-selftest.sh -- scripts/undefined-helper-check.py: a shell selftest that CALLS A HELPER NOTHING
# DEFINES ("command not found", status 127, the cases behind it never run, the suite ends green: PR #219) is a finding.
# Cases (each a scratch repo of two or three files, no network, no container, python3 only):
#   bad        an undefined helper inside a function body and one after `&&` -> exit 1, each named with file:line
#   good       the same shape with the helper defined, defined in a sourced lib, lifted by `eval "$(sed ...)"`, a
#              tool the file probes with `command -v`, and every place a word is NOT a command (strings, here-docs,
#              case patterns, [[ ]], arrays, comments, `for ((`) -> exit 0
#   unresolved a source of a path built at run time -> the file borrows every non-test function; still exit 0, and
#              an undefined word the repo defines nowhere stays a finding
#   repo       the real tree: no finding (the line the gate prints is the one asserted)
#   mutation   a copy of the detector with its finding emission neutered must FAIL the bad case (it reports nothing),
#              proving the bad case is not vacuous
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed - 2 no case ran.
# provenance: candidate; ttl: 2027-06-30; pinning: false
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
root=$(cd "$here/../.." && pwd)
chk="${UHC_SUBJECT:-$root/scripts/undefined-helper-check.py}"
ci="$root/scripts/undefined-helper-ci-commands.txt"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/uhc-selftest.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
pass=0 failed=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); printf 'FAIL %s\n' "$1" >&2; }

# run SUBJECT ROOT -> prints stderr+stdout, sets RC
run() { OUT=$(python3 -B -I "$1" --root "$2" --ci-commands "$ci" 2>&1); RC=$?; }
has() { grep -c -F -- "$2" <<<"$1" || true; }

mkdir -p "$tmp/bad/scripts/tests" "$tmp/good/scripts/tests/lib" "$tmp/dyn/scripts/tests" "$tmp/dyn2/scripts/tests"

# ---- bad: PR #219's shape, a helper that is called and never defined
cat >"$tmp/bad/scripts/tests/x-selftest.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
okmut() { local name="$1"; shift
  dispatch "alert-rules $name" _okmut "$@"; }
okmut one
true && ghost_helper arg
EOF
run "$chk" "$tmp/bad"
if [[ "$RC" -eq 1 && "$(has "$OUT" "x-selftest.sh:4 command 'dispatch'")" -eq 1 \
  && "$(has "$OUT" "x-selftest.sh:6 command 'ghost_helper'")" -eq 1 ]]; then ok; else bad "bad: want exit 1 naming dispatch:4 and ghost_helper:6, got rc=$RC: $OUT"; fi

# ---- good: nothing here may be reported
cat >"$tmp/good/scripts/tests/lib/helpers.sh" <<'EOF'
lib_helper() { echo lib; }
EOF
cat >"$tmp/good/scripts/tests/y-selftest.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/helpers.sh
. "$here/lib/helpers.sh"
local_helper() { echo local; }
function kw_helper { echo kw; }
eval "$(sed -n '/^lifted() {/,/^}/p' "$here/lifted-src.sh")"
local_helper; lib_helper; kw_helper; lifted
if command -v exotic-tool >/dev/null; then exotic-tool --x; fi
arr=(not_a_command also_not
  # a comment with an apostrophe: don't break the array
  third)
for ((i = 0; i < 3; i++)); do :; done
case "$1" in
  [nqt]) return 0 ;;
  ghost_pattern | other) lib_helper ;;
esac
[[ -n "$here" && "$here" != ghost_in_dbracket ]] && echo "ghost_in_string $(local_helper)"
cat <<TXT
ghost_in_heredoc is text
TXT
cat <<'TXT'
ghost_in_quoted_heredoc $(ghost_not_run)
TXT
local -a locs=() other_loc
env -u SOMEVAR local_helper
echo 'ghost_in_single' "ghost_in_double" # ghost_in_comment
EOF
run "$chk" "$tmp/good"
if [[ "$RC" -eq 0 ]]; then ok; else bad "good: want exit 0, got rc=$RC: $OUT"; fi

# ---- dynamic source: borrows non-test functions, but a word defined nowhere is still a finding
cat >"$tmp/dyn/scripts/probe.sh" <<'EOF'
probe_fn() { echo probe; }
EOF
cat >"$tmp/dyn/scripts/tests/z-selftest.sh" <<'EOF'
#!/usr/bin/env bash
f=$1
. "$f"
probe_fn
nowhere_defined
EOF
run "$chk" "$tmp/dyn"
if [[ "$RC" -eq 1 && "$(has "$OUT" "'nowhere_defined'")" -eq 1 && "$(has "$OUT" "'probe_fn'")" -eq 0 ]]; then ok; else bad "dynamic: want only nowhere_defined, got rc=$RC: $OUT"; fi

# ---- the real tree is clean (the gate's own claim)
run "$chk" "$root"
if [[ "$RC" -eq 0 && "$(has "$OUT" "0 finding(s)")" -eq 1 ]]; then ok; else bad "repo: the real tree has findings (rc=$RC): $OUT"; fi

# ---- mutation: neuter the emission of findings; the bad case must then go undetected (so it IS what catches it)
mut="$tmp/mut-check.py"
sed 's/findings\.append((rel, ln, w, False))/pass/' "$chk" >"$mut"
if cmp -s "$chk" "$mut"; then bad "mutation: the neutering edit did not apply (the detector was reshaped; update this selftest)"; else
  run "$mut" "$tmp/bad"
  if [[ "$RC" -eq 0 ]]; then ok; else bad "mutation: the neutered detector still reported the bad fixture (rc=$RC): the bad case is vacuous"; fi
fi

printf '%d ok, %d failed\n' "$pass" "$failed"
if [[ $((pass + failed)) -eq 0 ]]; then exit 2; fi
[[ "$failed" -eq 0 ]]
