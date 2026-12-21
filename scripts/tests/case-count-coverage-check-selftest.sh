#!/usr/bin/env bash
# case-count-coverage-check-selftest.sh -- scripts/case-count-coverage-check.sh is GREEN when every suite has a counted case-count row or a
# reasoned exemption, and RED for each gap class: no row, a zero row, an exemption without a reason, a bad kind, a stale exemption
# (suite gone, or suite now counted), and an empty suite list. The last block mutates the check itself (one rule removed -> its fixture
# must stop failing), so a rule that went inert is caught here.
# provenance: candidate  ttl: 2027-06-30  pinning: false
# shellcheck disable=SC2016,SC2015
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); chk="$here/../case-count-coverage-check.sh"
S="$(mktemp -d "${TMPDIR:-/tmp}/mutcov.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
t() { # name want_rc script  (fixtures in $S)
  bash "$3" --suites "$S/suites" --baseline "$S/base" --exempt "$S/ex" >"$S/o" 2>&1; rc=$?
  if { [[ $2 == 0 && $rc -eq 0 ]] || [[ $2 == 1 && $rc -eq 1 ]] || [[ $2 == 2 && $rc -eq 2 ]]; }; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $4$1 (rc=$rc)"; cat "$S/o"; fi
}
mk() {
  printf 'a/x-selftest.sh\na/y-selftest.sh\nm/z-selftest.sh\n' >"$S/suites"
  printf '| selftest | cases |\n|---|---|\n| `x-selftest.sh` | 3 |\n| `y-selftest.sh` | 2 |\n| total | 5 |\n' >"$S/base"
  printf '# header\nm/z-selftest.sh\tdebt\tno row yet, module suite\n' >"$S/ex"
}
rules() { # script label
  local c=$1 l=$2
  mk; t green 0 "$c" "$l"
  mk; printf 'a/new-selftest.sh\n' >>"$S/suites"; t no-row-red 1 "$c" "$l"; grep -q NO-ROW "$S/o" || { fail=$((fail+1)); echo "FAIL ${l}no-row-msg"; }
  mk; sed -i.b 's/| 2 |/| 0 |/' "$S/base"; t zero-cases-red 1 "$c" "$l"; grep -q ZERO-CASES "$S/o" || { fail=$((fail+1)); echo "FAIL ${l}zero-msg"; }
  mk; sed -i.b 's/| 2 |/| 0 |/' "$S/base"; printf 'a/y-selftest.sh\texempt\tcannot be mutated: pure wrapper\n' >>"$S/ex"; t zero-with-reason-green 0 "$c" "$l"
  mk; printf 'm/z-selftest.sh\tdebt\t\n' >"$S/ex"; t empty-reason-red 1 "$c" "$l"
  mk; printf 'm/z-selftest.sh\tdebt\n' >"$S/ex"; t missing-reason-column-red 1 "$c" "$l"
  mk; printf 'm/z-selftest.sh\tmaybe\twhy\n' >"$S/ex"; t bad-kind-red 1 "$c" "$l"
  mk; printf 'a/x-selftest.sh\texempt\tstale: it has a row\n' >>"$S/ex"; t stale-counted-red 1 "$c" "$l"
  mk; printf 'a/gone-selftest.sh\tdebt\tsuite deleted\n' >>"$S/ex"; t stale-gone-red 1 "$c" "$l"
  mk; : >"$S/suites"; t empty-list-refused 2 "$c" "$l"
}
rules "$chk" ""
# mutation per rule: break exactly one rule in a copy, the fixture for that rule must then go green (= the check noticed nothing)
mut() { # name sed-expr fixture-setup
  cp "$chk" "$S/m.sh"; sed -i.b "$2" "$S/m.sh"; cmp -s "$chk" "$S/m.sh" && { fail=$((fail+1)); echo "FAIL mutation $1 did not change the script"; return; }
  mk; eval "$3"; bash "$S/m.sh" --suites "$S/suites" --baseline "$S/base" --exempt "$S/ex" >"$S/o" 2>&1; rc=$?
  if [[ $rc -eq 1 ]]; then fail=$((fail+1)); echo "FAIL mutation $1 still RED (rule inert)"; else ok=$((ok+1)); fi
  [[ $rc -ne 1 ]] && echo "MUTATION-RED: $1"
}
mut no-row 's/else { print "FAIL NO-ROW \(.*\); bad++ } }$/else { print "x"; } }/' 'printf "a/new-selftest.sh\n" >>"$S/suites"'
mut zero-cases 's/(reason required)"; bad++ }$/(reason required)" }/' 'sed -i.b "s/| 2 |/| 0 |/" "$S/base"'
mut stale-counted 's/if (s in kind) { print "FAIL STALE-EXEMPT " s " has a counted/if (0) { print "FAIL STALE-EXEMPT " s " has a counted/' 'printf "a/x-selftest.sh\texempt\twhy\n" >>"$S/ex"'
mut stale-gone 's/if (!(k in seen))/if (0)/' 'printf "a/gone-selftest.sh\tdebt\twhy\n" >>"$S/ex"'
mut reason-required 's/NF < 3 || \$3 ~ \/^\[ \]\*\$\/ || //' 'printf "m/z-selftest.sh\tdebt\t\n" >"$S/ex"'
mut kind-checked 's/ || (\$2 != "exempt" \&\& \$2 != "debt")//' 'printf "m/z-selftest.sh\tmaybe\twhy\n" >"$S/ex"'
bash "$chk" >"$S/o" 2>&1 && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL real tree"; cat "$S/o"; }
echo "case-count-coverage-check-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
