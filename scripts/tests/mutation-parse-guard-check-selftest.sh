#!/usr/bin/env bash
# mutation-parse-guard-check-selftest.sh -- scripts/mutation-parse-guard-check.py (R51: a MUTATION-RED selftest carries a parse guard).
# Fixtures (a throwaway tree, no git): a new selftest with MUTATION-RED and no guard is RED (rc 1, names the file); a baseline file
# that gained a guard is a stale entry, RED; a guarded file is GREEN; a guard AFTER the first echo does not count; an unguarded
# baseline file is GREEN. One mutant per rule (the rule removed from a copy of the checker): each is first checked to PARSE
# (mutant_parses), then its fixture must come out with the exact degraded outcome (rc 0, "ok"), which prints MUTATION-RED.
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
# derived-from: R51 in docs/RULES.md (a mutant must parse and its exact outcome be asserted) -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$here/scripts/mutation-parse-guard-check.py"
# shellcheck source=scripts/tests/lib/mutant.sh
source "$here/scripts/tests/lib/mutant.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/mpg.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0; MR='MUTATION-''RED'   # the fixtures' own marker, built at run time: the checker reads this file line by line
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
run() { out="$(python3 -I -B "$1" --root "$tmp/r" --baseline "$tmp/r/base.txt" 2>&1)"; rc=$?; }
want() { if [[ "$2" == "$3" && "$4" == *"$5"* ]]; then pass "$1"; else fail "$1" "rc=$3 want $2 out: $(head -c 200 <<<"$4")"; fi; }
mk() { rm -rf "$tmp/r"; mkdir -p "$tmp/r"; : >"$tmp/r/base.txt"; }
unguarded() { printf '#!/usr/bin/env bash\nm=1\necho "'"$MR"': x"\n' >"$tmp/r/$1"; }
guarded() { printf '#!/usr/bin/env bash\nbash -n m.sh || exit 1\necho "'"$MR"': x"\n' >"$tmp/r/$1"; }

scen() { # run every rule's fixture against checker $1; sets $got to the number of wrong results
  local c="$1"; got=0
  mk; unguarded a-selftest.sh; run "$c"; [[ $rc == 1 && "$out" == *"FAIL a-selftest.sh"* ]] || got=$((got + 1))
  mk; guarded a-selftest.sh; echo a-selftest.sh >"$tmp/r/base.txt"; run "$c"; [[ $rc == 1 && "$out" == *"stale baseline entry a-selftest.sh"* ]] || got=$((got + 1))
  mk; guarded a-selftest.sh; run "$c"; [[ $rc == 0 && "$out" == *ok* ]] || got=$((got + 1))
  mk; printf 'echo "'"$MR"': x"\nbash -n m.sh\n' >"$tmp/r/a-selftest.sh"; run "$c"; [[ $rc == 1 ]] || got=$((got + 1))
}

mk; unguarded a-selftest.sh; run "$chk"
want "new unguarded file is RED" 1 "$rc" "$out" "FAIL a-selftest.sh"
mk; guarded a-selftest.sh; echo a-selftest.sh >"$tmp/r/base.txt"; run "$chk"
want "baseline file that gained a guard is a stale entry" 1 "$rc" "$out" "stale baseline entry a-selftest.sh"
mk; guarded a-selftest.sh; run "$chk"
want "guarded file is GREEN" 0 "$rc" "$out" "ok"
mk; unguarded a-selftest.sh; echo a-selftest.sh >"$tmp/r/base.txt"; run "$chk"
want "unguarded baseline file is GREEN" 0 "$rc" "$out" "ok"
mk; printf 'echo "'"$MR"': x"\nbash -n m.sh\n' >"$tmp/r/a-selftest.sh"; run "$chk"
want "a guard after the first echo does not count" 1 "$rc" "$out" "FAIL a-selftest.sh"
mk; printf '# bash -n in a comment\necho "'"$MR"': x"\n' >"$tmp/r/a-selftest.sh"; run "$chk"
want "a guard in a comment does not count" 1 "$rc" "$out" "FAIL a-selftest.sh"
mk; printf 'echo hi\n' >"$tmp/r/a-selftest.sh"; run "$chk"
want "a file that never prints MUTATION-RED is ignored" 0 "$rc" "$out" "ok"
mk; printf '. "$here/lib/mutant.sh"\nif mut_make a b c d; then :; fi\necho "'"$MR"': x"\n' >"$tmp/r/a-selftest.sh"; run "$chk"
want "mut_make with the lib sourced is a parse guard" 0 "$rc" "$out" "ok"
mk; printf 'nv_lib="$d/scripts/tests/lib/mutant.sh"\n. "$nv_lib"\nif mut_make a b c d; then :; fi\necho "'"$MR"': x"\n' >"$tmp/r/a-selftest.sh"; run "$chk"
want "mut_make with the lib sourced through a variable is a parse guard" 0 "$rc" "$out" "ok"
mk; printf 'mut_make() { cp "$1" "$2"; }\nif mut_make a b c d; then :; fi\necho "'"$MR"': x"\n' >"$tmp/r/a-selftest.sh"; run "$chk"
want "a local mut_make function without the lib is not a parse guard" 1 "$rc" "$out" "FAIL a-selftest.sh"
scen "$chk"; [[ $got == 0 ]] && pass "scenario set holds on the real checker" || fail "scenario set on the real checker" "$got wrong"

# One mutant per rule. Each must parse, and its fixture must then show the exact degraded outcome.
mutate() { # <name> <sed expr> <fixture setup> <exact rc> <exact output substring>
  local name="$1" m="$tmp/mut-$1.py"
  sed "$2" "$chk" >"$m"
  cmp -s "$m" "$chk" && { fail "mutant $name" "sed changed nothing"; return; }
  mutant_parses "$m" || { fail "mutant $name does not parse"; return; }
  mk; case "$3" in new) unguarded a-selftest.sh ;; stale) guarded a-selftest.sh; echo a-selftest.sh >"$tmp/r/base.txt" ;; late) printf 'echo "'"$MR"': x"\nbash -n m.sh\n' >"$tmp/r/a-selftest.sh" ;; esac
  run "$m"
  if [[ $rc == "$4" && "$out" == *"$5"* ]]; then ok=$((ok + 1)); echo "MUTATION-RED: $name"; else fail "mutant $name not RED" "rc=$rc out: $(head -c 160 <<<"$out")"; fi
}
mutate no-new-file-rule 's/if g is False and n not in entries:/if False:/' new 0 "ok ("
mutate no-stale-rule 's/if state.get(n) is not False:/if False:/' stale 0 "ok ("
mutate guard-after-echo-counts 's/return guarded$/return True/' late 0 "ok ("
# the guard itself: a broken mutant is refused, not counted
printf 'if then fi (\n' >"$tmp/broken.sh"
mutant_parses "$tmp/broken.sh" 2>/dev/null && fail "mutant_parses accepts a broken script" || pass "mutant_parses refuses a broken script"
mutant_parses "$chk" && pass "mutant_parses accepts the checker" || fail "mutant_parses refuses a good file"
echo "$ok ok, $bad failed"; [[ $bad == 0 ]]
