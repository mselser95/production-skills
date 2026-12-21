#!/usr/bin/env bash
# papers-registry-check-selftest.sh -- scripts/papers-registry-check.py on scratch fixture trees: a clean registry is green; per rule
#   (MISSING-ARTEFACT, UNREGISTERED-GATE, STALE-PENDING, NO-REASON, BAD-ROW) a fixture breaks it and exactly that rule fires.
#   MUTATIONS: per rule a copy of the script with that rule disabled passes the fixture that breaks it (RED because of the rule),
#   and the clean fixture stays green under every mutant. The real registry must also be green.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the 30-day pending window is the hypothesis, fixtures are synthetic.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$root/scripts/papers-registry-check.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/papreg.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
TODAY=2026-12-21
P=$'\t'

row() { printf '%s\n' "$1${P}cite${P}claim${P}$2${P}$3${P}$4${P}$5${P}$6"; } # id artefact gate status date reason
mk() { # clean fixture root $T/r: one adopted, one rejected, one fresh pending
  rm -rf "$T/r"; mkdir -p "$T/r/benchmarks" "$T/r/scripts/tests"
  printf 'x\n' > "$T/r/scripts/art.py"; printf 'x\n' > "$T/r/scripts/tests/g-selftest.sh"
  printf '# w\nscripts/tests/g-selftest.sh\t1\n' > "$T/r/benchmarks/selftest-weights.tsv"
  { echo '# header'
    row a scripts/art.py scripts/tests/g-selftest.sh adopted 2026-12-01 ''
    row r - - rejected 2026-12-01 'because'
    row p - - pending 2026-12-01 ''; } > "$T/r/benchmarks/papers.tsv"
}
reg() { printf '%s\n' "$1" >> "$T/r/benchmarks/papers.tsv"; }
run() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r" --today "$TODAY"; }
rc() { run >/dev/null 2>&1; echo $?; }
n() { run 2>/dev/null | grep -c "^FAIL $1 "; }

mk; check "clean fixture exit 0" 0 "$(rc)"; check "clean fixture: no FAIL" 0 "$(run | grep -c '^FAIL ')"
check "real registry is green" 0 "$(python3 -I -B "$chk" --root "$root" >/dev/null 2>&1; echo $?)"

mk; reg "$(row a2 scripts/gone.py scripts/tests/g-selftest.sh adopted 2026-12-01 '')"
check "adopted with a missing artefact FAILs" 1 "$(n MISSING-ARTEFACT)"; check "missing artefact exit 1" 1 "$(rc)"
mk; reg "$(row a2 - scripts/tests/g-selftest.sh adopted 2026-12-01 '')"
check "adopted with no artefact FAILs" 1 "$(n MISSING-ARTEFACT)"
mk; printf 'x\n' > "$T/r/scripts/tests/other-selftest.sh"; reg "$(row a2 scripts/art.py scripts/tests/other-selftest.sh adopted 2026-12-01 '')"
check "adopted with a gate not in selftest-weights FAILs" 1 "$(n UNREGISTERED-GATE)"
mk; printf 'scripts/tests/ghost-selftest.sh\t1\n' >> "$T/r/benchmarks/selftest-weights.tsv"; reg "$(row a2 scripts/art.py scripts/tests/ghost-selftest.sh adopted 2026-12-01 '')"
check "adopted with a registered but absent gate file FAILs" 1 "$(n UNREGISTERED-GATE)"
mk; reg "$(row a2 scripts/art.py - adopted 2026-12-01 '')"
check "adopted with no gate FAILs" 1 "$(n UNREGISTERED-GATE)"
mk; reg "$(row p2 - - pending 2026-11-21 '')"
check "pending 30 days old is allowed" 0 "$(n STALE-PENDING)"
mk; reg "$(row p2 - - pending 2026-11-20 '')"
check "pending 31 days old FAILs" 1 "$(n STALE-PENDING)"; check "stale pending exit 1" 1 "$(rc)"
mk; reg "$(row r2 - - rejected 2026-12-01 '')"
check "rejected without a reason FAILs" 1 "$(n NO-REASON)"
mk; reg "$(row r2 - - rejected 2026-12-01 '-')"
check "rejected with reason '-' FAILs" 1 "$(n NO-REASON)"
mk; reg "$(row a scripts/art.py scripts/tests/g-selftest.sh adopted 2026-12-01 '')"
check "duplicate id FAILs" 1 "$(n BAD-ROW)"
mk; reg "$(row z - - maybe 2026-12-01 '')"
check "unknown status FAILs" 1 "$(n BAD-ROW)"
mk; reg "$(row z - - pending 12/01/2026 '')"
check "bad date FAILs" 1 "$(n BAD-ROW)"
mk; reg "short${P}row"
check "wrong column count FAILs" 1 "$(n BAD-ROW)"
check "bad root is exit 2" 2 "$(python3 -I -B "$chk" --root "$T/nope" >/dev/null 2>&1; echo $?)"

# mutations: a copy of the checker with one rule's fail append disabled must pass the fixture that the rule breaks
mutant() { # name rule -> $T/m-<name>.py with every fails.append(("<rule>" neutralised
  python3 - "$chk" "$T/m-$1.py" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read()
needle = 'fails.append(("%s"' % sys.argv[3]
assert needle in s, needle
open(sys.argv[2], "w").write(s.replace(needle, "list().append(("+'"%s"' % sys.argv[3]))
PY
}
mut() { # rule fixture-setup...
  local rule="$1"; shift
  mutant "$rule" "$rule"; mk; "$@"
  SCRIPT="$T/m-$rule.py" check "mutant $rule: breaking fixture passes (rule is load-bearing)" 0 "$(SCRIPT="$T/m-$rule.py" rc)"
  SCRIPT="$chk" check "original $rule: same fixture is RED" 1 "$(rc)"
  mk; check "mutant $rule: clean fixture stays green" 0 "$(SCRIPT="$T/m-$rule.py" rc)"
}
mut MISSING-ARTEFACT reg "$(row a2 scripts/gone.py scripts/tests/g-selftest.sh adopted 2026-12-01 '')"
mut UNREGISTERED-GATE reg "$(row a2 scripts/art.py scripts/tests/nope.sh adopted 2026-12-01 '')"
mut STALE-PENDING reg "$(row p2 - - pending 2026-01-01 '')"
mut NO-REASON reg "$(row r2 - - rejected 2026-12-01 '')"
mut BAD-ROW reg "$(row z - - maybe 2026-12-01 '')"

echo "$ok ok, $bad failed"
[[ $bad -eq 0 ]]
