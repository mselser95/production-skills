#!/usr/bin/env bash
# grype-db-age.sh -- the staleness check of the pinned grype DB (scripts/grype-db.pin, GRYPE_DB_BUILT).
#   age < 7 days: ok.   7 <= age < 30: WARN (exit 0; a ::warning:: annotation under GitHub Actions).   age >= 30: FAIL (exit 1).
# The clock is INJECTED: --today YYYY-MM-DD, else GRYPE_DB_TODAY, else `date -u +%F` (the forward-clock shim moves that one).
# A pin built in the future is a FAIL too (a typo must not read as fresh).  Exit 0 | 1 | 2 (usage).
# Bump: scripts/grype-db-bump.sh.  Expiry of the current pin: see the CALENDAR in scripts/forward-clock-suites.txt.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; 7 and 30 days are the hypothesis (a DB older than a month misses what the
# scanner exists to find).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pin="${GRYPE_DB_PIN_FILE:-$here/grype-db.pin}"; today="${GRYPE_DB_TODAY:-}"
while [[ $# -gt 0 ]]; do case "$1" in
  --today) today="${2:-}"; shift 2 ;; --pin) pin="${2:-}"; shift 2 ;;
  *) echo "usage: grype-db-age.sh [--today YYYY-MM-DD] [--pin FILE]" >&2; exit 2 ;; esac; done
[[ -n "$today" ]] || today="$(date -u +%F)"
built="$(sed -n 's/^GRYPE_DB_BUILT=//p' "$pin" 2>/dev/null | head -1)"
re='^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
[[ "$today" =~ $re && "$built" =~ $re ]] || { echo "grype-db-age: bad date (today '$today', built '$built' in $pin)" >&2; exit 2; }
age="$(python3 -I -c 'import sys,datetime as d; print((d.date.fromisoformat(sys.argv[1])-d.date.fromisoformat(sys.argv[2])).days)' "$today" "$built")" || exit 2
if [[ "$age" -lt 0 || "$age" -ge 30 ]]; then
  echo "FAIL grype DB pin built $built is $age days old at $today (limit 30): bump it with scripts/grype-db-bump.sh" >&2; exit 1
elif [[ "$age" -ge 7 ]]; then
  echo "WARN grype DB pin built $built is $age days old at $today (warn at 7, fail at 30): bump it with scripts/grype-db-bump.sh"
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning::grype DB pin is $age days old (fails at 30): scripts/grype-db-bump.sh"
else
  echo "ok grype DB pin built $built is $age days old at $today"
fi
exit 0
