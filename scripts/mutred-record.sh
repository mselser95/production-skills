#!/usr/bin/env bash
# mutred-record.sh -- the ONE definition of the runtime mutation evidence (p603/p608). Sourced by scripts/run-suite.sh (local), scripts/run-once.sh
# (counts a run's output) and scripts/evidence-record.sh (the CI path), so the writers cannot drift. A suite prints one `MUTATION-RED: <name>` line per
# mutation case it PROVED red; the record is <dir>/mutred/<sha256 of the suite path>.rec with `suite`,`rc`,`red`,`digest` lines, which
# `scripts/mutation-proof-check.sh --evidence <dir>` reads. <dir> = SUITE_STAMP_DIR, else <git common dir>/suite-stamps (the stamp dir rule).
# MUTSECS (p650): the wall seconds a suite's run spent in its mutation cases, for scripts/mutation-evidence-readiness.sh (limit 5 s). METHOD: the suites print
# no timestamps and a MUTATION-RED line carries no timing field, so the rule is the documented fallback: `mutsecs = max(0, secs - baseline + 1)`, `secs` = the
# whole wall time of THIS run of the suite (whole seconds, measured by the caller around the run), `baseline` = the suite's row in
# benchmarks/mutation-free-secs.tsv (`suite<TAB>seconds`: its runtime measured WITHOUT mutation cases, whole seconds). It cannot undercount silently:
# secs is the whole run, so every second the mutations took is in it; the +1 covers the whole-second truncation of both clocks; and where nothing is measured
# (no baseline row, no secs, a cache HIT, a non-number) NO `mutsecs` line is written, which the readiness script reads as NOT-READY. An overcount (load,
# preflight, a baseline that is too small) only delays READY. The baseline file is data a human measures; this script never invents a row.
# provenance: candidate; ttl: 2027-06-30; pinning: false
mutred_count() { local n; n=$(grep -c '^MUTATION-RED: [^ ]' "$1" 2>/dev/null || true); printf '%s\n' "${n:-0}"; } # FILE -> the number of proven-red lines
mutred_dir() { printf '%s\n' "${SUITE_STAMP_DIR:-$(git rev-parse --git-common-dir 2>/dev/null)/suite-stamps}/mutred"; }
mutred_mutsecs() { # SUITE SECS -> mutsecs on stdout, or nothing (unmeasured) when SECS or the suite's baseline row is not a whole number
  local f=${MUTRED_BASELINE:-benchmarks/mutation-free-secs.tsv} b m
  [[ "${2:-}" =~ ^[0-9]+$ && -r "$f" ]] || return 0
  b=$(awk -F'\t' -v s="$1" '!/^#/ && $1==s {print $2; exit}' "$f")
  [[ "$b" =~ ^[0-9]+$ ]] || return 0
  m=$(( $2 - b + 1 )); (( m < 0 )) && m=0
  printf '%s\n' "$m"
}
mutred_write() { # SUITE RC RED DIGEST [SECS]: the record, atomically; a count that is not a number is never written; SECS (whole run seconds) adds `secs` and `mutsecs` when measurable
  local s=$1 rc=$2 red=$3 dg=${4:-} secs=${5:-} d k ms extra=""
  [[ "$red" =~ ^[0-9]+$ ]] || return 1
  if [[ "$secs" =~ ^[0-9]+$ ]]; then
    extra=$(printf 'secs\t%s\n' "$secs"); ms=$(mutred_mutsecs "$s" "$secs")
    [[ -z "$ms" ]] || extra+=$(printf '\nmutsecs\t%s' "$ms")
    extra+=$'\n'
  fi
  d=$(mutred_dir); k=$(printf '%s' "$s" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1)
  mkdir -p "$d" 2>/dev/null || return 1
  printf 'suite\t%s\nrc\t%s\nred\t%s\ndigest\t%s\n%s' "$s" "$rc" "$red" "$dg" "$extra" >"$d/$k.rec.$$" && mv -f "$d/$k.rec.$$" "$d/$k.rec"
}
