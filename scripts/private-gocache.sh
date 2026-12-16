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
#   GOTMPDIR (p273): PGC_DIR also holds a private 0700 "tmp" dir exported as GOTMPDIR. go puts its per-invocation WORK dir (go-build<N>, 400-800 MB)
#                there; a go child killed by SIGKILL (suite timeout, hang guard) cannot clean it, and it used to pile up in the user's TMPDIR (5 -> 19 GB in
#                a day). Inside PGC_DIR it dies with the directory. pgc_enter also traps EXIT/INT/TERM -> pgc_leave (chained with any trap already set), so
#                a runner killed by a signal or a timeout removes it too; a SIGKILLed runner is the one case no trap can cover.
# The shared cache is never written to and never deleted from: this file only creates and removes a directory it made itself.
PGC_DIR=""; PGC_PREV_SET=0; PGC_PREV=""; PGC_PREV_TMP_SET=0; PGC_PREV_TMP=""
_pgc_chain() { # SIG: install pgc_leave on SIG, keeping the trap the caller already had (run after ours)
  local sig=$1 old; old=$(trap -p "$sig"); old=${old#trap -- \'}; old=${old%\' "$sig"}
  case "$old" in *pgc_leave*|*_pgc_sig*) return 0 ;; esac
  # shellcheck disable=SC2064  # expanding $old NOW is the point: the earlier trap text is chained
  if [[ "$sig" == EXIT ]]; then trap "pgc_leave; $old" EXIT; else trap "_pgc_sig $sig; $old" "$sig"; fi
}
_pgc_sig() { pgc_leave; case "$1" in INT) exit 130 ;; *) exit 143 ;; esac; }
pgc_enter() {
  PGC_DIR=""
  if [[ -n "${CI:-}" || "${PGC_KEEP:-}" == 1 ]]; then return 0; fi
  PGC_DIR=$(mktemp -d "${TMPDIR:-/tmp}/gocache.XXXXXX" 2>/dev/null) || { PGC_DIR=""; echo "private-gocache: cannot create a private GOCACHE under ${TMPDIR:-/tmp}" >&2; return 2; }
  chmod 700 "$PGC_DIR"
  if [[ -n "${GOCACHE+x}" ]]; then PGC_PREV_SET=1; PGC_PREV=$GOCACHE; else PGC_PREV_SET=0; PGC_PREV=""; fi
  export GOCACHE="$PGC_DIR"
  mkdir -m 700 "$PGC_DIR/tmp" || { rm -rf "$PGC_DIR"; PGC_DIR=""; return 2; }
  if [[ -n "${GOTMPDIR+x}" ]]; then PGC_PREV_TMP_SET=1; PGC_PREV_TMP=$GOTMPDIR; else PGC_PREV_TMP_SET=0; PGC_PREV_TMP=""; fi
  export GOTMPDIR="$PGC_DIR/tmp"
  _pgc_chain EXIT; _pgc_chain INT; _pgc_chain TERM
}
pgc_leave() {
  [[ -n "$PGC_DIR" ]] || return 0
  # go marks its cache files read-only; make the tree writable before rm, or the removal leaves it behind
  chmod -R u+w "$PGC_DIR" 2>/dev/null; rm -rf "$PGC_DIR"
  if (( PGC_PREV_SET )); then export GOCACHE="$PGC_PREV"; else unset GOCACHE; fi
  if (( PGC_PREV_TMP_SET )); then export GOTMPDIR="$PGC_PREV_TMP"; else unset GOTMPDIR; fi
  PGC_DIR=""
}
