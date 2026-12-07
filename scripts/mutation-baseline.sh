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
#
# CHECK MODE ALSO COMPARES THE SET OF SUITES. A row in the baseline for a suite that did not
# run in this pass (a suite dropped from the glob, renamed or deleted) FAILS, and so does a
# suite that ran with no row (a new suite nobody recorded): silently dropping a suite used to
# pass, and a missing row was only a printed NEW. `--write` rewrites the file from scratch
# from exactly the suites that ran, so after it rows and suites agree by construction.
# Exit: 0 no regression · 1 a count fell · 2 refused to answer
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2

# MUTATION_BASELINE_FILE / MUTATION_BASELINE_SUITES / MUTATION_BASELINE_RUNNER are honoured ONLY with
# MUTATION_BASELINE_SELFTEST=1 (set by scripts/tests/mutation-baseline-selftest.sh). A stray
# export would otherwise make `make mutation` pass over fake suites.
if [[ "${MUTATION_BASELINE_SELFTEST:-}" != 1 ]]; then
  if [[ -n "${MUTATION_BASELINE_FILE:-}${MUTATION_BASELINE_SUITES:-}${MUTATION_BASELINE_RUNNER:-}" ]]; then
    echo "mutation-baseline: WARNING MUTATION_BASELINE_FILE/MUTATION_BASELINE_SUITES/MUTATION_BASELINE_RUNNER are set but ignored (selftest-only)" >&2
  fi
  unset MUTATION_BASELINE_FILE MUTATION_BASELINE_SUITES MUTATION_BASELINE_RUNNER
fi
# the marker itself is an env var a developer may have exported: whatever the marker says, --write
# never records an overridden suite list or runner over the real baseline file.
if [[ "${1:-}" == "--write" && -n "${MUTATION_BASELINE_SUITES:-}${MUTATION_BASELINE_RUNNER:-}" && -z "${MUTATION_BASELINE_FILE:-}" ]]; then
  echo "mutation-baseline: refusing to write a baseline from an overridden suite list (MUTATION_BASELINE_FILE is not set)" >&2
  exit 2
fi
BASELINE="${MUTATION_BASELINE_FILE:-benchmarks/mutation-baseline.md}"
# ...and an override may point FILE anywhere EXCEPT the repo's own baseline, however it is spelled (relative,
# absolute, through a symlink or `..`): compare the RESOLVED paths, never the raw strings.
if [[ "${1:-}" == "--write" && -n "${MUTATION_BASELINE_FILE:-}${MUTATION_BASELINE_SUITES:-}${MUTATION_BASELINE_RUNNER:-}" ]]; then
  rp() { python3 -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }
  # -ef is same device+inode (symlinks, `..`, HARDLINKS); realpath adds the output that does not exist yet
  if [[ "$BASELINE" -ef "$PWD/benchmarks/mutation-baseline.md" || "$(rp "$BASELINE")" == "$(rp "$PWD/benchmarks/mutation-baseline.md")" ]]; then
    echo "mutation-baseline: refusing to write a baseline from an overridden suite list over the repo's own benchmarks/mutation-baseline.md" >&2
    exit 2
  fi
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
# same run id, within the age limit, no conflicting duplicate -- and executes the suite
# itself when there is no such line. A count is therefore still the number a suite
# EXECUTED, only measured once. --write is a maintainer action and always executes.
declare -a NAMES=() COUNTS=() TID=() TCNT=() KEPT=()
total=0; nt=0; from_pass=0
if [[ "${1:-}" != "--write" ]]; then
  while IFS=$'\t' read -r cid ccmd ccnt; do
    # the recorded command is the canonical (printf %q) form of the argv `bash <suite>`
    printf -v want_cmd 'bash %q' "${cid#selftest:}"
    [[ "$cid" == selftest:* && "$ccmd" == "$want_cmd" && "$ccnt" =~ ^[0-9]+$ && "$ccnt" -gt 0 ]] || continue  # a recorded 0 is not trusted: the suite runs and the self-run rule decides
    TID[nt]="${cid#selftest:}"; TCNT[nt]="$ccnt"; nt=$((nt+1))
  done < <(bash scripts/run-once.sh counts 2>/dev/null)
fi
# THE SUITE LIST IS THE RUNNER'S, not a second glob: `evidence-record.sh --list suites` prints exactly the
# suites `make selftests` executes (module suites under prod-new/modules/*/scripts/tests included), so a suite the
# runner runs and this producer misses cannot exist. If the runner cannot list, the producer FAILS (exit 2).
# MUTATION_BASELINE_SUITES / MUTATION_BASELINE_RUNNER (selftest only) are a word list of suite paths and the
# runner script to ask; with a suite override and no runner override the cross-check below is skipped.
RUNNER="${MUTATION_BASELINE_RUNNER:-scripts/evidence-record.sh}"
declare -a RUNNER_SUITES=()
if [[ -z "${MUTATION_BASELINE_SUITES:-}" || -n "${MUTATION_BASELINE_RUNNER:-}" ]]; then
  if ! rl=$(bash "$RUNNER" --list suites 2>/dev/null) || [[ -z "$rl" ]]; then
    echo "mutation-baseline: the runner ($RUNNER --list suites) gave no suite list -- cannot know which suites to count" >&2
    exit 2
  fi
  while IFS= read -r l; do [[ -n "$l" ]] && RUNNER_SUITES+=("$l"); done <<<"$rl"
fi
SUITES=(${RUNNER_SUITES[@]+"${RUNNER_SUITES[@]}"})
[[ -n "${MUTATION_BASELINE_SUITES:-}" ]] && read -ra SUITES <<<"$MUTATION_BASELINE_SUITES"
# every suite the runner lists must be a real file here and must end up counted
for t in ${RUNNER_SUITES[@]+"${RUNNER_SUITES[@]}"}; do
  [[ -f "$t" ]] || { echo "mutation-baseline: the runner lists $t but it is not a file" >&2; exit 2; }
  case " ${SUITES[*]} " in *" $t "*) ;; *) echo "mutation-baseline: the runner runs $t and this producer does not count it" >&2; exit 2 ;; esac
done
for t in "${SUITES[@]}"; do
  [[ -f "$t" ]] || continue
  name="$(basename "$t")"
  case " ${NAMES[*]-} " in *" $name "*) echo "mutation-baseline: two suites share the file name $name (rows are keyed by name)" >&2; exit 2 ;; esac
  n=""; i=0
  while (( i < nt )); do
    if [[ "${TID[i]}" == "$t" ]]; then n="${TCNT[i]}"; from_pass=$((from_pass+1)); break; fi
    i=$((i+1))
  done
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
    if (( n == 0 )); then
      # 0 ok is refused, unless the suite SAYS it skipped (no node, no docker ...): then the row keeps its
      # previous baseline value -- never a FELL, never a silent 0.
      # (a) never in CI (any non-empty CI or GITHUB_ACTIONS), where a 0-ok suite always fails; (b) only for a documented missing-tool reason the
      # suites really print as a WHOLE-suite skip ("SKIP: node not found", scripts/tests/changeset-check-selftest.sh:14;
      # plan-dag-selftest's "PyYAML not importable" is a per-case skip beside cases that run, so it is not listed), so a
      # broken suite that merely prints "0 ok, 0 failed, 3 skipped" cannot keep its rows forever.
      if [[ -z "${CI:-}${GITHUB_ACTIONS:-}" ]] \
         && printf '%s\n' "$out" | grep -qE '0 ok.*[1-9][0-9]* skipped' \
         && printf '%s\n' "$out" | grep -qE '^SKIP: node not found'; then
        was_n=$(grep -E "^\| \`${name}\` \|" "$BASELINE" 2>/dev/null | awk -F'|' '{gsub(/ /,"",$3); print $3}')
        [[ "$was_n" =~ ^[0-9]+$ ]] || { echo "mutation-baseline: $name skipped on this platform and has no previous baseline row to keep" >&2; exit 2; }
        echo "mutation-baseline: $name skipped on this platform -- keeping its recorded $was_n case(s)"
        n="$was_n"; KEPT+=("$name")
      else
        echo "mutation-baseline: $name reports 0 cases -- a suite of nothing is not a baseline row" >&2; exit 2
      fi
    fi
  fi
  NAMES+=("$name"); COUNTS+=("$n"); total=$((total + n))
done

if (( ${#NAMES[@]} == 0 )); then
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
    echo "here would be a threshold nobody derived."
    echo
    echo "| selftest | cases |"
    echo "|---|---|"
    for i in "${!NAMES[@]}"; do printf '| `%s` | %s |\n' "${NAMES[$i]}" "${COUNTS[$i]}"; done
    printf '| **total** | **%d** |\n' "$total"
  } > "$BASELINE"
  (( ${#KEPT[@]} == 0 )) || echo "mutation-baseline: kept ${#KEPT[@]} row(s) for suites skipped on this platform: ${KEPT[*]}"
  echo "mutation-baseline: wrote $BASELINE -- ${#NAMES[@]} suite(s), $total case(s)"
  exit 0
fi

if [[ ! -f "$BASELINE" ]]; then
  echo "mutation-baseline: no $BASELINE -- nothing to compare against." >&2
  echo "  Run: make mutation-baseline" >&2
  exit 1
fi

# The recorded `**total**` line must equal the sum of the recorded rows. Per-suite comparison
# alone lets a hand-edited (or half-regenerated) total drift from its rows unnoticed.
rec_sum=$(grep -E '^\| `[^`]+` \|' "$BASELINE" | awk -F'|' '{gsub(/ /,"",$3); s+=$3} END {print s+0}')
rec_total=$(grep -E '^\| \*\*total\*\* \|' "$BASELINE" | awk -F'|' '{gsub(/[ *]/,"",$3); print $3}')
if [[ -z "$rec_total" ]]; then
  echo "mutation-baseline: $BASELINE has no **total** line -- cannot verify it against the rows" >&2; exit 1
elif (( rec_total != rec_sum )); then
  echo "mutation-baseline: recorded **total** ($rec_total) != sum of recorded rows ($rec_sum) in $BASELINE." >&2
  echo "  Do not hand-edit it; run \`make mutation-baseline\`." >&2; exit 1
fi

fell=0; mismatch=0
for i in "${!NAMES[@]}"; do
  was=$(grep -E "^\| \`${NAMES[$i]}\` \|" "$BASELINE" | awk -F'|' '{gsub(/ /,"",$3); print $3}')
  [[ -n "$was" ]] || { echo "  NEW      ${NAMES[$i]} (${COUNTS[$i]} cases) -- ran, but has no row in the baseline (it is regenerated in the Linux container, never on a laptop: make mutation-baseline)" >&2; mismatch=$((mismatch+1)); continue; }
  if (( COUNTS[i] < was )); then
    echo "  FELL     ${NAMES[$i]}  $was -> ${COUNTS[$i]} case(s)" >&2; fell=$((fell+1))
  fi
done
# the other direction: a recorded row whose suite did not run in this pass
ran_names=" ${NAMES[*]} "
while IFS= read -r row; do
  [[ -n "$row" ]] || continue
  case "$ran_names" in
    *" $row "*) ;;
    *) echo "  MISSING  $row -- has a row in the baseline but did not run in this pass" >&2; mismatch=$((mismatch+1)) ;;
  esac
done < <(grep -E '^\| `[^`]+` \|' "$BASELINE" | awk -F'`' '{print $2}')

if (( mismatch > 0 )); then
  echo "mutation-baseline: $mismatch suite/row mismatch(es) between this pass and $BASELINE." >&2
  echo "  A suite that stopped running (or was never recorded) must be a decision, not a" >&2
  echo "  silent change: run \`make mutation-baseline\` to re-record exactly the suites that ran." >&2
  exit 1
fi

if (( fell > 0 )); then
  echo "mutation-baseline: $fell suite(s) demonstrate FEWER mutations than recorded." >&2
  echo "  Cases disappear silently and the suite still says ok. If the removal was" >&2
  echo "  deliberate, say so and run \`make mutation-baseline\`; if it was not, the" >&2
  echo "  coverage this repo claims just shrank." >&2
  exit 1
fi

(( from_pass == 0 )) || echo "mutation-baseline: $from_pass of ${#NAMES[@]} suite count(s) read from the single recorded pass, the rest executed"
(( ${#KEPT[@]} == 0 )) || echo "mutation-baseline: kept ${#KEPT[@]} row(s) for suites skipped on this platform: ${KEPT[*]}"
echo "mutation-baseline: ${#NAMES[@]} suite(s), $total case(s), none fell"
