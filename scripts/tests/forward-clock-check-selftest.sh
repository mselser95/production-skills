#!/usr/bin/env bash
# forward-clock-check-selftest.sh -- proves scripts/forward-clock-check.sh. Fixture suites: one whose verdict reads the
# real clock through each of `date`, python datetime.date.today, python datetime.now(timezone.utc) and time.time against
# a dated literal (a time bomb: green today, red once the clock passes the date), one that pins its clock (green on
# any clock), and one that is red already. Hermetic. One line per case, then "N ok, M failed". Exit 0 | 1.
# Mutation: a copy of the subject whose shims do not move the clock (MUT:no-shift) must let every bomb through.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the +30/+365 horizons are the hypothesis of the subject.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
subject="$here/../forward-clock-check.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fwdclock-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
chk() { # <label> <want-rc> <script> <suite...>
  local label="$1" want="$2" scr="$3"; shift 3
  local out rc; out="$(bash "$scr" "$@" 2>&1)"; rc=$?
  if [[ $rc -eq $want ]]; then ok=$((ok + 1)); echo "ok   $label"; else failed=$((failed + 1)); echo "FAIL $label (rc $rc, want $want): $out" | head -6; fi
}
# the bomb: a literal 120 days ahead of the real clock; the suite is green while the literal is still in the future
mkbomb() { # <name> <clock-reading command printing YYYY-MM-DD>
  local lit; lit="$(python3 -I -B -c 'import datetime;print(datetime.date.today()+datetime.timedelta(days=120))')"
  printf '#!/usr/bin/env bash\nnow="$(%s)"\n[[ "$now" < "%s" ]] || { echo "FAIL fixture expired %s, today $now"; exit 1; }\necho ok\n' "$2" "$lit" "$lit" >"$tmp/$1.sh"
}
mkbomb bomb-date "date -u +%F"
mkbomb bomb-date-local "date +%Y-%m-%d"
mkbomb bomb-pytoday "python3 -I -B -c 'import datetime;print(datetime.date.today())'"
mkbomb bomb-pynow "python3 -I -c 'import datetime;print(datetime.datetime.now(datetime.timezone.utc).date())'"
mkbomb bomb-pytime "python3 -c 'import time;print(time.strftime(\"%Y-%m-%d\", time.gmtime(time.time())))'"
mkbomb bomb-pyutcnow "python3 -W ignore -c 'import datetime;print(datetime.datetime.utcnow().date())'"
printf '#!/usr/bin/env bash\necho "FAIL red on any clock"; exit 1\n' >"$tmp/red.sh"
# pinned: reads the clock only through an injected env, like PROMOTION_TODAY
printf '#!/usr/bin/env bash\nnow="${FIXTURE_TODAY:-2026-12-01}"\n[[ "$now" < "2027-01-01" ]] || exit 1\necho ok\n' >"$tmp/pinned.sh"
# the bomb with a far (400 day) literal: the +30 horizon alone must not flag it, the +365 one must not either, so it is OK
printf '#!/usr/bin/env bash\n[[ "$(date -u +%%F)" < "2099-01-01" ]] || exit 1\necho ok\n' >"$tmp/far.sh"

for b in bomb-date bomb-date-local bomb-pytoday bomb-pynow bomb-pytime bomb-pyutcnow; do
  if bash "$tmp/$b.sh" >/dev/null 2>&1; then ok=$((ok + 1)); echo "ok   $b fixture is green on the real clock"; else failed=$((failed + 1)); echo "FAIL $b fixture is not green today"; fi
  chk "$b flips at +365 -> RED" 1 "$subject" --days 365 "$tmp/$b.sh"
  chk "$b still green at +30 (literal is 120 days out) -> GREEN" 0 "$subject" --days 30 "$tmp/$b.sh"
done
chk "a pinned suite is green on every shifted clock" 0 "$subject" --days 30,365 "$tmp/pinned.sh"
chk "a far literal is green at +365" 0 "$subject" --days 30,365 "$tmp/far.sh"
chk "a suite red on today's clock too is RED0, not a clock verdict" 0 "$subject" --days 30 "$tmp/red.sh"
red0out="$(bash "$subject" --days 30 "$tmp/red.sh" 2>&1)"
if grep -q '^RED0 ' <<<"$red0out"; then ok=$((ok + 1)); echo "ok   ... and it is labelled RED0"; else failed=$((failed + 1)); echo "FAIL RED0 label missing"; fi
printf '%s 30\n' "$tmp/bomb-date.sh" >"$tmp/capped.txt"; chk "a max-days cap skips the horizon past it" 0 "$subject" --days 30,365 --suites "$tmp/capped.txt"
printf '%s 400\n' "$tmp/bomb-date.sh" >"$tmp/capped2.txt"; chk "a cap past the horizon does not hide the bomb" 1 "$subject" --days 30,365 --suites "$tmp/capped2.txt"
printf '%s x\n' "$tmp/bomb-date.sh" >"$tmp/capped3.txt"; chk "a bad cap is a usage error" 2 "$subject" --suites "$tmp/capped3.txt"
chk "a missing suite is a FAIL" 1 "$subject" --days 30 "$tmp/nope.sh"
chk "bad --days is a usage error" 2 "$subject" --days x "$tmp/pinned.sh"
chk "no suites is a usage error" 2 "$subject" --suites "$tmp/none.txt"
printf '# list\n%s\n' "$tmp/pinned.sh" >"$tmp/list.txt"; chk "a --suites list is read" 0 "$subject" --suites "$tmp/list.txt"
printf '%s\n%s\n' "$tmp/pinned.sh" "$tmp/bomb-date.sh" >"$tmp/list2.txt"; chk "one bomb in a list fails the run" 1 "$subject" --days 365 --suites "$tmp/list2.txt"

# mutation: the shifted clock never reaches the suite (the offset the shims apply is forced to 0); every bomb must go GREEN
mut="$tmp/mut/forward-clock-check.sh"; mkdir -p "$tmp/mut"
sed 's/FAKE_CLOCK_OFFSET_DAYS="\$2"/FAKE_CLOCK_OFFSET_DAYS=0/' "$subject" >"$mut"  # MUT:no-shift
f0=$failed
if [[ "$(grep -c 'FAKE_CLOCK_OFFSET_DAYS=0' "$mut")" -eq 1 ]]; then ok=$((ok + 1)); echo "ok   mutation applied"; else failed=$((failed + 1)); echo "FAIL mutation not applied"; fi
for b in bomb-date bomb-pytoday bomb-pynow bomb-pytime; do chk "mutant (no shift) lets $b through" 0 "$mut" --days 365 "$tmp/$b.sh"; done
[[ $failed -eq $f0 ]] && echo "MUTATION-RED: no-shift"
echo "forward-clock-check-selftest: $ok ok, $failed failed"
[[ $failed -eq 0 ]]
