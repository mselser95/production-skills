#!/usr/bin/env bash
# service-cpp-b-selftest.sh -- part b of the service-cpp selftest: every rule part a does not own (the ownership table of the core lists them).
# The engine and the ownership table (one owner per rule, checked in every part) are service-cpp-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
sj_user_only="${SELFTEST_ONLY:-}"  # the core assigns SELFTEST_ONLY itself when a part is set
. "$HERE/service-cpp-selftest-core.sh"
core_rc=$?
# MUTATION CASES (skipped when the caller narrowed the run with SELFTEST_ONLY): one planted change per COPY of service-cpp-check.sh. The copy is staged
# in the case's own root ($mt/m-<name>) and the core runs it (SELFTEST_CHECK) restricted to the owning rule's cases, so no relative path
# reaches another copy. The anchor must hit exactly once, the mutant must differ from the original and pass `bash -n` (else FAIL). The
# real check must give EXACTLY <real-want> and the mutant EXACTLY <mut-want>: "rc=N" plus the core's FAIL / summary lines, measured by
# running it; a crash or any other text is not RED.
if [[ -z "$sj_user_only" ]]; then
  mt="$(mktemp -d "${TMPDIR:-/tmp}/service-cpp-mut.XXXXXX")" || exit 1
  trap 'rm -rf "$mt"; cleanup' EXIT
  mbad=0
  mverdict() { # check-copy rule -> "rc=N" + the FAIL lines (cut to 150 chars) and the summary line
    local o rc
    o="$(SELFTEST_ONLY="^$2 " SELFTEST_CHECK="$1" bash "$HERE/service-cpp-selftest-core.sh" 2>&1)"; rc=$?
    printf 'rc=%s\n%s' "$rc" "$(printf '%s\n' "$o" | grep -E '^(FAIL |service-cpp-selftest: )' | cut -c1-150)"
  }
  mutant() { # name rule old new real-want mut-want
    local md="$mt/m-$1" r m
    mkdir -p "$md/real" "$md/mut"
    cp "$MOD/scripts/service-cpp-check.sh" "$md/real/check.sh"; cp "$MOD/scripts/service-cpp-check.sh" "$md/mut/check.sh"
    if ! OLD="$3" NEW="$4" F="$md/mut/check.sh" python3 -I -B -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(f,"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$md/real/check.sh" "$md/mut/check.sh"; then
      echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)" >&2; mbad=$((mbad+1)); return 0
    fi
    # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
    bash -n "$md/mut/check.sh" 2>/dev/null || { echo "FAIL [mutation $1]: the mutant does not parse" >&2; mbad=$((mbad+1)); return 0; }
    chmod +x "$md/real/check.sh" "$md/mut/check.sh"
    r="$(mverdict "$md/real/check.sh" "$2")"; m="$(mverdict "$md/mut/check.sh" "$2")"
    if [[ "$r" == "$5" && "$m" == "$6" ]]; then echo "MUTATION-RED: $1"
    else echo "FAIL [mutation $1 not RED]: real='$r' want '$5'; mutant='$m' want '$6'" >&2; mbad=$((mbad+1)); fi
  }
  # 1. a schedule is allowed in the workflow
  mutant workflow-paths-schedule-allowed workflow-paths 'if re.search(r"^\s*schedule:|\bcron:", WF, re.M):' 'if False:' "rc=0
service-cpp-selftest: 12 ok, 0 failed" \
    "rc=1
FAIL a schedule stayed green or lost its message (workflow-paths / defines a schedule): service-cpp-check: ok
service-cpp-selftest: 11 ok, 1 failed"
  # 2. the core may hold mutable state
  mutant zones-core-mutable-allowed zones 'if z == "core" and re.search(' 'if False and re.search(' "rc=0
service-cpp-selftest: 9 ok, 0 failed" \
    "rc=1
FAIL the core holds mutable state stayed green or lost its message (zones / holds mutable state): service-cpp-check: ok
FAIL a virtual in the core stayed green or lost its message (zones / holds mutable state, a lock): service-cpp-check: ok
service-cpp-selftest: 7 ok, 2 failed"
  # 3. self-count no longer requires the end markers
  mutant crash-self-count-markers-dropped crash 'if r != "self-count" and r not in RAN_END:' 'if False:' "rc=0
service-cpp-selftest: 2 ok, 0 failed" \
    "rc=1
FAIL crash: a crashing rule is not one named finding plus self-count: FAIL files: internal error: ValueError: boom
FAIL gate-copy: gates/unit-check.sh differs from scripts/service-cpp-check.sh
service-cpp-selftest: 1 ok, 1 failed"

  rm -rf "$mt"; trap cleanup EXIT
  (( mbad == 0 )) || { echo "service-cpp-selftest: $mbad mutation case(s) FAIL" >&2; exit 1; }
fi
[ "$core_rc" -eq 0 ]
