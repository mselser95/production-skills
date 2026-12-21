#!/usr/bin/env bash
# landing-throughput-selftest.sh -- benchmarks/landing/landing.py measures how work lands on master (push rate, red share, time-to-green,
# deferrals, branch latency, queueing). Cases: (1) its built-in synthetic history with hand-computed answers passes; (2) the committed
# snapshot of 2026-12-14 reproduces the committed report byte for byte (the note's table); (3) two mutations of the script go RED:
# a cancelled run counted as red, and a cancelled run counted as service time. LANDING=<file> swaps the subject.
# Provenance: derived from the task "measure the landing system" of 2026-12-14 (capacity-math.md item 9 for the queueing formulas).
# provenance: candidate; ttl: 2027-03-14; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
land="${LANDING:-$root/benchmarks/landing/landing.py}"
snap="$root/benchmarks/landing/data/2026-12-14"
[[ -f "$land" && -f "$snap/git.tsv" && -f "$snap/runs.json" ]] || { echo "FAIL: missing landing.py or its snapshot" >&2; exit 2; }
command -v python3 >/dev/null || { echo "FAIL: python3 missing" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/landing-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-70s %s\n' "$1" "$3"; else printf '  FAIL %-70s expected=%s actual=%s\n' "$1" "$2" "$3" >&2; FAILED=$((FAILED + 1)); fi; }
py() { python3 -I -B "$@"; }

py "$land" selftest > "$T/self.log" 2>&1; check "synthetic history: every hand-computed answer holds" 0 "$?"
py "$land" report --dir "$snap" --now 2026-12-14T06:30:00Z --hours 48 > "$T/r48.md" 2>&1
cmp -s "$T/r48.md" "$snap/report-48h.md" && r=same || r=differs; check "snapshot report (48 h) reproduces the committed table" same "$r"
py "$land" report --dir "$snap" --now 2026-12-14T06:30:00Z --hours 3.37 > "$T/rs.md" 2>&1
cmp -s "$T/rs.md" "$snap/report-since-stop-the-line.md" && r=same || r=differs; check "snapshot report (since stop-the-line) reproduces" same "$r"

# mutation proofs: the subject must go red when the guarded behaviour is broken, and the sed must really change the file
mutate() { # <marker> <from> <to> <outfile>
  sed -e "/$1/s/$2/$3/" "$land" > "$4"; cmp -s "$land" "$4" && echo unchanged || echo changed
}
check "mutation 1 applies (cancelled counted as red)" changed "$(mutate MUTATE-RED '"startup_failure"}' '"startup_failure", "cancelled"}' "$T/m1.py")"
py "$T/m1.py" selftest > "$T/m1.log" 2>&1; [[ $? -eq 1 ]] && r=red || r=GREEN; check "mutation 1: cancelled counted as red -> selftest RED" red "$r"
if [[ $r == red ]]; then echo "MUTATION-RED: cancelled-counted-as-red"; fi
check "mutation 2 applies (cancelled counted as service time)" changed "$(mutate MUTATE-SERVICE '"timed_out"}' '"timed_out", "cancelled"}' "$T/m2.py")"
py "$T/m2.py" selftest > "$T/m2.log" 2>&1; [[ $? -eq 1 ]] && r=red || r=GREEN; check "mutation 2: cancelled counted as service -> selftest RED" red "$r"
if [[ $r == red ]]; then echo "MUTATION-RED: cancelled-counted-as-service"; fi

echo "$CASES cases, $FAILED failed"
[[ $FAILED -eq 0 ]]
