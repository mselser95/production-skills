#!/usr/bin/env bash
# rules-check-selftest.sh -- scripts/rules-check.py on a scratch tree (it never reads the real docs/RULES.md):
#   a rule naming an enforcer that does not exist is RED and named, so are a missing gate id, a missing job, a
#   missing function, a token of no known shape and a rule with no enforcer; a gate with no rule is RED and
#   named; a stray exit literal outside 0/1/2 is named unless a documented exception lists it; a clean tree passes; an unreadable doc or an empty rule table is exit 2; and a copy of the script
#   whose comparisons are removed (the mutation) passes the broken fixtures, which proves the RED cases come
#   from the comparisons. Ends with "N ok".
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../rules-check.py"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
run() { python3 -I -B "$1" "${@:2}" 2>&1; }

mk() { # mk DIR : two gates, one CI job pair, one script with a function, and a doc covering both gates
  local d="$1"
  mkdir -p "$d/scripts" "$d/docs" "$d/.github/workflows"
  printf 'GATES=(\n  "one|echo 1"\n  "two|echo 2"\n)\n' > "$d/scripts/evidence-record.sh"
  printf 'my_func() { :; }\n' > "$d/scripts/tool.sh"
  printf 'on: push\njobs:\n  fast:\n    runs-on: x\n  attest:\n    runs-on: x\n' > "$d/.github/workflows/pr.yaml"
  printf '%s\n' '# Rules' '' '| id | rule | why | enforcer | exit contract |' '|---|---|---|---|---|' \
    '| R01 | a | b | `gate:one`, `scripts/tool.sh:my_func` | 0 1 2 |' \
    '| R02 | c | d | `gate:two`, `ci:fast` | 0 1 2 |' '' '## Unenforced' '' \
    '| U01 | e | `nowhere/at/all.sh` is not checked here |' > "$d/docs/RULES.md"
}
chk() { run "$script" --root "$1"; }
reset() { d="$1"; rm -rf "$d"; mk "$d"; }

d="$tmp/a"; mk "$d"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 0 && "$out" == *"rules-check: ok (2 rules, 2 gates)"* ]] && pass || fail "clean tree not green: rc=$rc $out"

# an enforcer path that does not exist
reset "$tmp/b"; sed -i.bak 's#`scripts/tool.sh:my_func`#`scripts/gone.sh`#' "$d/docs/RULES.md"; rm -f "$d/docs/RULES.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"R01: path 'scripts/gone.sh' does not exist"* ]] && pass || fail "stale path not named: rc=$rc $out"

# a function that is not in the named file
reset "$tmp/c"; sed -i.bak 's#my_func#other_func#' "$d/docs/RULES.md"; rm -f "$d/docs/RULES.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"R01: 'other_func' does not occur in scripts/tool.sh"* ]] && pass || fail "stale function not named: rc=$rc $out"

# a gate id that is not in GATES, and a CI job that is not in the workflow
reset "$tmp/d"; sed -i.bak 's#`gate:one`#`gate:ghost`#; s#`ci:fast`#`ci:ghost-job`#' "$d/docs/RULES.md"; rm -f "$d/docs/RULES.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"R01: gate 'ghost' is not in GATES"* && "$out" == *"R02: CI job 'ghost-job' is not in pr.yaml"* ]] && pass || fail "stale gate or job not named: rc=$rc $out"
[[ "$out" == *"gate 'one' has no rule"* ]] && pass || fail "the gate left unnamed by the typo was not reported: $out"

# a GATES entry with no rule
reset "$tmp/e"; printf 'GATES=(\n  "one|echo 1"\n  "two|echo 2"\n  "three|echo 3"\n)\n' > "$d/scripts/evidence-record.sh"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"gate 'three' has no rule in docs/RULES.md"* && "$out" != *"gate 'one'"* ]] && pass || fail "unlisted gate not named alone: rc=$rc $out"

# a token of no known shape, and a rule with no enforcer
reset "$tmp/f"; sed -i.bak 's#`ci:fast`#`just words`#' "$d/docs/RULES.md"; rm -f "$d/docs/RULES.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"R02: token 'just words' is neither"* ]] && pass || fail "odd token passed: rc=$rc $out"
reset "$tmp/g"; sed -i.bak 's#| `gate:two`, `ci:fast` |#| nothing |#' "$d/docs/RULES.md"; rm -f "$d/docs/RULES.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"R02 names no enforcer"* && "$out" == *"gate 'two' has no rule"* ]] && pass || fail "enforcer-less rule passed: rc=$rc $out"

# the Unenforced section is not checked: its nonexistent path in the clean fixture is fine (case 1), and an
# unenforced row that names a real gate does not count as covering it
reset "$tmp/h"; sed -i.bak 's#`gate:two`, ##' "$d/docs/RULES.md"; printf '| U02 | f | `gate:two` |\n' >> "$d/docs/RULES.md"; rm -f "$d/docs/RULES.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"gate 'two' has no rule"* ]] && pass || fail "an Unenforced row covered a gate: rc=$rc $out"

# the exit-contract scan: a literal outside 0/1/2 in an enforcer a row names is RED and named; a documented
# exception passes; comments and quoted text are not code; an exception for a script that is gone is RED
reset "$tmp/k"; printf 'f() { return 1; }\nif x; then exit 3; fi\n' >> "$d/scripts/tool.sh"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"R01: scripts/tool.sh: exit 3 (line 3) is outside the common 0/1/2 contract"* ]] && pass || fail "stray exit 3 not named: rc=$rc $out"
printf '\n## Exit exceptions\n\n| script | codes | why |\n|---|---|---|\n| `scripts/tool.sh` | 3 | a documented exception |\n' >> "$d/docs/RULES.md"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 0 && "$out" == *"rules-check: ok"* ]] && pass || fail "an allowlisted exit 3 was refused: rc=$rc $out"
reset "$tmp/k2"; printf 'echo "(exit 4: nothing)"\n# exit 5\nexit 2\n' >> "$d/scripts/tool.sh"
out="$(chk "$d")"; rc=$?; [[ $rc -eq 0 ]] && pass || fail "a comment or quoted exit was flagged: rc=$rc $out"
reset "$tmp/k3"; printf 'import sys\nsys.exit(4)\n' > "$d/scripts/p.py"; sed -i.bak 's#`ci:fast`#`ci:fast`, `scripts/p.py`#' "$d/docs/RULES.md"; rm -f "$d/docs/RULES.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"R02: scripts/p.py: exit 4"* ]] && pass || fail "stray sys.exit(4) not named: rc=$rc $out"
reset "$tmp/k4"; printf '\n## Exit exceptions\n\n| script | codes | why |\n|---|---|---|\n| `scripts/gone.sh` | 3 | stale |\n' >> "$d/docs/RULES.md"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"Exit exceptions names 'scripts/gone.sh'"* ]] && pass || fail "a stale exception was not named: rc=$rc $out"
reset "$tmp/k5"; printf 'exit 3\n' >> "$d/scripts/tool.sh"; printf '\n## Exit exceptions\n\n| script | codes | why |\n|---|---|---|\n| `scripts/tool.sh` | 4 | other code |\n' >> "$d/docs/RULES.md"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"exit 3"* ]] && pass || fail "an exception for another code covered exit 3: rc=$rc $out"

# the mutation: both comparisons removed -> the broken fixtures pass (so the RED cases are the comparisons' doing)
mut="$tmp/mut.py"
sed -e 's/if tok\[5:\] in gates else/if True else/' -e 's/^        if g not in named:/        if False:/' -e 's/if not os.path.exists(full):/if False:/' "$script" > "$mut"
if cmp -s "$script" "$mut"; then fail "mutation not applied"; else
  out="$(run "$mut" --root "$tmp/e")"; rc=$?
  mo=$ok
  [[ $rc -eq 0 ]] && pass || fail "mutant still red on the unlisted-gate fixture: rc=$rc $out"
  if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: unlisted-gate"; fi
  out="$(run "$mut" --root "$tmp/b")"; rc=$?
  mo=$ok
  [[ $rc -eq 0 ]] && pass || fail "mutant still red on the stale-path fixture: rc=$rc $out"
  if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: stale-path"; fi
  out="$(run "$mut" --root "$tmp/d")"; rc=$?
  [[ $rc -eq 1 ]] && pass || fail "mutant lost the CI job comparison it kept: rc=$rc $out"
fi

# mutation 2: the exit scan skipped -> the stray-exit fixture passes (so its RED is the scan's doing)
mut2="$tmp/mut2.py"
sed -e 's/^    bad += exit_scan(root, rows, exit_exceptions(text))/    pass/' "$script" > "$mut2"
if cmp -s "$script" "$mut2"; then fail "scan mutation not applied"; else
  out="$(run "$mut2" --root "$tmp/k")"; rc=$?
  mo=$ok
  [[ $rc -eq 0 ]] && pass || fail "mutant without the exit scan is still red: rc=$rc $out"
  if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: exit-scan"; fi
fi

# refusals: nothing checked is exit 2, never a pass
run "$script" --bogus >/dev/null; [[ $? -eq 2 ]] && pass || fail "unknown flag was not rc 2"
run "$script" --root "$tmp/a" --doc "$tmp/missing.md" >/dev/null; [[ $? -eq 2 ]] && pass || fail "missing doc was not rc 2"
reset "$tmp/i"; printf '# no table here\n' > "$d/docs/RULES.md"
out="$(chk "$d")"; rc=$?; [[ $rc -eq 2 && "$out" == *"nothing was checked"* ]] && pass || fail "empty rule table was not rc 2: rc=$rc $out"
reset "$tmp/j"; : > "$d/scripts/evidence-record.sh"
out="$(chk "$d")"; rc=$?; [[ $rc -eq 2 ]] && pass || fail "empty GATES was not rc 2: rc=$rc $out"

(( bad == 0 )) || { echo "rules-check-selftest: $bad FAIL, $ok ok"; exit 1; }
echo "rules-check-selftest: $ok ok"
