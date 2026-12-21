#!/usr/bin/env bash
# mutred-record.sh -- the ONE definition of the runtime mutation evidence (p603/p608). Sourced by scripts/run-suite.sh (local), scripts/run-once.sh
# (counts a run's output) and scripts/evidence-record.sh (the CI path), so the writers cannot drift. A suite prints one `MUTATION-RED: <name>` line per
# mutation case it PROVED red; the record is <dir>/mutred/<sha256 of the suite path>.rec with `suite`,`rc`,`red`,`digest` lines, which
# `scripts/mutation-proof-check.sh --evidence <dir>` reads. <dir> = SUITE_STAMP_DIR, else <git common dir>/suite-stamps (the stamp dir rule).
# provenance: candidate; ttl: 2027-06-30; pinning: false
mutred_count() { local n; n=$(grep -c '^MUTATION-RED: [^ ]' "$1" 2>/dev/null || true); printf '%s\n' "${n:-0}"; } # FILE -> the number of proven-red lines
mutred_dir() { printf '%s\n' "${SUITE_STAMP_DIR:-$(git rev-parse --git-common-dir 2>/dev/null)/suite-stamps}/mutred"; }
mutred_write() { # SUITE RC RED DIGEST: the record, atomically; a count that is not a number is never written
  local s=$1 rc=$2 red=$3 dg=${4:-} d k
  [[ "$red" =~ ^[0-9]+$ ]] || return 1
  d=$(mutred_dir); k=$(printf '%s' "$s" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1)
  mkdir -p "$d" 2>/dev/null || return 1
  printf 'suite\t%s\nrc\t%s\nred\t%s\ndigest\t%s\n' "$s" "$rc" "$red" "$dg" >"$d/$k.rec.$$" && mv -f "$d/$k.rec.$$" "$d/$k.rec"
}
