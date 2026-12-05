#!/usr/bin/env bash
# selftest-budget.sh -- the 15 s budget gate over the selftest weight table. A pure function of its input files: no timing, no env.
#   1. every weight row weighs 15 s or less, unless its suite is in the over-budget ledger;
#   2. the weight table covers EXACTLY the suites that exist (`evidence-record.sh --list suites`, or --suites FILE): zero suites,
#      a suite with no row, or a row for no suite FAILS; a duplicate weight row is malformed (exit 2);
#   3. the ledger date is an EXPIRY: before today is EXPIRED, more than 60 days ahead is refused (no permanent waivers); a row whose
#      suite now weighs 15 s or less (or has no weight row) is STALE: the ledger only shrinks;
#   4. --base-ledger FILE (the workflow passes the base branch's copy): any ledger row whose suite is not in it FAILS. "New suite" is
#      not decidable here, so a new heavy suite needs a split, not a waiver;
#   5. --measured FILE (a run-once results file of a `--run selftests`, the file selftest-weights.sh reads: 14 tab columns, column 1
#      `v3`, column 2 `selftest:<suite>`, column 5 the duration in ms; the last line of a suite wins): a suite MEASURED over 15 s with
#      no ledger row FAILS, and so does one measured over 2x its weight AND at least weight + 5 s (an absolute floor against CI noise).
# Usage: scripts/selftest-budget.sh [--ci] [--bootstrap] [--measured F] [--cache-hits F] [--base-weights F] [--base-ledger F] [--suites F] [--today YYYY-MM-DD] [WEIGHTS LEDGER]
#   (defaults: benchmarks/selftest-weights.tsv benchmarks/selftest-over-budget.tsv, today = UTC date)
#   6. --ci (what CI calls, alone): requires --measured, --base-ledger and --suites and REFUSES --today (exit 2).
#   7. --measured with zero parsed lines (another format, e.g. v4), or with no line for a listed suite: exit 2, never ok.
#   8. with --base-ledger a row whose expiry is LATER than the base's is LEDGER EXTENDED: an expiry only stays or moves earlier.
#   9. --cache-hits F (required under --ci, may be empty; rows `v1<TAB>suite<TAB>key<TAB>run<TAB>mode`, the file beside results.tsv): a suite
#      listed there did not run, so it is exempt from the measured-time requirement only (never from weight/ledger); a suite both measured
#      and hit, a malformed row, or a suite neither measured nor hit: exit 2.
#  10. --bootstrap (needs --base-ledger, which must then hold no rows): the first landing, every ledger row counts as new and is printed BOOTSTRAP.
#      Without it an empty base makes every row LEDGER GREW.
#  11. --base-weights F (the base branch's selftest-weights.tsv; required under --ci): a cache-hit suite whose weight is LOWER than the base's
#      must be measured in this run (WEIGHT LOWERED WITHOUT A MEASUREMENT), and a hit suite absent from the base weights is new and must be
#      measured too (NEW SUITE WITHOUT A MEASUREMENT), except under --bootstrap with an empty base weights. Raising a weight is allowed.
#  12. a duplicate row in --base-ledger or --base-weights, or a base that is the SAME FILE as the current one: exit 2.
# Exit: 0 ok, 1 a finding, 2 usage or a malformed file. One line per finding.
# provenance: candidate; ttl: 2027-03-03
set -uo pipefail
abs() { case "$1" in /*) printf '%s' "$1";; *) printf '%s/%s' "$PWD" "$1";; esac; }
measured=""; base=""; suites=""; today=""; today_set=0; ci=0; hits=""; bootstrap=0; bweights=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ci) ci=1; shift;;
    --bootstrap) bootstrap=1; shift;;
    --measured|--base-ledger|--suites|--today|--cache-hits|--base-weights)
      [[ $# -ge 2 && -n "$2" ]] || { echo "selftest-budget: $1 needs a value" >&2; exit 2; }
      case "$1" in --measured) measured=$(abs "$2");; --base-ledger) base=$(abs "$2");; --suites) suites=$(abs "$2");; --today) today="$2"; today_set=1;; --cache-hits) hits=$(abs "$2");; --base-weights) bweights=$(abs "$2");; esac
      shift 2;;
    --) shift; break;;
    -*) echo "selftest-budget: unknown option: $1" >&2; exit 2;;
    *) break;;
  esac
done
if [[ "$ci" == 1 ]]; then
  [[ "$today_set" == 0 ]] || { echo "selftest-budget: --ci refuses --today (CI uses the real date)" >&2; exit 2; }
  [[ -n "$measured" ]] || { echo "selftest-budget: --ci requires --measured" >&2; exit 2; }
  [[ -n "$base" ]] || { echo "selftest-budget: --ci requires --base-ledger" >&2; exit 2; }
  [[ -n "$suites" ]] || { echo "selftest-budget: --ci requires --suites" >&2; exit 2; }
  [[ -n "$hits" ]] || { echo "selftest-budget: --ci requires --cache-hits" >&2; exit 2; }
  [[ -n "$bweights" ]] || { echo "selftest-budget: --ci requires --base-weights" >&2; exit 2; }
fi
[[ "$bootstrap" == 0 || -n "$base" ]] || { echo "selftest-budget: --bootstrap requires --base-ledger" >&2; exit 2; }
[[ $# -eq 0 || $# -eq 2 ]] || { echo "selftest-budget: usage: selftest-budget.sh [--ci] [--bootstrap] [--measured F] [--cache-hits F] [--base-weights F] [--base-ledger F] [--suites F] [--today D] [WEIGHTS LEDGER]" >&2; exit 2; }
if [[ $# -eq 2 ]]; then weights=$(abs "$1"); ledger=$(abs "$2"); fi
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2
weights="${weights:-benchmarks/selftest-weights.tsv}"; ledger="${ledger:-benchmarks/selftest-over-budget.tsv}"
[[ -n "$today" ]] || today=$(date -u +%Y-%m-%d)
[[ "$today" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "selftest-budget: --today wants YYYY-MM-DD" >&2; exit 2; }
for f in "$weights" "$ledger" ${measured:+"$measured"} ${base:+"$base"} ${suites:+"$suites"} ${hits:+"$hits"} ${bweights:+"$bweights"}; do
  [[ -f "$f" ]] || { echo "selftest-budget: missing file: $f" >&2; exit 2; }
done
[[ -z "$base" || ! "$base" -ef "$ledger" ]] || { echo "selftest-budget: base and current are the same file: $ledger" >&2; exit 2; }
[[ -z "$bweights" || ! "$bweights" -ef "$weights" ]] || { echo "selftest-budget: base and current are the same file: $weights" >&2; exit 2; }
if [[ "$bootstrap" == 1 ]] && grep -qv '^[[:space:]]*\(#\|$\)' "$base"; then echo "selftest-budget: --bootstrap needs an empty base ledger" >&2; exit 2; fi
if [[ -z "$suites" ]]; then
  suites=$(mktemp "${TMPDIR:-/tmp}/selftest-budget.XXXXXX") || exit 2
  trap 'rm -f "$suites"' EXIT
  bash scripts/evidence-record.sh --list suites > "$suites" || { echo "selftest-budget: the suite list does not resolve" >&2; exit 2; }
fi
awk -F'\t' -v ledger="$ledger" -v base="$base" -v measured="$measured" -v suites="$suites" -v hits="$hits" -v bweights="$bweights" -v bootstrap="$bootstrap" -v today="$today" -v wf="$weights" '
  function bad(m) { print "selftest-budget: malformed: " m; err = 1 }
  function days(s,   y, m, d, a, lim, leap) { y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
    if (m < 1 || m > 12 || d < 1) return -1
    leap = (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)); lim = substr("312831303130313130313031", 2 * m - 1, 2) + 0; if (m == 2 && leap) lim = 29
    if (d > lim) return -1
    if (m <= 2) y--
    a = int(y / 400) * 400; return (y - a) * 365 + int((y - a) / 4) - int((y - a) / 100) + int(((m + 9) % 12 * 153 + 2) / 5) + d + int(a / 400) * 146097 }
  function blank(l) { return l ~ /^[[:space:]]*(#|$)/ }
  BEGIN {
    td = days(today)
    if (td < 0) { bad("--today " today " is not a real date") }
    while ((getline l < ledger) > 0) { if (blank(l)) continue
      n = split(l, f, "\t")
      if (n != 3 || f[1] == "" || f[2] !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ || days(f[2]) < 0 || f[3] == "") { bad(ledger ": want suite<TAB>YYYY-MM-DD<TAB>plan: " l); continue }
      if (f[1] in led) { bad(ledger ": duplicate " f[1]); continue }
      led[f[1]] = days(f[2]); lexp[f[1]] = f[2]; lorder[++nl] = f[1] }
    if (bweights != "") while ((getline l < bweights) > 0) { if (blank(l)) continue
      n = split(l, f, "\t")
      if (n != 2 || f[1] == "" || f[2] !~ /^[0-9]+$/) { bad(bweights ": want suite<TAB>seconds: " l); continue }
      if (f[1] in bw) { bad(bweights ": duplicate " f[1]); continue }
      bw[f[1]] = f[2] + 0; nbw++ }
    if (hits != "") while ((getline l < hits) > 0) { if (blank(l)) continue
      n = split(l, f, "\t")
      if (n != 5 || f[1] != "v1" || f[2] == "") { bad(hits ": want v1<TAB>suite<TAB>key<TAB>run<TAB>mode: " l); continue }
      hit[f[2]] = 1; nh++ }
    if (base != "") while ((getline l < base) > 0) { if (blank(l)) continue; split(l, f, "\t"); if (f[1] in inbase) { bad(base ": duplicate " f[1]); continue }; inbase[f[1]] = 1; bexp[f[1]] = f[2]; bd[f[1]] = days(f[2]) }
    while ((getline l < suites) > 0) { if (l != "") { exist[l] = 1; sorder[++ns] = l } }
    if (measured != "") while ((getline l < measured) > 0) {
      n = split(l, f, "\t")
      if (n != 14 || f[1] != "v3" || f[2] !~ /^selftest:/ || f[5] !~ /^[0-9]+$/) continue
      ms[substr(f[2], 10)] = f[5] + 0; nm++ }
    if (measured != "") for (h in hit) if (h in ms) bad(hits ": " h " is both measured and a cache hit")
    if (measured != "" && nm == 0 && nh == 0) bad(measured ": no v3 selftest line parsed (want 14 tab columns, v3, selftest:<suite>, ms in column 5)")
    if (measured != "" && (nm > 0 || nh > 0)) for (i = 1; i <= ns; i++) if (!(sorder[i] in ms) && !(sorder[i] in hit)) bad(measured ": no measurement for suite " sorder[i])
  }
  { if (blank($0)) next
    if (NF != 2 || $1 == "" || $2 !~ /^[0-9]+$/) { bad(wf ":" FNR ": want suite<TAB>seconds"); next }
    if ($1 in w) { bad(wf ":" FNR ": duplicate weight row " $1); next }
    w[$1] = $2 + 0; worder[++n_w] = $1 }
  END {
    if (err) exit 2
    if (n_w == 0) { print "selftest-budget: EMPTY WEIGHTS: no suite has a weight row"; fail = 1 }
    for (i = 1; i <= ns; i++) if (!(sorder[i] in w)) { print "selftest-budget: MISSING WEIGHT ROW: " sorder[i]; fail = 1 }
    for (i = 1; i <= n_w; i++) if (!(worder[i] in exist)) { print "selftest-budget: UNKNOWN SUITE: " worder[i] " has a weight row and is not a suite"; fail = 1 }
    for (i = 1; i <= n_w; i++) { s = worder[i]
      if (w[s] > 15) { if (s in led) held++; else { print "selftest-budget: OVER BUDGET: " s " weighs " w[s] " s (limit 15) and is not in the ledger"; fail = 1 } } }
    if (bweights != "") for (i = 1; i <= n_w; i++) { s = worder[i]; if (!(s in hit) || (s in ms)) continue
      if (s in bw) { if (w[s] < bw[s]) { print "selftest-budget: WEIGHT LOWERED WITHOUT A MEASUREMENT: " s " " bw[s] "\342\206\222" w[s] " s"; fail = 1 } }
      else if (!(nbw == 0 && bootstrap == 1)) { print "selftest-budget: NEW SUITE WITHOUT A MEASUREMENT: " s " is a cache hit and absent from the base weights"; fail = 1 } }
    for (i = 1; i <= nl; i++) { s = lorder[i]
      if (!(s in w)) { print "selftest-budget: STALE LEDGER: " s " has no weight row"; fail = 1 }
      else if (w[s] <= 15) { print "selftest-budget: STALE LEDGER: " s " now weighs " w[s] " s (15 or less): remove its row"; fail = 1 }
      if (led[s] < td) { print "selftest-budget: EXPIRED: " s " ledger date " lexp[s] " is before " today; fail = 1 }
      else if (led[s] > td + 60) { print "selftest-budget: DATE TOO FAR: " s " ledger date " lexp[s] " is more than 60 days after " today; fail = 1 }
      if (base != "" && (s in inbase) && led[s] > bd[s]) { print "selftest-budget: LEDGER EXTENDED: " s " expiry " lexp[s] " is later than the base ledger expiry " bexp[s]; fail = 1 }
      if (base != "" && !(s in inbase) && bootstrap == 1) print "selftest-budget: BOOTSTRAP: " s " allowed as new (empty base ledger)"
      else if (base != "" && !(s in inbase)) { print "selftest-budget: LEDGER GREW: " s " is not in the base ledger (a new heavy suite needs a split, not a waiver)"; fail = 1 } }
    for (i = 1; i <= n_w; i++) { s = worder[i]; if (!(s in ms)) continue
      if (ms[s] > 15000 && !(s in led)) { print "selftest-budget: MEASURED OVER BUDGET: " s " took " ms[s] " ms (limit 15000) and is not in the ledger"; fail = 1 }
      if (ms[s] > 2000 * w[s] && ms[s] >= 1000 * (w[s] + 5)) { print "selftest-budget: WEIGHT IS A LIE: " s " took " ms[s] " ms, over 2x its weight of " w[s] " s and at least 5 s above it"; fail = 1 } }
    if (fail) exit 1
    print "selftest-budget: ok (" n_w " suites, " held + 0 " in the ledger)" }' "$weights"
