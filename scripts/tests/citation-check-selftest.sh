#!/usr/bin/env bash
# citation-check-selftest.sh -- scripts/citation-check.py on scratch fixture trees: a clean tree is green (exit 0, no FAIL); per class
#   (MISSING-FILE, OUT-OF-RANGE, DRIFTED) a fixture breaks it and the count/severity is the policy's: a SKILL.md / docs / cards
#   citation FAILs (DRIFTED only WARNs), a note newer than 7 days WARNs (exit 0, exit 1 with --strict), an older or undated note is
#   INFO (exit 0); a unique bare basename resolves, an ambiguous one is skipped, a path relative to the citing file resolves.
#   MUTATIONS: per class a copy of the script with that finding disabled passes the fixture that breaks it (RED because of the class),
#   and the clean fixture stays green under every mutant.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the policy (live fails, notes inform) is the hypothesis, fixtures are synthetic.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$root/scripts/citation-check.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/citcheck.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
TODAY=2026-12-16

mk() { # fresh clean fixture root $T/r
  rm -rf "$T/r"; mkdir -p "$T/r/prod-x" "$T/r/prod-y" "$T/r/docs" "$T/r/notes/cycles" "$T/r/prod-architect/cards" "$T/r/scripts"
  printf 'alpha line one\nbeta line two\ngamma line three\ndelta line four\n' > "$T/r/prod-x/SKILL.md"
  printf 'x\n' > "$T/r/prod-y/SKILL.md"
  printf 'solo one\nsolo two\n' > "$T/r/scripts/solo.sh"
  printf 'see prod-x/SKILL.md:2 and prod-x/SKILL.md:1-4 and "beta line two" at prod-x/SKILL.md:2\n' > "$T/r/docs/a.md"
  printf 'see scripts/solo.sh:2 and solo.sh:1 and SKILL.md:99 (ambiguous, skipped)\n' > "$T/r/prod-architect/cards/c.md"
  printf 'see prod-x/SKILL.md:3\n' > "$T/r/notes/cycles/2026-12-15-n.md"
}
run() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r" --today "$TODAY" "$@"; }
rc() { run "$@" >/dev/null 2>&1; echo $?; }
count() { run ${3:+"$3"} 2>/dev/null | awk -v s="$1" -v c="$2" '$1=="count"&&$2==s&&$3==c{print $4}'; }
put() { printf '%s\n' "$2" > "$T/r/$1"; }

mk; check "clean fixture exit 0" 0 "$(rc)"
check "clean fixture: no FAIL/WARN findings" 0 "$(run | grep -cE '^(FAIL|WARN) ')"
check "unique bare basename and file-relative path resolve" 0 "$(count FAIL MISSING-FILE)"

mk; put docs/a.md 'cites prod-x/gone.md:3'
check "docs: missing file FAILs (count)" 1 "$(count FAIL MISSING-FILE)"; check "docs: missing file exit 1" 1 "$(rc)"
mk; put docs/a.md 'cites prod-x/SKILL.md:5'
check "docs: out-of-range FAILs (count)" 1 "$(count FAIL OUT-OF-RANGE)"; check "docs: out-of-range exit 1" 1 "$(rc)"
mk; put docs/a.md 'cites prod-x/SKILL.md:3-9'
check "docs: range end past EOF FAILs" 1 "$(count FAIL OUT-OF-RANGE)"
mk; put docs/a.md 'cites prod-x/SKILL.md:0'
check "docs: line 0 FAILs" 1 "$(count FAIL OUT-OF-RANGE)"
mk; put docs/a.md 'cites prod-x/SKILL.md:4-2'
check "docs: inverted range FAILs" 1 "$(count FAIL OUT-OF-RANGE)"
mk; put prod-y/SKILL.md 'cites prod-x/SKILL.md:5'
check "SKILL.md: out-of-range FAILs" 1 "$(count FAIL OUT-OF-RANGE)"
mk; put prod-architect/cards/c.md 'cites scripts/solo.sh:3'
check "card: out-of-range FAILs" 1 "$(count FAIL OUT-OF-RANGE)"
mk; put docs/a.md 'cites prod-x/SKILL.md:1 as "omega not there anywhere"'
check "docs: drifted snippet WARNs (count)" 1 "$(count WARN DRIFTED)"; check "docs: drifted does not fail" 0 "$(rc)"; check "docs: drifted fails with --strict" 1 "$(rc --strict)"
mk; put docs/a.md 'cites prod-x/SKILL.md:1 as "gamma line three"'
check "docs: snippet within +-2 lines is not drift" 0 "$(count WARN DRIFTED)"

mk; put notes/cycles/2026-12-15-n.md 'cites prod-x/SKILL.md:9 and prod-x/gone.md:1'
check "recent note: out-of-range WARNs" 1 "$(count WARN OUT-OF-RANGE)"; check "recent note: missing WARNs" 1 "$(count WARN MISSING-FILE)"
check "recent note: exit 0" 0 "$(rc)"; check "recent note: --strict exit 1" 1 "$(rc --strict)"
mk; put notes/cycles/2026-12-01-n.md 'cites prod-x/SKILL.md:9 and prod-x/gone.md:1'; rm "$T/r/notes/cycles/2026-12-15-n.md"
check "old note: out-of-range is INFO" 1 "$(count INFO OUT-OF-RANGE)"; check "old note: missing is INFO" 1 "$(count INFO MISSING-FILE)"
check "old note: exit 0 even --strict" 0 "$(rc --strict)"; check "old note: INFO is not printed as a finding" 0 "$(run | grep -cE '^(INFO|WARN|FAIL) ')"
mk; put notes/undated.md 'cites prod-x/SKILL.md:9'; rm "$T/r/notes/cycles/2026-12-15-n.md"
check "undated note is INFO" 1 "$(count INFO OUT-OF-RANGE)"
mk; put notes/cycles/2026-12-10-n.md 'cites prod-x/SKILL.md:9'; rm "$T/r/notes/cycles/2026-12-15-n.md"
check "note 6 days old is a WARN" 1 "$(count WARN OUT-OF-RANGE)"
mk; put notes/cycles/2026-12-09-n.md 'cites prod-x/SKILL.md:9'; rm "$T/r/notes/cycles/2026-12-15-n.md"
check "note 7 days old is INFO" 1 "$(count INFO OUT-OF-RANGE)"
mk; mkdir -p "$T/r/other"; put other/z.md 'cites prod-x/SKILL.md:99'
check "an unscanned directory is not scanned" 0 "$(run | grep -c 'other/z.md')"
check "bad root is exit 2" 2 "$(python3 -I -B "$chk" --root "$T/nope" >/dev/null 2>&1; echo $?)"

# mutations: disable one class's finding in a copy; the fixture that breaks it must now pass
mut() { python3 -I -B - "$chk" "$T/mutant.py" "$1" "$2" <<'PY'
import sys
src, dst, cls, sev = sys.argv[1:5]
s = open(src).read()
needle = 'findings.append((%s, "%s"' % (sev, cls)
assert needle in s, needle
open(dst, "w").write(s.replace(needle, '(lambda *a: None)((%s, "%s"' % (sev, cls)))
PY
}
mk; mut MISSING-FILE sev_hard; put docs/a.md 'cites prod-x/gone.md:3'
ok0=$ok
check "mutant without MISSING-FILE passes the broken fixture (RED because of the class)" 0 "$(SCRIPT="$T/mutant.py" rc)"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: missing-file-class-dropped"; fi
mk; mut OUT-OF-RANGE sev_hard; put docs/a.md 'cites prod-x/SKILL.md:5'
ok0=$ok
check "mutant without OUT-OF-RANGE passes the broken fixture" 0 "$(SCRIPT="$T/mutant.py" rc)"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: out-of-range-class-dropped"; fi
mk; mut DRIFTED sev_soft; put docs/a.md 'cites prod-x/SKILL.md:1 as "omega not there anywhere"'
ok0=$ok
check "mutant without DRIFTED passes the broken fixture under --strict" 0 "$(SCRIPT="$T/mutant.py" rc --strict)"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: drifted-class-dropped"; fi
for c in "MISSING-FILE sev_hard" "OUT-OF-RANGE sev_hard" "DRIFTED sev_soft"; do
  mk; mut "${c% *}" "${c#* }"; check "clean fixture stays green under the [$c] mutant" 0 "$(SCRIPT="$T/mutant.py" rc --strict)"
done

echo "$ok ok, $bad failed"
[[ "$bad" -eq 0 ]]
