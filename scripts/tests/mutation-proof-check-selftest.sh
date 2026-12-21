#!/usr/bin/env bash
# mutation-proof-check-selftest.sh -- scripts/mutation-proof-check.sh is GREEN when every suite carries a mutation case or a reasoned
# exemption, and RED for: a suite without a mutation case, an exemption without a reason, a bad kind, a stale exemption (suite gone, or
# suite now has a case), a registered suite missing on disk, a comment-only mention, and an empty list. The last block mutates the check
# itself (one rule removed -> its fixture must stop failing), so a rule that went inert is caught here.
# provenance: candidate  ttl: 2027-06-30  pinning: false
# shellcheck disable=SC2016,SC2015
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); chk="$here/../mutation-proof-check.sh"
S="$(mktemp -d "${TMPDIR:-/tmp}/mutproof.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
t() { # name want_rc script label
  bash "$3" --root "$S" --suites "$S/suites" --exempt "$S/ex" >"$S/o" 2>&1; rc=$?
  if [[ $rc -eq $2 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $4$1 (rc=$rc want $2)"; cat "$S/o"; fi
}
has() { grep -q "$1" "$S/o" && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL message $1"; cat "$S/o"; }; }
mk() {
  mkdir -p "$S/a"
  printf '#!/bin/bash\nmut() { :; }\nmut one\n' >"$S/a/x-selftest.sh"
  printf '#!/bin/bash\n# a mutation is discussed only in this comment\necho plain\n' >"$S/a/y-selftest.sh"
  printf '#!/bin/bash\nrun_mutations\n' >"$S/a/z-selftest.sh"
  printf 'a/x-selftest.sh\na/y-selftest.sh\na/z-selftest.sh\n' >"$S/suites"
  printf '# header\na/y-selftest.sh\tdebt\tno case yet\n' >"$S/ex"
}
rules() { # script label
  local c=$1 l=$2
  mk; t green 0 "$c" "$l"
  mk; printf 'a/new-selftest.sh\n' >>"$S/suites"; printf '#!/bin/bash\necho hi\n' >"$S/a/new-selftest.sh"; t no-case-red 1 "$c" "$l"; has NO-MUTATION-CASE
  mk; : >"$S/ex"; t comment-only-red 1 "$c" "$l"; has NO-MUTATION-CASE
  mk; printf 'a/y-selftest.sh\tdebt\t\n' >"$S/ex"; t empty-reason-red 1 "$c" "$l"; has BAD-EXEMPT-ROW
  mk; printf 'a/y-selftest.sh\tdebt\n' >"$S/ex"; t missing-reason-column-red 1 "$c" "$l"
  mk; printf 'a/y-selftest.sh\tmaybe\twhy\n' >"$S/ex"; t bad-kind-red 1 "$c" "$l"; has BAD-EXEMPT-ROW
  mk; printf 'a/x-selftest.sh\texempt\tstale: it has a case\n' >>"$S/ex"; t stale-proven-red 1 "$c" "$l"; has STALE-EXEMPT
  mk; printf 'a/gone-selftest.sh\tdebt\tsuite deleted\n' >>"$S/ex"; t stale-gone-red 1 "$c" "$l"; has STALE-EXEMPT
  mk; rm "$S/a/z-selftest.sh"; t missing-suite-red 1 "$c" "$l"; has MISSING-SUITE
  mk; : >"$S/suites"; t empty-list-refused 2 "$c" "$l"
}
rules "$chk" ""
mut() { # name sed-expr fixture-setup
  cp "$chk" "$S/m.sh"; sed -i.b "$2" "$S/m.sh"; cmp -s "$chk" "$S/m.sh" && { fail=$((fail+1)); echo "FAIL mutation $1 did not change the script"; return; }
  mk; eval "$3"; bash "$S/m.sh" --root "$S" --suites "$S/suites" --exempt "$S/ex" >"$S/o" 2>&1; rc=$?
  if [[ $rc -eq 1 ]]; then fail=$((fail+1)); echo "FAIL mutation $1 still RED (rule inert)"; else ok=$((ok+1)); fi
}
mut no-case 's/print "FAIL NO-MUTATION-CASE \(.*\); bad++ }$/print "x" }/' 'printf "#!/bin/bash\necho hi\n" >"$S/a/z-selftest.sh"'
mut comments-ignored "s/grep -vE '\^\[\[:space:\]\]\*#'/cat/" ': >"$S/ex"'
mut stale-proven 's/if (\$2 in kind) { print "FAIL STALE-EXEMPT " \$2 " now/if (0) { print "FAIL STALE-EXEMPT " $2 " now/' 'printf "a/x-selftest.sh\texempt\twhy\n" >>"$S/ex"'
mut stale-gone 's/if (!(k in seen))/if (0)/' 'printf "a/gone-selftest.sh\tdebt\twhy\n" >>"$S/ex"'
mut reason-required 's/NF < 3 || \$3 ~ \/^\[ \]\*\$\/ || //' 'printf "a/y-selftest.sh\tdebt\t\n" >"$S/ex"'
mut kind-checked 's/ || (\$2 != "exempt" \&\& \$2 != "debt")//' 'printf "a/y-selftest.sh\tmaybe\twhy\n" >"$S/ex"'
mut missing-suite 's/print "FAIL MISSING-SUITE \(.*\); bad++; next }/next }/' 'rm "$S/a/z-selftest.sh"'
bash "$chk" >"$S/o" 2>&1 && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL real tree"; cat "$S/o"; }
echo "mutation-proof-check-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
