#!/usr/bin/env bash
# run-suite.sh <suite> -- run ONE selftest suite and stamp the outcome (scripts/suite-stamp.sh) for the pre-push guard's PREPUSH_HEAVY=ok.
# The suite's output and exit status pass through unchanged; the stamp (pass or fail) is keyed by the suite's input digest.
# A stamp is never written for a suite that was not run to its end (a signal or timeout before the exit leaves the OLD stamp, which then
# reads stale or missing -- never valid). `make suite S=<suite>` calls this.
# provenance: candidate; ttl: 2027-03-13; pinning: true
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 2
s=${1:-}
[[ -n "$s" && -f "$s" ]] || { echo "usage: scripts/run-suite.sh <suite file, repo-relative>" >&2; exit 2; }
d=$(bash scripts/suite-stamp.sh digest "$s") || exit 2   # BEFORE the run: an edit made while it runs must not be stamped as tested
c=$(bash scripts/suite-stamp.sh anchor "$s") || exit 2     # HEAD the stamp is anchored to (empty when the inputs were dirty: no upstream carry)
# shellcheck source=private-gocache.sh
if [[ -r scripts/private-gocache.sh ]]; then . scripts/private-gocache.sh; else pgc_enter() { :; }; pgc_leave() { :; }; fi   # a fixture repo (suite-stamp-selftest) copies only this file + suite-stamp.sh; gocache-hygiene-selftest (C) fails a real checkout without the helper
pgc_enter || exit 2   # p225: the suite builds Go in temp trees; its cache is private and removed below, the shared one is never written
# the suite's own case count rides on the stamp (prepush-guard.sh reads it for the mutation-baseline row check, so nothing runs twice); the
# output passes through unchanged, and the count is the very expression mutation-baseline.sh / run-once.sh use
out=$(mktemp "${TMPDIR:-/tmp}/run-suite.XXXXXX") || exit 2
bash "$s" | tee "$out"; rc=${PIPESTATUS[0]}
pgc_leave
# RUNTIME mutation evidence (p603): the suite prints one `MUTATION-RED: <name>` line per mutation case it PROVED red. Count them into a record next to the
# stamps (<stamp dir>/mutred/<sha of suite>.rec) for `mutation-proof-check.sh --evidence`; nothing is run twice. Same stamp dir rule as suite-stamp.sh.
mr_dir=${SUITE_STAMP_DIR:-$(git rev-parse --git-common-dir 2>/dev/null)/suite-stamps}/mutred
mr_n=$(grep -c '^MUTATION-RED: [^ ]' "$out" || true)
mr_k=$(printf '%s' "$s" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1)
if mkdir -p "$mr_dir" 2>/dev/null; then
  printf 'suite\t%s\nrc\t%s\nred\t%s\ndigest\t%s\n' "$s" "$rc" "${mr_n:-0}" "$d" >"$mr_dir/$mr_k.rec.$$" && mv -f "$mr_dir/$mr_k.rec.$$" "$mr_dir/$mr_k.rec"
fi
cnt=$(grep -oE '[0-9]+ (ok|case)' "$out" | tail -1 | grep -oE '^[0-9]+' || true); rm -f "$out"
(( rc == 0 )) || cnt=""
bash scripts/suite-stamp.sh write "$s" "$rc" "$d" "$c" "$cnt" || { echo "run-suite: the suite exited $rc but its stamp could not be written" >&2; exit 2; }
exit "$rc"
