#!/usr/bin/env bash
# private-gocache.sh -- SOURCED by the suite runners (run-suite.sh, evidence-record.sh's suite_step). Gives ONE suite run a PRIVATE Go build
# cache, so a suite that builds or tests Go in a fresh mktemp tree never writes into the user's shared ~/Library/Caches/go-build.
# provenance: candidate; ttl: 2027-06-15; pinning: true
#
# WHY (p225, measured 2026-12-15): the user's shared go-build cache reached 51 GB, almost all of it written in the last hours, while Go
# trims only entries unused for 5 days. A suite compiles a module copy in a new temp dir on every run; without -trimpath the package's
# directory is part of its compile action ID, so every run writes NEW entries that no later run can read (a cold run of
# _shared/probes/integration-lane-selftest.sh writes 68 MB; see scripts/tests/gocache-hygiene-selftest.sh for the measured run 1 / run 2).
# The suites are many and new ones appear, so the guarantee lives in the RUNNER, one place, not in each suite:
#   pgc_enter    GOCACHE := a fresh 0700 directory under ${TMPDIR:-/tmp}; PGC_DIR remembers it. A GOCACHE the caller exported
#                is kept only when CI is set (a CI runner is a throwaway VM whose setup-go cache is the speed lever, not the user's disk) or
#                PGC_KEEP=1 (the caller deliberately shares one cache, e.g. a per-suite persistent one under its scratch).
#   pgc_leave    removes PGC_DIR (the whole private cache) and restores the caller's GOCACHE (or unsets it).
# The shared cache is never written to and never deleted from: this file only creates and removes a directory it made itself.
PGC_DIR=""; PGC_PREV_SET=0; PGC_PREV=""
pgc_enter() {
  PGC_DIR=""
  if [[ -n "${CI:-}" || "${PGC_KEEP:-}" == 1 ]]; then return 0; fi
  PGC_DIR=$(mktemp -d "${TMPDIR:-/tmp}/gocache.XXXXXX" 2>/dev/null) || { PGC_DIR=""; echo "private-gocache: cannot create a private GOCACHE under ${TMPDIR:-/tmp}" >&2; return 2; }
  chmod 700 "$PGC_DIR"
  if [[ -n "${GOCACHE+x}" ]]; then PGC_PREV_SET=1; PGC_PREV=$GOCACHE; else PGC_PREV_SET=0; PGC_PREV=""; fi
  export GOCACHE="$PGC_DIR"
}
pgc_leave() {
  [[ -n "$PGC_DIR" ]] || return 0
  # go marks its cache files read-only; make the tree writable before rm, or the removal leaves it behind
  chmod -R u+w "$PGC_DIR" 2>/dev/null; rm -rf "$PGC_DIR"
  if (( PGC_PREV_SET )); then export GOCACHE="$PGC_PREV"; else unset GOCACHE; fi
  PGC_DIR=""
}
