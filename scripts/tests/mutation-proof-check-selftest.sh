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
  rm -rf "$S/benchmarks"; mkdir -p "$S/a" "$S/benchmarks"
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
  # not-real override: a suite whose mutation text is not a mutation of the gate is counted as having none
  mk; printf 'a/x-selftest.sh\tnot a real mutation\n' >"$S/benchmarks/mutation-proof-notreal.tsv"; t notreal-no-debt-red 1 "$c" "$l"; has NOTREAL-NO-DEBT
  mk; printf 'a/x-selftest.sh\tnot a real mutation\n' >"$S/benchmarks/mutation-proof-notreal.tsv"; printf 'a/x-selftest.sh\tdebt\tnotreal\n' >>"$S/ex"; t notreal-with-debt-green 0 "$c" "$l"
  mk; printf 'a/x-selftest.sh\tnot a real mutation\n' >"$S/benchmarks/mutation-proof-notreal.tsv"; printf 'a/x-selftest.sh\texempt\tcannot carry one\n' >>"$S/ex"; t notreal-with-exempt-green 0 "$c" "$l"
  mk; printf 'a/x-selftest.sh\t\n' >"$S/benchmarks/mutation-proof-notreal.tsv"; printf 'a/x-selftest.sh\tdebt\tnotreal\n' >>"$S/ex"; t notreal-empty-reason-red 1 "$c" "$l"; has BAD-NOTREAL-ROW
  mk; printf 'a/x-selftest.sh\n' >"$S/benchmarks/mutation-proof-notreal.tsv"; printf 'a/x-selftest.sh\tdebt\tnotreal\n' >>"$S/ex"; t notreal-missing-reason-red 1 "$c" "$l"; has BAD-NOTREAL-ROW
  mk; printf 'a/gone-selftest.sh\tsuite deleted\n' >"$S/benchmarks/mutation-proof-notreal.tsv"; t notreal-stale-red 1 "$c" "$l"; has STALE-NOTREAL
}
rules "$chk" ""
mut() { # name sed-expr fixture-setup
  cp "$chk" "$S/m.sh"; sed -i.b "$2" "$S/m.sh"; cmp -s "$chk" "$S/m.sh" && { fail=$((fail+1)); echo "FAIL mutation $1 did not change the script"; return; }
  mk; eval "$3"; bash "$S/m.sh" --root "$S" --suites "$S/suites" --exempt "$S/ex" >"$S/o" 2>&1; rc=$?
  if [[ $rc -eq 1 ]]; then fail=$((fail+1)); echo "FAIL mutation $1 still RED (rule inert)"
  elif [[ $rc -eq 0 ]]; then ok=$((ok+1)); echo "MUTATION-RED: $1"   # the rule-less copy is GREEN: exactly rc 0, and only then the evidence line
  else fail=$((fail+1)); echo "FAIL mutation $1: the mutated check crashed (rc=$rc), neither RED nor GREEN"; fi
}
mut no-case 's/print "FAIL NO-MUTATION-CASE \(.*\); bad++ }$/print "x" }/' 'printf "#!/bin/bash\necho hi\n" >"$S/a/z-selftest.sh"'
mut comments-ignored "s/grep -vE '\^\[\[:space:\]\]\*#'/cat/" ': >"$S/ex"'
mut stale-proven 's/if (\$2 in kind) { print "FAIL STALE-EXEMPT " \$2 " now/if (0) { print "FAIL STALE-EXEMPT " $2 " now/' 'printf "a/x-selftest.sh\texempt\twhy\n" >>"$S/ex"'
mut stale-gone 's/if (!(k in seen))/if (0)/' 'printf "a/gone-selftest.sh\tdebt\twhy\n" >>"$S/ex"'
mut reason-required 's/NF < 3 || \$3 ~ \/^\[ \]\*\$\/ || //' 'printf "a/y-selftest.sh\tdebt\t\n" >"$S/ex"'
mut kind-checked 's/ || (\$2 != "exempt" \&\& \$2 != "debt")//' 'printf "a/y-selftest.sh\tmaybe\twhy\n" >"$S/ex"'
mut missing-suite 's/print "FAIL MISSING-SUITE \(.*\); bad++; next }/next }/' 'rm "$S/a/z-selftest.sh"'
NR='printf "a/x-selftest.sh\tnot real\n" >"$S/benchmarks/mutation-proof-notreal.tsv"'
mut notreal-forces-no 's/if (\$1 == "YES" \&\& (\$2 in notreal)) { \$1 = "NO" }//' "$NR"
mut notreal-needs-debt 's/print "FAIL NOTREAL-NO-DEBT[^;]*; bad++; next }/next }/' "$NR"
mut notreal-reason-required 's/NF < 2 || \$2 ~ \/^\[ \]\*\$\/ || //;s/if (NF < 2 || \$2 ~ \/^\[ \]\*\$\/)/if (0)/' 'printf "a/x-selftest.sh\t\n" >"$S/benchmarks/mutation-proof-notreal.tsv"; printf "a/x-selftest.sh\tdebt\tnotreal\n" >>"$S/ex"'
mut notreal-stale 's/for (k in notreal) if (!(k in seen))/for (k in notreal) if (0)/' 'printf "a/gone-selftest.sh\tsuite deleted\n" >"$S/benchmarks/mutation-proof-notreal.tsv"'
# --- runtime evidence mode (p603): a covered suite needs a run record with >= 1 `MUTATION-RED:` line -------------------------------
shaof() { if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1; else printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; fi; }
rec() { # suite rc red : write the record run-suite.sh would
  mkdir -p "$S/ev/mutred"; printf 'suite\t%s\nrc\t%s\nred\t%s\ndigest\td\n' "$1" "$2" "$3" >"$S/ev/mutred/$(shaof "$1").rec"
}
evid() { # name want_rc script label
  bash "$3" --root "$S" --suites "$S/suites" --exempt "$S/ex" --evidence "$S/ev" >"$S/o" 2>&1; rc=$?
  if [[ $rc -eq $2 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $4$1 (rc=$rc want $2)"; cat "$S/o"; fi
}
evrules() { # script label
  local c=$1 l=$2
  mk; rm -rf "$S/ev"; rec a/x-selftest.sh 0 2; rec a/z-selftest.sh 0 1; evid evidence-green 0 "$c" "$l"
  mk; rm -rf "$S/ev"; rec a/x-selftest.sh 0 0; rec a/z-selftest.sh 0 1; evid zero-red-lines-red 1 "$c" "$l"; has NO-MUTATION-RED
  mk; rm -rf "$S/ev"; rec a/x-selftest.sh 0 2; evid missing-record-red 1 "$c" "$l"; has NO-EVIDENCE-RECORD
  mk; rm -rf "$S/ev"; rec a/x-selftest.sh 1 3; rec a/z-selftest.sh 0 1; evid failed-run-red 1 "$c" "$l"; has EVIDENCE-RUN-FAILED
  mk; rm -rf "$S/ev"; rec a/x-selftest.sh 0 1; rec a/z-selftest.sh 0 abc; evid garbage-count-red 1 "$c" "$l"; has NO-MUTATION-RED
  # the echo case: the source names a mutation but never prints the evidence line, so its real run record has red=0
  mk; printf '#!/bin/bash\necho "mutation"\n' >"$S/a/z-selftest.sh"; rm -rf "$S/ev"; rec a/x-selftest.sh 0 1; rec a/z-selftest.sh 0 0; evid echo-case-red 1 "$c" "$l"; has NO-MUTATION-RED
  # the exempt suite needs no record; an unrecorded exempt suite stays green
  mk; rm -rf "$S/ev"; rec a/x-selftest.sh 0 1; rec a/z-selftest.sh 0 1; evid exempt-needs-none 0 "$c" "$l"
}
evrules "$chk" ""
# run-suite.sh's counter is the producer: a suite printing the line yields red>=1, one that only echoes the word yields red=0
rs="$here/../run-suite.sh"
if [[ -r "$rs" ]]; then
  grep -q "MUTATION-RED" "$rs" && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL run-suite.sh does not count MUTATION-RED lines"; }
fi
emut() { # name sed-expr fixture-setup
  cp "$chk" "$S/m.sh"; sed -i.b "$2" "$S/m.sh"; cmp -s "$chk" "$S/m.sh" && { fail=$((fail+1)); echo "FAIL mutation $1 did not change the script"; return; }
  mk; rm -rf "$S/ev"; rec a/x-selftest.sh 0 1; rec a/z-selftest.sh 0 1; eval "$3"
  bash "$S/m.sh" --root "$S" --suites "$S/suites" --exempt "$S/ex" --evidence "$S/ev" >"$S/o" 2>&1; rc=$?
  if [[ $rc -eq 1 ]]; then fail=$((fail+1)); echo "FAIL mutation $1 still RED (rule inert)"
  elif [[ $rc -eq 0 ]]; then ok=$((ok+1)); echo "MUTATION-RED: $1"
  else fail=$((fail+1)); echo "FAIL mutation $1: the mutated check crashed (rc=$rc), neither RED nor GREEN"; fi
}
emut record-required 's/echo "FAIL NO-EVIDENCE-RECORD[^;]*; ebad=\$((ebad+1)); continue; fi/continue; fi/' 'rm -f "$S/ev/mutred/$(shaof a/x-selftest.sh).rec"'
emut red-required 's/|| (( red < 1 ))/|| false/' 'rec a/x-selftest.sh 0 0'
emut rc-required 's/if \[\[ "\$rrc" != 0 \]\]; then/if false; then/' 'rec a/x-selftest.sh 1 2'
emut static-kept 's/^\[\[ -n "\$evid" \]\] || exit "\$static_rc"$/[[ -n "$evid" ]] || exit "$static_rc"; static_rc=0/' 'printf "a/new-selftest.sh\n" >>"$S/suites"; printf "#!/bin/bash\necho hi\n" >"$S/a/new-selftest.sh"'
bash "$chk" >"$S/o" 2>&1 && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL real tree"; cat "$S/o"; }
echo "mutation-proof-check-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
