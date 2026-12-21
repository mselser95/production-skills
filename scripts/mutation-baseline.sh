#!/usr/bin/env bash
# mutation-baseline.sh — record how many mutations this repo demonstrates, and
# refuse to let that number quietly fall.
#
# WHAT THE BASELINE IS, and what it deliberately is not.
#
# The standard asks for "a baseline artifact, refreshed; trend, not a gate". In a
# Go repo that is a mutation score from a mutation-testing tool. There is no such
# tool for shell, and inventing a percentage would be worse than none.
#
# What this repo actually has is stronger than a score and weaker than nothing
# measured it: TEN selftests, each of which is a battery of fixtures where one
# property is FALSE and the subject must go red. That is mutation testing done by
# hand and committed -- 272 cases as of 2026-08-30. `make selftests` runs
# every one on every commit (locally one suite may be served from a content-keyed
# cache unless GATE_CACHE=off; never under CI, with a run id, or inside a recorded gate).
#
# So the baseline is the CASE COUNT PER SELFTEST, derived by running them rather
# than typed. And the one thing it gates on is the direction that matters:
#
#   A COUNT MUST NEVER FALL. Cases disappear silently -- a fixture deleted while
#   "simplifying", a loop that stops early, a rename that makes a case
#   unreachable -- and the suite still reports "ok". Growth is free; shrinkage
#   needs a human to say so.
#
# It does NOT gate on a target number. There is no correct number of cases, and a
# floor invented here would be a threshold nobody derived.
#
# Usage:
#   mutation-baseline.sh          compare against the recorded counts (gate)
#   mutation-baseline.sh --write  re-record, after a deliberate change
#   mutation-baseline.sh --touched FILE  judge ONLY the suites in FILE (`<suite path><TAB><measured count>` lines): STALE-FAIL (a row left
#                                 more than STALE_FAIL_ABS cases AND STALE_FAIL_PCT percent below the count) and NEW (no row) fail; a count that
#                                 FELL is printed, not enforced (a laptop may lack a tool the CI shard has); suites not in FILE are not judged
#                                 (no MISSING). Runs nothing. scripts/prepush-guard.sh feeds it the counts suite-stamp.sh recorded (2026-12-15:
#                                 56db3cfc added 11 cases without raising the row, attest went red on master after the push).
#
# CHECK MODE ALSO COMPARES THE SET OF SUITES. A row in the baseline for a suite that did not
# run in this pass (a suite dropped from the glob, renamed or deleted) FAILS, and so does a
# suite that ran with no row (a new suite nobody recorded): silently dropping a suite used to
# pass, and a missing row was only a printed NEW. `--write` rewrites the file from scratch
# from exactly the suites that ran, so after it rows and suites agree by construction.
# STALENESS: a row more than STALE_FAIL_ABS (5) cases AND more than STALE_FAIL_PCT (10) percent BELOW the count
# the pass measured FAILS (`STALE-FAIL`, exit 1), so drift cannot accumulate. A row more than STALE_SLACK (4) cases
# below (within that tolerance) is a warning only: it prints `STALE <suite> <row>-><measured>` and one summary line, exit status unchanged.
# The gate fires only on a fall, so a row left low hides a later drop of the cases added since;
# a warning (not a failure) because every PR that adds cases would otherwise have to touch this
# shared table and conflict with its neighbours. Refresh from a green master CI run's evidence
# (the per-shard results.tsv, the counts this gate itself reads), not from a laptop run.
# (Warning tier, as before: exit status unchanged.)
# Exit: 0 no regression · 1 a count fell · 2 refused to answer
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2

# MUTATION_BASELINE_FILE / MUTATION_BASELINE_SUITES are honoured ONLY with
# MUTATION_BASELINE_SELFTEST=1 (set by scripts/tests/mutation-baseline-selftest.sh). A stray
# export would otherwise make `make mutation` pass over fake suites.
if [[ "${MUTATION_BASELINE_SELFTEST:-}" != 1 ]]; then
  if [[ -n "${MUTATION_BASELINE_FILE:-}${MUTATION_BASELINE_SUITES:-}" ]]; then
    echo "mutation-baseline: WARNING MUTATION_BASELINE_FILE/MUTATION_BASELINE_SUITES are set but ignored (selftest-only)" >&2
  fi
  unset MUTATION_BASELINE_FILE MUTATION_BASELINE_SUITES
fi
BASELINE="${MUTATION_BASELINE_FILE:-benchmarks/mutation-baseline.md}"
touched=0; TOUCHED_FILE=""
if [[ "${1:-}" == --touched ]]; then
  touched=1; TOUCHED_FILE="${2:-}"
  [[ -f "$TOUCHED_FILE" ]] || { echo "mutation-baseline: --touched wants a file of <suite><TAB><count> lines" >&2; exit 2; }
fi

# Counts come from RUNNING each selftest, never from grepping it for `check`
# calls: a case that is present in the source and never reached is exactly what
# this is supposed to notice, and a static count would report it as covered.
#
# "Running" no longer means a second, third and fourth run of every suite per CI job.
# `make selftests` already runs each suite once, through scripts/run-once.sh, which
# stores the suite's own count next to its exit code. CHECK mode takes the count from
# that line when run-once.sh vouches for it -- the same suite path, the same command
# string, a zero exit, the same tree identity (HEAD, clean or dirty content hash), the
# same run id, within the age limit, no conflicting duplicate. A suite the gate cache served
# (a HIT) has no such line; the count its last real run stored with the verdict comes back in
# cache-counts.tsv beside the results file (scripts/evidence-record.sh record_cache_hit),
# one line for THIS run id. A count is therefore always the number a suite EXECUTED, in the
# job and on the host that has its tools. CHECK mode NEVER executes a suite: the attest job
# has a different tool set than the shards, and a suite re-run there can honestly count fewer
# cases. A suite with neither source is MISSING EVIDENCE and fails, named on the last line
# (NO-COUNT). --write is a maintainer action and always executes.
declare -a NAMES=() COUNTS=() TID=() TCNT=()
total=0; nt=0; from_pass=0; from_hit=0; NOCOUNT_SUM=""; NOCOUNT_LIST=" "
HIT_COUNTS=""
if [[ "${1:-}" != "--write" ]] && (( ! touched )); then
  while IFS=$'\t' read -r cid ccmd ccnt; do
    # the recorded command is the canonical (printf %q) form of the argv `bash <suite>`
    printf -v want_cmd 'bash %q' "${cid#selftest:}"
    [[ "$cid" == selftest:* && "$ccmd" == "$want_cmd" && "$ccnt" =~ ^[0-9]+$ ]] || continue
    TID[nt]="${cid#selftest:}"; TCNT[nt]="$ccnt"; nt=$((nt+1))
  done < <(bash scripts/run-once.sh counts 2>/dev/null)
  # counts of suites served from the gate cache: `v1 <suite> <key12> <run id> <count>`, one line per suite for THIS run id (a suite
  # with two lines, or one for another run, has none: a conflicting record is not evidence)
  if [[ -n "${EVIDENCE_RUN_ID:-}" ]]; then
    cf="${EVIDENCE_RESULTS:-.evidence/results.tsv}"
    case "$cf" in */*) cf="${cf%/*}/cache-counts.tsv" ;; *) cf=cache-counts.tsv ;; esac
    if [[ -f "$cf" ]]; then
      HIT_COUNTS=$(awk -F'\t' -v run="$EVIDENCE_RUN_ID" 'NF == 5 && $1 == "v1" && $4 == run && $3 ~ /^[0-9a-f]{12}$/ && $5 ~ /^[0-9]+$/ { c[$2]++; v[$2] = $5 } NF != 5 || $1 != "v1" { bad = 1 } END { if (!bad) for (k in c) if (c[k] == 1) printf "%s\t%s\n", k, v[k] }' "$cf")
    fi
  fi
fi
# MUTATION_BASELINE_SUITES (selftest only) is a word list of suite paths
# THE SCOPE (one definition, used by the full pass AND by --touched): the selftests of these directories. A module suite
# (prod-new/modules/*, a template's) is outside it on purpose, so it has no row and must not be reported NEW by --touched.
SCOPE_DIRS=(_shared/probes _shared/probes/tests scripts/tests)
# MODULE_SUITES: module suites brought into scope one by one (an allowlist, never a directory glob: the other module/template suites stay
# out until each is paid down, benchmarks/case-count-exempt.tsv lists them as debt). Baseline rows are keyed by basename, so a name here must be unique.
MODULE_SUITES=(
  prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh
  prod-new/modules/db-postgres/scripts/tests/db-outbox-selftest.sh
  prod-new/modules/db-postgres/scripts/tests/db-pin-check-selftest.sh
  prod-new/modules/db-postgres/scripts/tests/db-pin-verify-live-selftest.sh
  prod-new/modules/db-postgres/scripts/tests/db-sql-text-selftest.sh
  prod-new/modules/service-node/scripts/tests/lock-verify-selftest.sh
  prod-new/modules/broker-kafka/scripts/tests/kafka-check-selftest.sh
  prod-new/modules/broker-nats/scripts/tests/nats-selftest.sh
  prod-new/modules/broker-pulsar/scripts/tests/pulsar-selftest.sh
  prod-new/modules/broker-rabbitmq/scripts/tests/rabbitmq-selftest.sh
  prod-new/modules/broker-sqs/scripts/tests/sqs-selftest.sh
  prod-new/modules/cache-memcached/scripts/tests/cache-memcached-selftest.sh
  prod-new/modules/cache-redis/scripts/tests/cache-selftest.sh
  prod-new/modules/queue-postgres-jobs/scripts/tests/jobs-selftest.sh
  prod-new/modules/db-cassandra/scripts/tests/cassandra-selftest.sh
  prod-new/modules/db-clickhouse/scripts/tests/clickhouse-selftest.sh
  prod-new/modules/db-mysql/scripts/tests/mysql-selftest.sh
  prod-new/modules/db-oracle/scripts/tests/oracle-selftest.sh
  prod-new/template/scripts/tests/changed-line-coverage-selftest.sh
)
in_scope() { # PATH: 0 when PATH is a baseline suite
  local d m
  for m in "${MODULE_SUITES[@]}"; do [[ "$1" == "$m" ]] && return 0; done
  case "${1##*/}" in *-selftest.sh) ;; *) return 1 ;; esac
  for d in "${SCOPE_DIRS[@]}"; do [[ "${1%/*}" == "$d" ]] && return 0; done
  return 1
}
SUITES=(); for d in "${SCOPE_DIRS[@]}"; do SUITES+=("$d"/*-selftest.sh); done; SUITES+=("${MODULE_SUITES[@]}"); unset d
[[ -n "${MUTATION_BASELINE_SUITES:-}" ]] && read -ra SUITES <<<"$MUTATION_BASELINE_SUITES"
if (( touched )); then
  SUITES=()
  while IFS=$'\t' read -r tsuite tcount; do
    [[ -n "$tsuite" && "$tcount" =~ ^[0-9]+$ ]] || continue
    in_scope "$tsuite" || continue   # outside the baseline's own scope (a module suite): no row exists or may exist
    NAMES+=("$(basename "$tsuite")"); COUNTS+=("$tcount"); total=$((total + tcount))
  done < "$TOUCHED_FILE"
  if (( ${#NAMES[@]} == 0 )); then echo "mutation-baseline: --touched: no suite with a count, nothing to judge"; exit 0; fi
fi
for t in ${SUITES[@]+"${SUITES[@]}"}; do
  [[ -f "$t" ]] || continue
  name="$(basename "$t")"
  n=""; i=0
  while (( i < nt )); do
    if [[ "${TID[i]}" == "$t" ]]; then n="${TCNT[i]}"; from_pass=$((from_pass+1)); break; fi
    i=$((i+1))
  done
  if [[ -z "$n" && "${1:-}" != "--write" && -n "$HIT_COUNTS" ]]; then
    n=$(awk -F'\t' -v t="$t" '$1 == t { print $2; exit }' <<<"$HIT_COUNTS")
    [[ -z "$n" ]] || from_hit=$((from_hit+1))
  fi
  if [[ -z "$n" && "${1:-}" != "--write" ]]; then
    # no executed line, no cached count: nothing is run here (see the header), the suite has no evidence
    echo "  NO-COUNT $name -- no count for this suite in this pass (no executed line, no cached count for this run); the gate does not run suites" >&2
    NOCOUNT_SUM+="${NOCOUNT_SUM:+, }$name"; NOCOUNT_LIST+="$name "
    continue
  fi
  if [[ -z "$n" ]]; then
    out=$(bash "$t" 2>&1); rc=$?
    if (( rc != 0 )); then
      echo "mutation-baseline: $name FAILED (rc=$rc) -- counting cases from a failing" >&2
      echo "  suite would record a number nobody can trust. Fix the selftest first." >&2
      echo "  last 30 lines of its output:" >&2
      printf '%s\n' "$out" | tail -n 30 | sed 's/^/    /' >&2
      exit 2
    fi
    # Every selftest here ends with a summary carrying its own case count. Take the
    # first integer of the last line that has one, so a suite that changes its
    # wording still reports.
    # The number that PRECEDES `ok` or `case`, anywhere on the line -- suites word
    # their summary differently ("12 ok, 0 failed", "60 case(s), every verdict...",
    # "probe-self gate selftest: 29 ok"). Anchoring at line start missed the last
    # of those, and matching any integer would have picked up the "0 failed".
    # run-once.sh carries the same expression for the recorded path;
    # scripts/tests/run-once-selftest.sh pins that the two agree.
    n=$(printf '%s\n' "$out" | grep -oE '[0-9]+ (ok|case)' | tail -1 | grep -oE '^[0-9]+')
    [[ -n "$n" ]] || { echo "mutation-baseline: cannot read a case count from $name" >&2; exit 2; }
  fi
  NAMES+=("$name"); COUNTS+=("$n"); total=$((total + n))
done

if (( ${#NAMES[@]} == 0 )) && [[ -z "$NOCOUNT_SUM" ]]; then
  echo "mutation-baseline: found ZERO selftests -- a baseline over nothing records nothing" >&2
  exit 2
fi

if [[ "${1:-}" == "--write" ]]; then
  {
    echo "# Mutation baseline"
    echo
    echo "Generated by \`scripts/mutation-baseline.sh --write\`. Do not hand-edit."
    echo
    echo "Each selftest is a battery of fixtures where one property is FALSE and the"
    echo "subject must go red. The count is what that suite actually EXECUTED, not what"
    echo "its source appears to contain -- a case present and unreachable is precisely"
    echo "what a static count would miss."
    echo
    echo "**This is a trend, not a target.** The gate fires in one direction only: a"
    echo "count that FALLS. There is no correct number of cases, and a floor invented"
    echo "here would be a threshold nobody derived. A row more than 5 cases AND 10% below the"
    echo "measured count FAILS (a smaller gap only warns), so refresh the rows from the latest green"
    echo "master CI evidence (per-shard results.tsv) when it does."
    echo
    echo "| selftest | cases |"
    echo "|---|---|"
    for i in "${!NAMES[@]}"; do printf '| `%s` | %s |\n' "${NAMES[$i]}" "${COUNTS[$i]}"; done
  } > "$BASELINE"
  echo "mutation-baseline: wrote $BASELINE -- ${#NAMES[@]} suite(s), $total case(s)"
  exit 0
fi

if [[ ! -f "$BASELINE" ]]; then
  echo "mutation-baseline: no $BASELINE -- nothing to compare against." >&2
  echo "  Run: make mutation-baseline" >&2
  exit 1
fi

# One selftest, one row. A git union of two branches that each recorded the same suite leaves BOTH rows (the sum then
# double-counts it and the per-row lookups read only the first); nothing else catches that, so it fails here, naming both lines.
dup_rows=$(grep -nE '^\| `[^`]+` \|' "$BASELINE" | awk -F'`' '{ split($1, a, ":"); if ($2 in seen) printf "%s (lines %s and %s)\n", $2, seen[$2], a[1]; else seen[$2] = a[1] }')
if [[ -n "$dup_rows" ]]; then
  echo "mutation-baseline: a selftest has more than one row in $BASELINE (a merge union leaves duplicates):" >&2
  while IFS= read -r d; do echo "  DUPLICATE $d" >&2; done <<< "$dup_rows"
  echo "mutation-baseline: DUPLICATE ROWS $(echo "$dup_rows" | tr '\n' ';')" >&2; exit 1
fi

# The total is DERIVED (the sum of the rows), never stored: a stored `**total**` row was the one line every
# branch adding a selftest edited, so nearly every merge conflicted on it. A stale stored row, if one is
# reintroduced, still FAILS here: it must equal the sum of the recorded rows. An absent row is correct.
rec_sum=$(grep -E '^\| `[^`]+` \|' "$BASELINE" | awk -F'|' '{gsub(/ /,"",$3); s+=$3} END {print s+0}')
rec_total=$(grep -E '^\| \*\*total\*\* \|' "$BASELINE" | awk -F'|' '{gsub(/[ *]/,"",$3); print $3}')
if [[ -n "$rec_total" ]] && (( rec_total != rec_sum )); then
  echo "mutation-baseline: recorded **total** ($rec_total) != sum of recorded rows ($rec_sum) in $BASELINE." >&2
  echo "  The total is derived; delete the stored row (or run \`make mutation-baseline\`)." >&2; exit 1
fi

# The LAST unindented line is what scripts/run-once.sh records as the gate's evidence (cut at 200
# characters), so a red ends with ONE line that names the suites: FELL <suite> <was>-><now> ... | MISSING
# <row> ... | NEW <suite> ... . Bounded below 200 characters, with the count of what was cut.
summarize_red() {
  local line="mutation-baseline:" sep=" "
  [[ -z "$NOCOUNT_SUM" ]] || { line+="$sep""NO-COUNT $NOCOUNT_SUM"; sep=" | "; }
  [[ -z "$FELL_SUM" ]] || { line+="$sep""FELL $FELL_SUM"; sep=" | "; }
  [[ -z "$MISS_SUM" ]] || { line+="$sep""MISSING $MISS_SUM"; sep=" | "; }
  [[ -z "$NEW_SUM" ]] || { line+="$sep""NEW $NEW_SUM"; sep=" | "; }
  (( ${#line} <= 190 )) || line="${line:0:150}... (+$(( ${#line} - 150 )) chars, see the log)"
  echo "$line" >&2
}
STALE_SLACK=4
# a row left below the measured count by MORE than STALE_FAIL_ABS cases AND more than STALE_FAIL_PCT percent of itself FAILS:
# drift cannot accumulate (a suite could lose cases down to the stale number unseen). Between STALE_SLACK and that it only warns.
STALE_FAIL_ABS=5; STALE_FAIL_PCT=10
stalefail=0; STALEFAIL_SUM=""
fell=0; mismatch=0; FELL_SUM=""; NEW_SUM=""; MISS_SUM=""; STALE_SUM=""; stale=0
for i in "${!NAMES[@]}"; do
  was=$(grep -E "^\| \`${NAMES[$i]}\` \|" "$BASELINE" | awk -F'|' '{gsub(/ /,"",$3); print $3}')
  [[ -n "$was" ]] || { echo "  NEW      ${NAMES[$i]} (${COUNTS[$i]} cases) -- ran, but has no row in the baseline (it is regenerated in the Linux container, never on a laptop: make mutation-baseline)" >&2; mismatch=$((mismatch+1)); NEW_SUM+="${NEW_SUM:+, }${NAMES[$i]}"; continue; }
  if (( COUNTS[i] < was )); then
    echo "  FELL     ${NAMES[$i]}  $was -> ${COUNTS[$i]} case(s)" >&2; fell=$((fell+1))
    FELL_SUM+="${FELL_SUM:+; }${NAMES[$i]} $was->${COUNTS[$i]}"
  elif (( COUNTS[i] - was > STALE_FAIL_ABS && (COUNTS[i] - was) * 100 > was * STALE_FAIL_PCT )); then
    echo "  STALE-FAIL ${NAMES[$i]}  recorded $was, measured ${COUNTS[$i]} (more than $STALE_FAIL_ABS cases AND $STALE_FAIL_PCT% below)" >&2; stalefail=$((stalefail+1))
    STALEFAIL_SUM+="${STALEFAIL_SUM:+; }${NAMES[$i]} $was->${COUNTS[$i]}"
  elif (( COUNTS[i] - was > STALE_SLACK )); then
    echo "  STALE    ${NAMES[$i]}  recorded $was, measured ${COUNTS[$i]} (more than $STALE_SLACK below)" >&2; stale=$((stale+1))
    STALE_SUM+="${STALE_SUM:+, }${NAMES[$i]} $was->${COUNTS[$i]}"
  fi
done
# the other direction: a recorded row whose suite did not run in this pass
ran_names=" ${NAMES[*]} "
while (( ! touched )) && IFS= read -r row; do
  [[ -n "$row" ]] || continue
  case "$ran_names" in
    *" $row "*) ;;
    *) case "$NOCOUNT_LIST" in *" $row "*) continue ;; esac; echo "  MISSING  $row -- has a row in the baseline but did not run in this pass" >&2; mismatch=$((mismatch+1)); MISS_SUM+="${MISS_SUM:+, }$row" ;;
  esac
done < <(grep -E '^\| `[^`]+` \|' "$BASELINE" | awk -F'`' '{print $2}')

if [[ -n "$NOCOUNT_SUM" ]]; then
  echo "mutation-baseline: no case count for: $NOCOUNT_SUM." >&2
  echo "  This gate never runs a suite (the attest job lacks the shards' tools): a count comes from the suite's executed" >&2
  echo "  line or from the count its cached PASS stored. A cache entry written before counts existed is a MISS in the shard." >&2
  summarize_red; exit 1
fi
if (( mismatch > 0 )); then
  echo "mutation-baseline: $mismatch suite/row mismatch(es) between this pass and $BASELINE." >&2
  echo "  A suite that stopped running (or was never recorded) must be a decision, not a" >&2
  echo "  silent change: run \`make mutation-baseline\` to re-record exactly the suites that ran." >&2
  summarize_red; exit 1
fi

if (( stalefail > 0 )); then
  echo "mutation-baseline: $stalefail row(s) STALE beyond tolerance (more than $STALE_FAIL_ABS cases and $STALE_FAIL_PCT% below the measured count)." >&2
  echo "  Raise them from a green master CI run's results.tsv (never lower a row): $STALEFAIL_SUM" >&2
  echo "mutation-baseline: STALE-FAIL $STALEFAIL_SUM" >&2; exit 1
fi
if (( touched && fell > 0 )); then
  echo "mutation-baseline: --touched: $fell suite(s) measured FEWER cases than recorded (not enforced here, CI's attest judges it): $FELL_SUM" >&2; fell=0
fi
if (( fell > 0 )); then
  echo "mutation-baseline: $fell suite(s) demonstrate FEWER mutations than recorded." >&2
  echo "  Cases disappear silently and the suite still says ok. If the removal was" >&2
  echo "  deliberate, say so and run \`make mutation-baseline\`; if it was not, the" >&2
  echo "  coverage this repo claims just shrank." >&2
  summarize_red; exit 1
fi

(( stale == 0 )) || echo "mutation-baseline: WARNING $stale row(s) more than $STALE_SLACK cases below the measured count (a later drop of the new cases would go unseen); refresh from the latest green master CI evidence: $STALE_SUM" >&2
(( from_pass + from_hit == 0 )) || echo "mutation-baseline: $from_pass suite count(s) from executed lines, $from_hit from cached PASS counts, of ${#NAMES[@]}"
echo "mutation-baseline: ${#NAMES[@]} suite(s), $total case(s), none fell"
