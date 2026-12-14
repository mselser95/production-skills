#!/usr/bin/env bash
# vuln-gate.sh -- judge a grype JSON report against an expiring allowlist.
#
#   vuln-gate.sh <grype-report.json> [allowlist.tsv]
#   vuln-gate.sh --check-allowlist [allowlist.tsv]     validate the allowlist only
#
# (The second form needs no scanner or network: `make vuln-gate` in check-fast
# runs it, so an expired or malformed entry breaks the build the day it expires,
# not only on the next push to main.)
#
# WHAT BLOCKS. A match is blocking when its severity is High or Critical AND it
# is actionable: a fix exists (fix.state == "fixed") or the vulnerability is on
# CISA's Known Exploited list (knownExploited non-empty, which grype reports).
# A High/Critical with no fix and no known exploitation is printed as a warning:
# blocking on it would only teach people to allowlist everything. A match whose
# id, or any related id (a CVE behind a GHSA), is in the allowlist is skipped.
#
# THE ALLOWLIST (default .vuln-allowlist.tsv at the repo root; absent = empty).
# Tab-separated, `#` comments and blank lines ignored, one entry per line:
#     <id>  <reason>  <expires YYYY-MM-DD>
# Every entry is validated on EVERY run, even with no findings, and each FAILS:
#   - not exactly three non-empty columns (a missing reason is a FAIL),
#   - an id that is not a plain advisory id (CVE-/GHSA-/GO-/OSV-..., no globs),
#   - an expiry that is not a real date,
#   - an expiry in the past (EXPIRED: fix the dependency or re-justify),
#   - an expiry more than 30 days from today (an exception is a loan, not a gift),
#   - a duplicate id.
# An entry that matches no current finding is only warned about: it is the
# reminder to delete it, not a reason to break the build.
#
# FAILS CLOSED on a report it cannot trust: not JSON, no .matches array, or a
# vulnerability database the scanner itself marked invalid. A scan that read
# nothing is not a clean scan.
#
# VULN_GATE_TODAY=YYYY-MM-DD overrides "today" (selftest only).
# See notes/fronts/security-vuln-scanning.md in the production-skills repo.
set -euo pipefail

report="${1:-}"; allow="${2:-.vuln-allowlist.tsv}"; only=0
if [[ "$report" == "--check-allowlist" ]]; then only=1; report=""; allow="${2:-.vuln-allowlist.tsv}"; fi
if [[ "$only" == 0 ]]; then
  [[ -n "$report" && -f "$report" ]] || { echo "usage: vuln-gate.sh <grype-report.json> [allowlist.tsv] | --check-allowlist [allowlist.tsv]" >&2; exit 2; }
fi
command -v jq >/dev/null || { echo "vuln-gate: jq is required" >&2; exit 2; }

today="${VULN_GATE_TODAY:-$(date -u +%F)}"
[[ "$today" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "vuln-gate: bad VULN_GATE_TODAY '$today'" >&2; exit 2; }
# GNU date takes -d, BSD date takes -v; both are tried, neither is assumed.
addays() { date -u -d "$1 +$2 days" +%F 2>/dev/null || date -u -j -v+"$2"d -f %F "$1" +%F; }
isdate() { local d; d=$(date -u -d "$1" +%F 2>/dev/null || date -u -j -f %F "$1" +%F 2>/dev/null) || return 1; [[ "$d" == "$1" ]]; }
limit=$(addays "$today" 30)

fail=0
bad() { echo "FAIL  allowlist: $1" >&2; fail=1; }

# --- 1. the report must be one we can trust --------------------------------
if [[ "$only" == 0 ]]; then
jq -e '(.matches | type) == "array"' "$report" >/dev/null 2>&1 \
  || { echo "FAIL  report: $report is not a grype JSON report with a .matches array" >&2; exit 1; }
if [[ "$(jq -r '.descriptor.db.status.valid // "missing"' "$report")" != "true" ]]; then
  echo "FAIL  report: the scanner marks its vulnerability database invalid or absent (.descriptor.db.status.valid)" >&2; exit 1
fi
fi

# --- 2. validate the allowlist ----------------------------------------------
allowed=" "
n=0
if [[ -f "$allow" ]]; then
  ln=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    ln=$((ln + 1))
    [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
    n=$((n + 1))
    IFS=$'\t' read -r id reason exp extra <<<"$line"
    where="$allow:$ln"
    if [[ -n "${extra:-}" || -z "${id:-}" || -z "${reason//[[:space:]]/}" || -z "${exp:-}" ]]; then
      bad "$where needs exactly: <id><TAB><reason><TAB><expires YYYY-MM-DD> (a reason is mandatory)"; continue
    fi
    [[ "$id" =~ ^(CVE|GHSA|GO|OSV|PYSEC|RUSTSEC)-[A-Za-z0-9-]+$ ]] || { bad "$where id '$id' is not a plain advisory id (no globs, no package names)"; continue; }
    isdate "$exp" || { bad "$where expiry '$exp' is not a real YYYY-MM-DD date"; continue; }
    if [[ "$exp" < "$today" ]]; then bad "$where $id EXPIRED on $exp (today $today): fix the dependency or re-justify with a new date"; continue; fi
    if [[ "$exp" > "$limit" ]]; then bad "$where $id expires $exp, more than 30 days out (latest allowed $limit)"; continue; fi
    [[ "$allowed" == *" $id "* ]] && { bad "$where duplicate id $id"; continue; }
    allowed="$allowed$id "
  done <"$allow"
fi

if [[ "$only" == 1 ]]; then
  echo "vuln-gate: allowlist $allow: $n entries (today $today)"
  [[ "$fail" == 0 ]] || exit 1
  exit 0
fi

# --- 3. judge the findings ---------------------------------------------------
# One TSV row per High/Critical match: ids (primary + related), severity, package, fix, kev.
rows=$(jq -r '.matches[]
  | select((.vulnerability.severity // "") | test("^(High|Critical)$"; "i"))
  | [ ([.vulnerability.id] + [.relatedVulnerabilities[]?.id] | join(",")),
      .vulnerability.severity,
      "\(.artifact.name)@\(.artifact.version)",
      (if .vulnerability.fix.state == "fixed" then "fixed in " + (.vulnerability.fix.versions | join("/")) else (.vulnerability.fix.state // "unknown") end),
      (if ((.vulnerability.knownExploited // []) | length) > 0 then "KEV" else "-" end) ] | @tsv' "$report")

blocking=0; matched=" "
while IFS=$'\t' read -r ids sev pkg fix kev; do
  [[ -n "$ids" ]] || continue
  skip=0
  IFS=, read -r -a idl <<<"$ids"
  for i in "${idl[@]}"; do
    if [[ "$allowed" == *" $i "* ]]; then skip=1; matched="$matched$i "; fi
  done
  [[ "$skip" == 1 ]] && continue
  if [[ "$fix" == fixed* || "$kev" == KEV ]]; then
    echo "BLOCK $sev $ids $pkg ($fix, $kev)" >&2; blocking=$((blocking + 1))
  else
    echo "warn  $sev $ids $pkg ($fix, $kev): no fix and not known-exploited, not blocking"
  fi
done <<<"$rows"

if [[ -f "$allow" ]]; then
  for i in $allowed; do [[ "$matched" == *" $i "* ]] || echo "warn  allowlist entry $i matches no current finding: delete it"; done
fi

total=$(jq '.matches | length' "$report")
echo "vuln-gate: $total matches, $blocking blocking, $n allowlist entries (today $today)"
[[ "$fail" == 0 && "$blocking" == 0 ]] || exit 1
