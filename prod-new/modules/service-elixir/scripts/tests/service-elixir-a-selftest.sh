#!/usr/bin/env bash
# service-elixir-a-selftest.sh -- part a of the service-elixir selftest (the rules the #own table of service-elixir-selftest-core.sh gives part a).
# The engine and the ownership table (one owner per rule, checked in every part) are service-elixir-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
sj_user_only="${SELFTEST_ONLY:-}"  # the core assigns SELFTEST_ONLY itself when a part is set
. "$HERE/service-elixir-selftest-core.sh"
core_rc=$?
# MUTATION CASES (skipped when the caller narrowed the run with SELFTEST_ONLY): one planted change per COPY of service-elixir-check.sh. The copy is staged
# in the case's own root ($mt/m-<name>) and the core runs it (SELFTEST_CHECK) restricted to the owning rule's cases, so no relative path
# reaches another copy. The anchor must hit exactly once, the mutant must differ from the original and pass `bash -n` (else FAIL). The
# real check must give EXACTLY <real-want> and the mutant EXACTLY <mut-want>: "rc=N" plus the core's FAIL / summary lines, measured by
# running it; a crash or any other text is not RED.
if [[ -z "$sj_user_only" ]]; then
  mt="$(mktemp -d "${TMPDIR:-/tmp}/service-elixir-mut.XXXXXX")" || exit 1
  trap 'rm -rf "$mt"; cleanup' EXIT
  mverdict() { # check-copy rule -> "rc=N" + the FAIL lines (cut to 150 chars) and the summary line
    local o rc
    o="$(SELFTEST_ONLY="^$2 " SELFTEST_CHECK="$1" bash "$HERE/service-elixir-selftest-core.sh" 2>&1)"; rc=$?
    printf 'rc=%s\n%s' "$rc" "$(printf '%s\n' "$o" | grep -E '^(FAIL |service-elixir-selftest: )' | cut -c1-150)"
  }
  mutant_run() { # name rule old new real-want mut-want
    local md="$mt/m-$1" r m
    mkdir -p "$md/real" "$md/mut"
    cp "$MOD/scripts/service-elixir-check.sh" "$md/real/check.sh"; cp "$MOD/scripts/service-elixir-check.sh" "$md/mut/check.sh"
    if ! OLD="$3" NEW="$4" F="$md/mut/check.sh" python3 -I -B -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(f,"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$md/real/check.sh" "$md/mut/check.sh"; then
      echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)" >&2; echo x >>"$mt/fails"; return 0
    fi
    # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
    bash -n "$md/mut/check.sh" 2>/dev/null || { echo "FAIL [mutation $1]: the mutant does not parse" >&2; echo x >>"$mt/fails"; return 0; }
    chmod +x "$md/real/check.sh" "$md/mut/check.sh"
    # the real and the mutant verdict are independent runs of the core (each in its own scratch root): side by side
    mverdict "$md/real/check.sh" "$2" >"$md/r.out" & local rp=$!
    mverdict "$md/mut/check.sh" "$2" >"$md/m.out" & local mp=$!
    wait "$rp" "$mp"; r="$(cat "$md/r.out")"; m="$(cat "$md/m.out")"
    if [[ "$r" == "$5" && "$m" == "$6" ]]; then echo "MUTATION-RED: $1"
    else echo "FAIL [mutation $1 not RED]: real='$r' want '$5'; mutant='$m' want '$6'" >&2; echo x >>"$mt/fails"; fi
  }
  # The three mutants are independent (own copy, own rule, own scratch root): they run as background jobs with one output file each, replayed in call order below.
  mn=0; mpids=()
  mutant() { mn=$((mn+1)); mutant_run "$@" >"$mt/o.$mn" 2>"$mt/e.$mn" & mpids[mn]=$!; }
  # 1. self-count no longer requires the end markers
  mutant crash-self-count-markers-dropped crash 'if r != "self-count" and r not in RAN_END:' 'if False:' "rc=0
service-elixir-selftest: 2 ok, 0 failed" \
    "rc=1
FAIL crash: a crashing rule is not one named finding plus self-count: FAIL files: internal error: ValueError: boom
FAIL gate-copy: gates/unit-check.sh differs from scripts/service-elixir-check.sh
service-elixir-selftest: 1 ok, 1 failed"
  # 2. the core allowlist no longer sees System
  mutant zones-core-system-allowed zones 'CORE_BAN = [r"\bSystem\.", ' 'CORE_BAN = [' "rc=0
service-elixir-selftest: 20 ok, 0 failed" \
    "rc=1
FAIL the core reads the clock stayed green or lost its message (zones / uses System): service-elixir-check: ok
FAIL the core reads the clock in an interpolation stayed green or lost its message (zones / uses System): FAIL env-one-place: lib/service/core/event.e
service-elixir-selftest: 18 ok, 2 failed"
  # 3. the network cut is no longer required of an offline run
  mutant offline-network-cut-not-required offline '("--network none", "cut the network"),' '("--network", "cut the network"),' "rc=0
service-elixir-selftest: 52 ok, 0 failed" \
    "rc=1
FAIL the network is not cut stayed green or lost its message (offline / does not cut the network): service-elixir-check: ok
service-elixir-selftest: 51 ok, 1 failed"

  for ((mk=1; mk<=mn; mk++)); do wait "${mpids[mk]}" || echo x >>"$mt/fails"; cat "$mt/o.$mk"; cat "$mt/e.$mk" >&2; done
  mbad=0; [ ! -s "$mt/fails" ] || mbad=$(wc -l <"$mt/fails" | tr -d ' ')
  rm -rf "$mt"; trap cleanup EXIT
  (( mbad == 0 )) || { echo "service-elixir-selftest: $mbad mutation case(s) FAIL" >&2; exit 1; }
fi
[ "$core_rc" -eq 0 ]
