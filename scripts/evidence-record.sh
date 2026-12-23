#!/usr/bin/env bash
# evidence-record.sh — one record per commit answering "under what standard was
# this commit held?", for the framework repo itself.
#
# WHY THIS EXISTS
#
# Dimension 11 (reproducibility) asks for a per-commit evidence record produced
# by CI on a clean tree. Every repo scaffolded from prod-new gets one, written by
# verify-standard.sh. This repo got none — verify-standard.sh is Go-only and
# refuses to run here, so the dimension arrived with its mechanism attached to a
# probe that cannot execute, and nothing filled the gap. Ephemeral CI stdout is
# not a record: ninety days later the log is gone and the question is
# unanswerable without archaeology.
#
# THE FILENAME IS AN ATTESTATION, and that rule is inherited deliberately. A
# record named <sha>.json means "measured on exactly that commit". Stamping
# `git rev-parse HEAD` onto a run measured on a DIRTY tree produces a record
# named after a commit it was never measured on, and that has already happened
# once in this org: a committed <sha>.json claimed a PASS for a probe row that
# did not exist in that commit's tree. A plausible green attestation for a state
# that never passed is worse than no record.
#
# So a dirty tree gets a name that cannot be mistaken for an attestation, and
# carries tree_clean:false.

#
# WHO RUNS THE GATES (`--run`, what `make gates`, `make selftests` and `make check-fast` call)
#
# This record used to EXECUTE every gate below, although almost all of them had already run
# earlier in the same CI job: 484 of the job's 847 seconds, spent proving what was already proven.
# The Makefile then ran each gate through scripts/run-once.sh and THIS script read the Makefile
# as text to prove the recipes were what it thought. A hand-written recogniser of a rich format
# lost that fight (an extra rule, a target-specific export, `$(eval ...)`, a GNUmakefile each forged
# an attested PASS), so nothing here parses a Makefile. The property to keep is: AN ATTESTED
# PASS EXISTS ONLY FOR A LINE WRITTEN BY AN EXECUTION OF THAT EXACT GATE COMMAND, ON THIS TREE, IN THIS RUN.
#
#   evidence-record.sh --run gates       every `main` gate of GATES, in order, stop at the first failure
#   evidence-record.sh --run selftests   every suite of the ONE suite list below, in a bounded pool (SELFTEST_JOBS, below)
#   evidence-record.sh --run check-fast  the `pre` gates, then the `main` ones
#                                        (running the CI image locally: `--pids-limit 2048`. MEASURED in a fresh container that ran only `make check-fast`, the peak
#                                        (processes AND threads, /sys/fs/cgroup/pids.peak) is 527 at --cpus 2, 580 at 4 and 604 at 16: it grows with the CPU count
#                                        through the parallel lint and the pool, but weakly. 640 passes, 512 FAILS (a gate that uses `sort` is the first casualty, then
#                                        "failed to spawn thread"): the image's Rust coreutils `sort` ABORTS (rc 134) when it cannot start a thread. 2048 is the next power
#                                        of two above twice the worst peak. The gates that use sort now refuse with "sort aborted", and the last line of a
#                                        check-fast run prints the pids peak and max: that line, not `PASS  template-workflow-pins`, is now the LAST line of a green run)
#   evidence-record.sh --run <id>...     named gates, in the order given (unknown id: exit 2, nothing run)
#
# A Makefile target is one line calling this. Each gate runs as its argv through
# `scripts/run-once.sh`, which executes it under `/usr/bin/env -i <allowlisted names>` and writes its one line from
# the exit status of that very execution. The set `--run gates` executes IS the GATES array and the set `--attest`
# reports IS the GATES array: nothing here is compared with anything, so nothing can drift. `make gates` stopped at
# the first failing recipe line before and still does (so do the others).
#
# TRUST MODEL (the same paragraph stands in run-once.sh and evidence-record.sh; a selftest pins that). A result line proves that this exact
# argv was executed by this runner, on this tree, in this run, under the allowlisted environment, and exited with the
# recorded status. It guards against ACCIDENTS: a stale line, a line of another run, tree, runner version or allowlist,
# a dry run, a relabelled command, and a gate weakened because something LEAKED from the caller's environment
# (a developer's or CI image's BASH_ENV, exported functions, aliases, SHELLOPTS, IFS, CDPATH, GLOBIGNORE, a gate switch
# such as SKIP=1). It is an accident guard, not a tamper guard: it does NOT guard against a tracked file or a job step
# that deliberately writes the results file or redefines the shell (the same trust as editing a gate; review catches
# it), nor against a substituted tool on PATH (PATH is trusted and passed as is).
#
# ATTEST MODE (`--attest`, what `make evidence` passes)
#
# A gate is taken from the results file ONLY when a well-formed line exists for the same id, the
# same canonical argv (derived here from GATES by the shell, quoted by run-once.sh's own `canon`),
# the same tree identity (HEAD, tracked changes, untracked content), the same run id, the same
# environment-allowlist hash and the same runner hash, within the age limit, with no conflicting
# duplicate. Without EVIDENCE_RUN_ID nothing is recorded and nothing is attested: a local
# `make evidence` executes every gate. Anything else -- no file, an empty one, a malformed one,
# another HEAD, another argv, a dirtied tree, conflicting lines -- falls back to EXECUTING the gate
# here (through run-once.sh, so in the clean environment too), and the record says so. A recorded
# non-zero exit makes the record fail exactly as an executed failure does. Every gate in the record
# carries `source`: executed or attested, and an attested one names where it came from.
#
# `probe-selftests` has NO aggregate line. It is attested only when every suite of the suite list
# below has its own line of this run, and its verdict is derived from them (a failing suite line
# makes it FAIL).
#
# WHICH GATES `--run gates` DOES NOT RUN (groups `post` and `agg`): mutation-trend reads the suite
# counts the selftests recorded and would run every suite again on a laptop; ratified-invariants
# is `make verify`'s, not `make gates`'s; tcb-integrity needs the installer to have run (CI's
# install.sh step comes after check-fast); probe-selftests is derived from the suite lines. They are
# executed at attest time when no line vouches for them, as before this redesign.
#
# `--list <main|pre|post|agg|all>` prints the ids of that group, one per line, exactly as this script resolves them at
# run time (the function `--run gates` itself uses); it executes no gate, writes nothing and needs no run id. A selftest
# that asks "is gate X in `make gates`?" asks this, never the text of this file.
#
# THE SUITE CACHE (`--run selftests` only, ON BY DEFAULT for local runs): ONE suite (gate-run-cached-selftest.sh, see
# CACHED_SUITES) is served from a content-keyed cache. `GATE_CACHE` unset or empty means `on`; `on` serves a hit and
# stores a pass; `readonly` serves hits and never stores; `verify` re-runs the suite on a hit and fails the step if it no
# longer passes (it does not compare output); `GATE_CACHE=off make selftests` runs every suite and never touches the
# cache; any other value fails the step before any suite runs.
# Never cached, whatever GATE_CACHE says: anything with a run id (EVIDENCE_RUN_ID non-empty), anything under CI or
# GITHUB_ACTIONS (any non-empty value), and anything nested inside a gate, `make evidence` included. These three
# exclusions are the only thing that keeps the cache out of recorded evidence. The last one rests on run-once.sh, which
# puts EVIDENCE_IN_GATE=1 into EVERY gate's environment (recorded or not, whatever the caller exported); a recorder that
# sees a non-empty EVIDENCE_IN_GATE never uses the cache, so even a gate command that sets GATE_CACHE itself is never
# served from it. A cached suite prints `cached`, never `ok`, and the summary counts it apart (`N ok, M cached, 0
# failed`), followed by one line saying how to force execution. When the caller sets GATE_CACHE to on, readonly or
# verify explicitly and one of the exclusions refuses it, one stderr line `gate-cache: not used: <reason>` says why; with
# GATE_CACHE unset or empty the refusal is silent (it is the normal case under CI and inside gates).
# A SUITE NEVER RUNS TWICE IN ONE STEP. When the cache is on only BY DEFAULT (GATE_CACHE unset or empty) and GATE_CACHE_DIR
# is empty, the recorder FIRST asks the wrapper (the same arguments with --explain, which runs nothing): exit 116 (no usable
# default cache LOCATION, for instance no absolute HOME or XDG_CACHE_HOME) prints one stderr line `gate-cache: not used:
# <the first line of that --explain's stderr>; running the suite uncached` and runs the suite unwrapped, once; exit 119 runs
# it wrapped, once; any other exit (117: a usage error or a broken CACHED_SUITES entry such as an input that matches
# nothing) FAILS the step with the wrapper's message and the suite is not run. That is the ONLY degrade. With an explicit
# on, readonly or verify, or a GATE_CACHE_DIR set, there is no pre-flight and the wrapped run is final. In every mode
# whatever a wrapped run returns is final: a non-zero exit, 116 included (a suite may exit 116 itself), FAILS the step and
# nothing is re-run. A cache directory the wrapper cannot create or fails to re-check after creating it is not a refusal:
# the wrapper prints its "not caching this run" notice (passed through) and runs the suite uncached, once, in every mode.
# No stderr text is matched anywhere.
#
# `--list cached` prints, one line per CACHED_SUITES entry, `<suite><TAB><the wrapper's arguments>` (what `--run selftests`
# passes to scripts/gate-run-cached.sh, from `--name` on); read-only, runs nothing. The wiring selftest feeds the REAL
# table to `gate-run-cached.sh --explain` with it.
#
# THE SUITE POOL (`--run selftests`). The suites ran one after another and the step's wall time was the SUM of their
# durations (719 s on 2 CPUs, 68 suites, measured 2026-12-03; benchmarks/gate-runtime.md). SELFTEST_JOBS is the number of suites running at once: a positive integer (1 to 9999), or
# unset/empty = min(4, CPUs), no more than a cgroup v2 CPU quota (cpu_jobs below is a COPY of lint-parallel.sh's pick_jobs
# arithmetic, pinned equal by scripts/tests/selftest-pool-selftest.sh). Anything else exits 2 before any suite runs. A pool of
# one (SELFTEST_JOBS=1, a one-suite list, or one CPU) IS the old sequential loop, byte for byte: same commands, same order,
# stops at the first failure, suites keep the recorder's stdin. With two or more:
#   - every suite is still executed exactly once through the SAME command line (run-once.sh, or the cache wrapper form
#     for a CACHED_SUITES entry: pre-flight / wrapped / uncached decided per suite by suite_step, one function for both modes) and
#     writes its own results line when EVIDENCE_RUN_ID is set. Workers get stdin from /dev/null and a PRIVATE TMPDIR
#     ($TMPDIR/st.XXXXXX/tK, 0700, removed with the pool directory): a suite may assert its temp root is clean, so another
#     worker's leftovers must never be in it. SELFTEST_JOBS=1 keeps the caller's TMPDIR and stdin.
#   - each suite's stdout and stderr go to its own files under ONE private directory ($TMPDIR/st.XXXXXX) and are
#     replayed as `  <name>  ok|cached|FAIL` blocks in SUITE LIST order, each as soon as every suite before it has been
#     replayed: nothing interleaves, the output does not depend on which suite finished first.
#   - FAILURE RULE: once the pool has SEEN a failure (the failing worker leaves a stop marker before its verdict) no new suite
#     is launched; the suites already launched run to completion; every failure that happened is reported, in list order;
#     exit 1. The suites that never started are counted in one line. (SELFTEST_JOBS=1 stops at the first failure and nothing
#     else runs.)
#   - FAIL CLOSED: a worker that ends without a verdict (killed, its output file gone) is a FAILURE of that suite, never a
#     pass; after the replay an exactly-once guard requires the verdict files to be exactly the launched suites, one record each
#     (no missing, no extra, no duplicate) or the step fails naming the difference. INT, TERM and HUP stop the pool: the trap ONLY records the
#     signal (the first one wins; a second changes nothing); the scheduler loop sees it before it launches anything and after
#     every wait and, outside any trap, sends TERM to every live worker's process group, polls (bounded, 0.1 s steps) up to seven
#     seconds for them to go (the cache wrapper's own shutdown needs up to 6 s by its own bound, 4.4 s measured worst case, hence 7 s), KILLs what is left, polls two seconds more,
#     removes the directory, replays what had finished, prints `selftests: interrupted by INT|TERM|HUP: ...` and exits 130 / 143 /
#     129 (SIGKILL of the recorder cannot be handled: it orphans the workers and leaves the directory). No unbounded wait.
# Why running them together is sound: run-once.sh appends ONE record per suite in a single write (it refuses an id and
# command too long for that) and measures the tree with GIT_OPTIONAL_LOCKS=0 (no index refresh, no index.lock); the cache wrapper
# keys entries by sha256 of the suite's name and inputs and stores through a unique mktemp + mv. A suite that WRITES the
# checkout would show as +unstable on the others' lines: that is a finding, not something this pool hides.
#
# Usage: evidence-record.sh [--attest | --run <gates|selftests|check-fast|id>... | --list <group|cached>]
# Exit: 0 every gate passed · 1 a gate failed (recorded, then reported) · 2 refused
# ---- end of header ----------------------------------------------------------------------------------------
# CLEAN START: the first executable lines, identical in scripts/run-once.sh and scripts/evidence-record.sh (a selftest
# pins that). A BASH_ENV, exported function, alias or SHELLOPTS leaked from the caller by accident is already in this
# shell before the first line runs, so nothing below may be a command that a function or an alias can stand in for.
# shellcheck disable=SC2188  # the redirection-only command IS the point (see its comment)
>/dev/null"${_:$((PS4=0)):0}"  # a redirection-only command is never traced; its arithmetic offset assigns PS4=0 BEFORE any traced command, so a leaked SHELLOPTS=xtrace with PS4='$(cmd)' expands nothing
POSIXLY_CORRECT=1  # an assignment: no command lookup. In POSIX mode the special builtins (exec, unset, set, export, eval, trap, :, .) are found BEFORE functions
\unset -f alias unalias declare typeset compgen command builtin type echo printf shopt local  # `\` defeats alias expansion (POSIX mode expands aliases in scripts); -f drops a function named like a non-special builtin used below
_cs_dirt=${_cs_dirt-}  # what is already known to be unclean; a sourcing script has recorded its own, never reset it here
_cs_al=$(\alias)  # an assignment (no alias can apply); the aliases are read BEFORE they are removed
\unalias -a  # from the next line on, no alias can stand in for a word
_cs_fn=$(\declare -F)  # every function defined at this point (an exported one is imported before the first line)
[[ -z "$_cs_al" ]] || _cs_dirt="$_cs_dirt alias"
[[ -z "$_cs_fn" ]] || _cs_dirt="$_cs_dirt function"
[[ "${IFS-x}" == $' \t\n' ]] || _cs_dirt="$_cs_dirt IFS"
IFS=$' \t\n'
\unset -v _cs_al _cs_fn
# The allowlist, build_env, make_dry_run, canon, summary_of, resolve_set and clean_start: ONE implementation, in run-once.sh
# (sourcing runs nothing). The path is taken from $0 as given: nothing has changed directory yet.
_cs_d=.; [[ "$0" == */* ]] && _cs_d=${0%/*}
# shellcheck source=run-once.sh
\. "$_cs_d/run-once.sh"
# shellcheck source=private-gocache.sh
# A fixture repo that copies only run-once.sh + evidence-record.sh (scripts/tests/evidence-record-selftest.sh) has no helper: its suites run on the caller's
# GOCACHE, as before. A real checkout always has it; scripts/tests/gocache-hygiene-selftest.sh (C) fails when the file is absent or this line is not its source.
if [[ -r "$_cs_d/private-gocache.sh" ]]; then \. "$_cs_d/private-gocache.sh"; else pgc_enter() { :; }; pgc_leave() { :; }; fi
# GATE_CACHE (the cache mode: on | readonly | verify | off; unset or empty = on) must survive the clean start, or
# `GATE_CACHE=off make selftests` would be ignored and the suite served from the cache anyway. GATE_CACHE_DIR (where the
# cache lives) must too: the wrapper's refusal message advises it when there is no usable HOME or XDG_CACHE_HOME. This
# recorder hands both to the cache wrapper only: run-once.sh builds a gate's environment from ALLOW alone (ALLOW_EXTRA names
# are kept for this script's own clean start and never reach a gate or a suite). SELFTEST_JOBS (the size of the suite pool)
# is kept for the same reason: this script reads it, no suite does. SELFTEST_TIMES (the timed per-suite line, p380) likewise.
# shellcheck disable=SC2034  # read by clean_start in run-once.sh (sourced above), not by this script
ALLOW_EXTRA=(GATE_CACHE GATE_CACHE_CI GATE_CACHE_DIR SELFTEST_JOBS SELFTEST_TIMES SHARD_BASE SHARD_HIT_WEIGHT SHARD_HITS_FILE EVIDENCE_PRE_MAIN_FROM_LINES MUTATION_PROOF_EVIDENCE) # MUT:keep -- the last: the split attest (pr.yaml `attest`) reads it here, no gate does
_cs_att=0
if [[ "${1-}" == --clean-attempt=* ]]; then _cs_att=${1#--clean-attempt=}; \shift; fi
clean_start "$_cs_att" "$@"
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2

attest=0; run_mode=0; TARGETS=(); list_group=""; plan_n=""; shard_i=""; shard_n=""
while (( $# > 0 )); do
  case "$1" in
    --attest) attest=1 ;;
    --list)
      case "${2:-}" in main|pre|post|agg|all|cached|suites) list_group="$2"; shift ;; *) echo "evidence-record: --list needs one of main, pre, post, agg, all, cached, suites" >&2; exit 2 ;; esac ;;
    --shard-plan)
      case "${2:-}" in ""|*[!0-9]*|0*) echo "evidence-record: --shard-plan needs N, a positive integer" >&2; exit 2 ;; esac
      plan_n="$2"; shift ;;
    --run) run_mode=1; shift; TARGETS=("$@"); break ;;
    *) echo "evidence-record: unknown argument '$1'" >&2; exit 2 ;;
  esac
  shift
done
if [[ -n "$list_group" ]] && (( run_mode || attest )); then echo "evidence-record: --list is exclusive" >&2; exit 2; fi
if [[ -n "$plan_n" ]] && { (( run_mode || attest )) || [[ -n "$list_group" ]]; }; then echo "evidence-record: --shard-plan is exclusive" >&2; exit 2; fi
# `--run selftests --shard i/N`: the shard flag rides in the --run tail; it is taken out here and only `selftests` may carry it
if (( run_mode )); then
  _t=(); _k=0
  while (( _k < ${#TARGETS[@]} )); do
    if [[ "${TARGETS[_k]}" == --shard ]]; then
      _v="${TARGETS[_k+1]:-}"
      case "$_v" in [0-9]*/[0-9]*) ;; *) echo "evidence-record: --shard needs i/N (for example 0/3)" >&2; exit 2 ;; esac
      shard_i=${_v%%/*}; shard_n=${_v#*/}
      case "$shard_i$shard_n" in *[!0-9]*) echo "evidence-record: --shard needs i/N (for example 0/3)" >&2; exit 2 ;; esac
      (( ${#shard_n} < 5 && ${#shard_i} < 5 )) || { echo "evidence-record: --shard i/N is out of range" >&2; exit 2; }
      shard_i=$((10#$shard_i)); shard_n=$((10#$shard_n))
      (( shard_n >= 1 && shard_i < shard_n )) || { echo "evidence-record: --shard $_v: need 0 <= i < N, N >= 1" >&2; exit 2; }
      _k=$((_k+2)); continue
    fi
    _t+=("${TARGETS[_k]}"); _k=$((_k+1))
  done
  TARGETS=(${_t[@]+"${_t[@]}"})
  if [[ -n "$shard_n" ]]; then
    [[ "${TARGETS[*]-}" == selftests ]] || { echo "evidence-record: --shard only goes with exactly: --run selftests" >&2; exit 2; }
    [[ -n "${EVIDENCE_RUN_ID:-}" ]] || { echo "evidence-record: --shard needs EVIDENCE_RUN_ID (the shards of one run share it; the attest checks it)" >&2; exit 2; }
  fi
fi
if (( run_mode && attest )); then echo "evidence-record: --run and --attest are exclusive" >&2; exit 2; fi
if (( run_mode && ${#TARGETS[@]} == 0 )); then echo "evidence-record: --run needs gates, selftests, check-fast or gate ids" >&2; exit 2; fi

# The gates, each named as the dimension it answers. This list is the record's denominator AND what
# `--run` executes: a gate missing from here is a dimension nothing covers, so it is written once.
# Each entry is `id|<command as shell text>`; the text is evaluated into an argv (so a glob
# expands) and that argv is what runs. Groups (PRE_IDS, POST_IDS, AGG_IDS below the array).
GATES=(
  "ci-workflows-valid|make --no-print-directory actionlint"
  "shell-correctness|make --no-print-directory lint"
  "skills-structural|bash _shared/probes/skills-static.sh"
  "agents-token-budget|bash _shared/probes/agents-budget.sh"
  "skill-weight|bash _shared/probes/skill-weight.sh"
  "host-vocabulary|bash _shared/probes/host-vocabulary.sh"
  "policy-coverage|bash _shared/probes/policy-coverage.sh"
  "row-vacuity|bash _shared/probes/row-vacuity-sweep.sh"
  "row-catalogue|bash _shared/probes/row-catalogue.sh"
  "liability-registries|bash _shared/probes/check-registries.sh"
  # no paths: the default scope (every tracked *.sh) held to benchmarks/gate-hygiene-ratchet.tsv; explicit paths skip the ratchet and miss files outside them
  "gate-hygiene|bash prod-new/template/scripts/gate-hygiene-fitness.sh"
  "gates-are-driven-template|bash _shared/probes/probe-wiring.sh prod-new/template/scripts"
  "gates-are-driven|bash _shared/probes/probe-wiring.sh"
  "gates-are-driven-scripts|bash _shared/probes/probe-wiring.sh scripts"
  "gates-are-driven-modules|bash -c 'ls -d prod-new/modules/*/scripts >/dev/null && ls -d prod-new/modules/*/scripts | xargs -n1 bash _shared/probes/probe-wiring.sh'"
  "db-image-pin|bash prod-new/modules/db-postgres/scripts/db-pin-check.sh prod-new/modules/db-postgres/db/image.lock --compose prod-new/modules/db-postgres/db/compose.yml prod-new/modules/db-postgres/db/compose.timescale.yml"
  "db-test-ci-wired|bash prod-new/modules/db-postgres/scripts/db-ci-wired.sh .github/workflows/pr.yaml"
  "db-conf-check|bash prod-new/modules/db-postgres/scripts/db-conf-check.sh"
  "db-migration-lint|bash prod-new/modules/db-postgres/scripts/db-migration-lint.sh --allow-empty prod-new/modules/db-postgres/db/migrations"
  "card-lint|python3 -I -B scripts/card-lint.py prod-architect/cards --index prod-architect/cards/index.tsv --modules prod-new/modules"
  "card-coverage|bash scripts/card-coverage.sh"
  "skill-audit|python3 -I -B scripts/skill-audit.py"
  "undefined-helper|python3 -I -B scripts/undefined-helper-check.py"
  "mutation-sanity|bash scripts/mutation-sanity.sh"
  "counts-current|python3 -I -B scripts/counts.py --check"
  "skill-impact|python3 -I -B scripts/skill-impact-check.py"
  "rules-current|python3 -I -B scripts/rules-check.py"
  "pipeline-graph|python3 -I -B scripts/pipeline-lint.py"
  "time-budget|python3 -I -B scripts/time-budget-check.py --weights --fast-set"
  "registry-tsv|python3 -I -B scripts/registry-tsv-check.py"
  "bash4-scan|python3 -I -B _shared/probes/bash4-scan.py --ratchet _shared/probes/bash4-scan-ratchet.tsv"
  "gates-are-driven-ratified|bash _shared/probes/probe-wiring.sh verification/ratified"
  "template-version|bash scripts/template-digest.sh"
  "gap-report-consistent|bash scripts/gap-report-consistency.sh"
  "template-workflow-pins|bash scripts/template-workflow-pins.sh"
  "tool-pins-fresh|python3 -I -B scripts/tool-pins-check.py"
  "pinned-tool-lint|bash scripts/pinned-tool-lint.sh"
  "mutation-trend|bash scripts/mutation-baseline.sh"
  "case-count-coverage|bash scripts/case-count-coverage-check.sh"
  "mutation-proof|bash scripts/mutation-proof-check.sh"
  "ratified-invariants|make --no-print-directory invariants"
  "probe-selftests|make --no-print-directory selftests"
  "tcb-integrity|bash install.sh --verify"
)
# Groups, kept OUT of the entries so each entry stays `id|command` (the shape the selftests of the
# gates pin with a grep): pre = check-fast's first two; post = executed at attest time only;
# agg = probe-selftests, derived from the suite lines; every other gate is `main` (`make gates`).
PRE_IDS=(ci-workflows-valid shell-correctness)
POST_IDS=(mutation-trend ratified-invariants tcb-integrity)
AGG_IDS=(probe-selftests)
# The scripts this runner itself executes; _shared/probes/probe-wiring.sh counts them as driven while
# a Makefile or workflow calls this runner (it reads this array, comments removed).
# shellcheck disable=SC2034  # read by probe-wiring.sh, not by this script
RUNNER_HELPERS=(
  scripts/run-once.sh
  scripts/gate-run-cached.sh
  scripts/private-gocache.sh
)
(( ${#GATES[@]} > 0 )) || { echo "evidence-record: ZERO gates declared -- a record over nothing attests nothing" >&2; exit 2; }

# THE SUITE LIST, in ONE place: what `--run selftests` executes and what `probe-selftests` is derived
# from. Globs are expanded by the shell, in this order, then the template-only suites; a suite named
# twice runs once.
# Template selftests, by origin (checked with cmp against _shared/probes and _shared/probes/tests):
#   byte-identical MIRRORS of a _shared source, which the globs already run:
#     acceptance-audit, acceptance-coverage, acceptance-gap, check-registries, coverage-ratchet,
#     gate-run, load-rows, non-vacuity, observability-provenance, probe-self-gate,
#     sbom-ordering; single-suite-run (the mirror's source is _shared/probes/single-suite-run-core.sh, which the
#     parts single-suite-run-{a,b,c}-selftest.sh run; the mirror runs it whole)
#   TEMPLATE-ONLY, no _shared source (the globs cannot see them):
#     changed-line-coverage, check-template-drift, probe-selftests-skip   -- run here, listed below
#     error-handling-fitness, kill-durability-state, retry   -- NOT run by this target; they run
#                                                               only in a generated repo
# The listed ones run from the framework tree so they are not first run downstream.
SUITE_GLOBS=(
  '_shared/probes/*-selftest.sh'
  '_shared/probes/tests/*-selftest.sh'
  'scripts/tests/*-selftest.sh'
  'prod-new/modules/*/scripts/tests/*-selftest.sh'
)
SUITE_TEMPLATE=(
  prod-new/template/scripts/tests/changed-line-coverage-selftest.sh
  prod-new/template/scripts/tests/check-template-drift-selftest.sh
  prod-new/template/scripts/tests/probe-selftests-skip-selftest.sh
)
# A suite listed here is NOT run by `--run selftests` (nor planned into a shard): the repo-side parts named in its row run it instead, each owning a
# disjoint share of its cases (see scripts/tests/lib/sqlite-parts.sh, which checks that the parts together own every case once). The db-sqlite core is
# now `sqlite-selftest-core.sh` (outside the `*-selftest.sh` glob, like service-java's), run whole by a generated repo (`make verify`); its parts are plain suites, so no row is needed today. Row: `suite part part ...`; a part must exist and be among the suites that ran.
SUITE_PARTS=(
)
# Each of these must exist AND be among the suites that ran, or the target exits 2 -- so deleting,
# renaming or un-globbing one is loud (a glob over a renamed directory reports success over nothing).
SUITE_REQUIRED=(
  _shared/probes/skills-static-selftest.sh _shared/probes/load-rows-selftest.sh
  _shared/probes/tests/probe-self-gate-selftest.sh _shared/probes/check-registries-selftest.sh
  _shared/probes/non-vacuity-selftest.sh _shared/probes/sbom-ordering-selftest.sh
  _shared/probes/agents-budget-selftest.sh _shared/probes/skill-weight-selftest.sh
  _shared/probes/prove-mutation-selftest.sh _shared/probes/acceptance-coverage-selftest.sh
)

# resolve_suites: SUITES = the resolved list. On a broken list SUITE_ERR names why (and the list is
# empty), so `--run selftests` exits 2 and attest never derives probe-selftests from it.
SUITES=(); SUITE_ERR=""
resolve_suites() {
  local w p seen=" " ran
  SUITES=(); SUITE_ERR=""
  for w in ${SUITE_TEMPLATE[@]+"${SUITE_TEMPLATE[@]}"}; do # the +"..." form: bash 3.2 under set -u fails on an EMPTY array's [@]
    [[ -f "$w" ]] || { SUITE_ERR="selftests: $w is missing: a vendored selftest nothing runs here is first exercised in someone else's CI"; return 1; }
  done
  for w in ${SUITE_REQUIRED[@]+"${SUITE_REQUIRED[@]}"}; do
    [[ -f "$w" ]] || { SUITE_ERR="selftests: $w is missing: it was run by name in CI and must stay"; return 1; }
  done
  for p in ${SUITE_GLOBS[@]+"${SUITE_GLOBS[@]}"} ${SUITE_TEMPLATE[@]+"${SUITE_TEMPLATE[@]}"}; do
    # shellcheck disable=SC2086  # the glob IS the point
    for w in $p; do
      [[ -f "$w" ]] || continue
      case "$seen" in *" $w "*) ;; *) SUITES+=("$w"); seen="$seen$w " ;; esac
    done
  done
  # a split suite is replaced by its parts: a row applies when its suite resolved; the suite is dropped and every part must have resolved too
  # (a deleted part would otherwise take its share of the cases out of the plan silently)
  local row sp keep=() e dropped=()
  for e in ${SUITES[@]+"${SUITES[@]}"}; do
    sp=""
    for row in ${SUITE_PARTS[@]+"${SUITE_PARTS[@]}"}; do case "$row " in "$e "*) sp=1 ;; esac; done
    if [[ -n "$sp" ]]; then dropped+=("$e"); else keep+=("$e"); fi
  done
  ran=" ${keep[*]+"${keep[*]}"} "
  for row in ${SUITE_PARTS[@]+"${SUITE_PARTS[@]}"}; do
    case " ${dropped[*]+"${dropped[*]}"} " in *" ${row%% *} "*) ;; *) continue ;; esac
    for w in $row; do
      [[ "$w" == "${row%% *}" ]] && continue
      case "$ran" in *" $w "*) ;; *) SUITES=(); SUITE_ERR="selftests: $w is a part of ${row%% *} but the glob did not run it"; return 1 ;; esac
    done
  done
  SUITES=(${keep[@]+"${keep[@]}"})
  for w in ${SUITE_REQUIRED[@]+"${SUITE_REQUIRED[@]}"}; do
    case "$ran" in *" $w "*) ;; *) SUITES=(); SUITE_ERR="selftests: $w exists but the glob did not run it"; return 1 ;; esac
  done
  (( ${#SUITES[@]} > 0 )) || { SUITE_ERR="selftests: found ZERO selftests -- refusing to report a pass over an empty set"; return 1; }
  return 0
}

# gate_cmd ID: the command text of the GATES entry of an id; returns 1 when there is none.
gate_cmd() {
  local e
  for e in "${GATES[@]}"; do
    [[ "${e%%|*}" == "$1" ]] && { printf '%s' "${e#*|}"; return 0; }
  done
  return 1
}
# gate_group ID: pre | post | agg | main
gate_group() {
  local x
  for x in "${PRE_IDS[@]}";  do [[ "$x" == "$1" ]] && { printf pre;  return 0; }; done
  for x in "${POST_IDS[@]}"; do [[ "$x" == "$1" ]] && { printf post; return 0; }; done
  for x in "${AGG_IDS[@]}";  do [[ "$x" == "$1" ]] && { printf agg;  return 0; }; done
  printf main
}

# gate_argv CMD: evaluate a GATES command text into the argv it stands for (ARGV). GATES is this
# script's own constant; nothing read from outside is ever evaluated.
ARGV=()
gate_argv() { eval "ARGV=($1)"; }

# ---------------------------------------------------------------------------------------------
# --run: this script executes the gates, one at a time, through run-once.sh (clean environment,
# line written from the execution's own exit status). Stop at the first failure, like make did.
# ---------------------------------------------------------------------------------------------
run_one_gate() {
  local id="$1" cmd rc
  cmd=$(gate_cmd "$id") || return 2
  gate_argv "$cmd"
  bash scripts/run-once.sh "$id" -- ${ARGV[@]+"${ARGV[@]}"}; rc=$?
  if (( rc == 0 )); then printf '  PASS  %s\n' "$id"; else printf '  FAIL  %s (exit %d)\n' "$id" "$rc" >&2; fi
  return "$rc"
}
# THE GATE CACHE is ON BY DEFAULT for local runs: GATE_CACHE unset or empty means `on`; `GATE_CACHE=off` disables it; any
# value other than on, readonly, verify, off or empty fails the step. It is never used with a run id, never under CI,
# never inside a gate (`make evidence` included). run-once.sh runs every gate under `env -i` + ALLOW and forces
# EVIDENCE_IN_GATE=1 into every gate's environment, so a nested recorder knows it is inside a gate whatever GATE_CACHE it
# sees (a gate command may set `env GATE_CACHE=on ...` itself) and whether or not there is a run id: nothing recorded or
# attested is ever served from the cache, and CI stays the executed oracle. That marker, the run id and CI are the only
# exclusions, and they are not optional.
# Limit: tool versions (git, perl, sha256sum, coreutils), PATH and locale are not in the key; acceptable only because
# this is a local convenience and CI always executes. The wrapper (scripts/gate-run-cached.sh) is used for a
# suite ONLY when ALL hold: the suite is in CACHED_SUITES; GATE_CACHE is unset, empty, on, readonly or verify (not off);
# EVIDENCE_RUN_ID is unset or empty; CI, GITHUB_ACTIONS and EVIDENCE_IN_GATE are unset or empty. An entry is `suite|input input ...` (git pathspecs, no spaces): EVERY repo
# file the suite reads must be listed, plus the runner files the cached command line goes through; a missing
# input is a silent false pass (GATE_CACHE=verify finds it). Add a suite only after enumerating what it reads.
CACHED_SUITES=(
  "scripts/tests/gate-run-cached-selftest.sh|scripts/tests/gate-run-cached-selftest.sh scripts/gate-run-cached.sh scripts/run-once.sh scripts/evidence-record.sh" # MUT:realtable
)
CFLAGS=()
SUITE_TSV=benchmarks/suite-inputs.tsv
TSV_TOOLS=()
OPT_WATCH=()
ROW=()
tsv_row() { # SUITE: ROW = the declared fields of its row in $SUITE_TSV (suite first); fails when there is no usable row. A row is
  # CACHEABLE only when it is MEASURED: no `.` (whole repo = "not yet measured": run uncached) and no `@git` (HEAD/index reads the wrapper does not key).
  # `tool:<name>` columns and the shared `@tools` row become --tool keys; every other column is a pathspec.
  local flds line w
  ROW=(); TSV_TOOLS=(); OPT_WATCH=()
  [[ -r "$SUITE_TSV" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in '#optional-watch'$'\t'*) OPT_WATCH+=("${line#*$'\t'}"); continue ;; esac # MUT:optwatch
    case "$line" in '#'* | '') continue ;; esac
    IFS=$'\t' read -ra flds <<<"$line"
    if [[ "${flds[0]}" == @tools ]]; then for w in "${flds[@]:1}"; do [[ "$w" == tool:* ]] && TSV_TOOLS+=("${w#tool:}"); done; continue; fi # MUT:tsvtools
    [[ "${flds[0]}" == "$1" ]] && ROW=(${flds[@]+"${flds[@]}"})
  done <"$SUITE_TSV"
  (( ${#ROW[@]} >= 2 )) || return 1 # MUT:tsvnorow
  for w in "${ROW[@]:1}"; do case "$w" in . | @git) return 1 ;; esac; done # MUT:tsvdot
  return 0
}
cache_inputs() { # SUITE: CFLAGS = `--inputs <p>` per declared input; fails when the suite is neither in CACHED_SUITES nor a measured row of suite-inputs.tsv
  local e w ws seen=" "
  CFLAGS=()
  for e in ${CACHED_SUITES[@]+"${CACHED_SUITES[@]}"}; do
    if [[ "${e%%|*}" == "$1" ]]; then read -ra ws <<<"${e#*|}"; for w in ${ws[@]+"${ws[@]}"}; do CFLAGS+=(--inputs "$w"); done; return 0; fi # MUT:lookup
  done
  # Every selftest suite (a path ending in -selftest.sh, wherever it lives) takes its inputs from the tsv; a row that is `.` or `@git` is refused below.
  case "$1" in *-selftest.sh) ;; *) return 1 ;; esac # MUT:slice
  tsv_row "$1" || return 1 # MUT:tsvlookup
  # the row's pathspecs, then the fixed common inputs (design 2a): the suite file, the runner and the recorder (scripts/lib/** when it exists)
  ws=("${ROW[@]:1}" "$1" scripts/run-once.sh scripts/evidence-record.sh)
  [[ -d scripts/lib ]] && ws+=("scripts/lib")
  for w in ${ws[@]+"${ws[@]}"}; do
    case "$w" in tool:*|@plain-strace|@warm-go|@untraceable*) continue ;; esac
    case "$seen" in *" $w "*) continue ;; esac
    seen+="$w "
    # An absent probe the tsv marks `#optional-watch` (make's RCS/SCCS, rustup's .cargo ...) matches nothing, which the wrapper refuses (117): it is keyed by
    # PRESENCE instead (the listing of what the pathspec matches, empty when absent), so creating one changes the key; once it exists it is a plain input.
    if [[ " ${OPT_WATCH[*]-} " == *" $w "* ]] && [[ -z "$(git ls-files --cached --others --exclude-standard -- "$w" 2>/dev/null | head -n 1)" ]]; then # MUT:optabsent
      CFLAGS+=(--tool "git\${IFS}ls-files\${IFS}--cached\${IFS}--others\${IFS}--exclude-standard\${IFS}--\${IFS}'$w'||true"); continue
    fi
    CFLAGS+=(--inputs "$w")
  done
  # A tool the ROW declares must exist: its `--version` failing makes the wrapper refuse (--tool failed), never key "not found". The shared @tools row lists
  # tools many suites may run (go, golangci-lint ... absent on some runners): a missing one keys its error text, which differs from a present tool's.
  for w in "${ROW[@]:1}"; do
    case "$w" in tool:*) w=${w#tool:} ;; *) continue ;; esac
    case "$seen" in *" tool:$w "*) continue ;; esac
    seen+="tool:$w "; CFLAGS+=(--tool "type\${IFS}-P\${IFS}$w>/dev/null&&($w\${IFS}--version\${IFS}2>&1||true)||true") # presence is KEYED (absent keys as empty output, never a refusal: a CI runner without cargo-deny or uv must still key the row, 119 not 117): BSD env/cat/ls have no --version and exit non-zero; no whitespace: --list cached prints the arguments space-joined
  done
  for w in ${TSV_TOOLS[@]+"${TSV_TOOLS[@]}"}; do
    case "$seen" in *" tool:$w "*) continue ;; esac
    seen+="tool:$w "; CFLAGS+=(--tool "$w\${IFS}--version\${IFS}2>&1||true")
  done
  # What a suite's CASE COUNT depends on and no other input names: root or not, which locales are installed, whether perl and pgrep exist
  # (gate-hygiene-fitness-selftest.sh skips cases on each). Keyed here for every suite, so a count stored on a runner with fewer of them is
  # never served to one with more (a changed value is a MISS: the suite runs where its tools are).
  CFLAGS+=(--tool "id\${IFS}-u" --tool "locale\${IFS}-a\${IFS}2>&1||true" --tool "command\${IFS}-v\${IFS}perl\${IFS}pgrep\${IFS}2>&1||true") # MUT:hosttools
  # The environment: run-once.sh runs the suite under `env -i` + its ALLOW list, so the suite sees nothing else. Of that list the ones that change what a
  # suite does (where tools are found, collation) are keyed; locations (HOME, TMPDIR, GO*) and tool conventions (CI) are not, or the cache would not travel.
  for w in PATH LANG LC_ALL LC_CTYPE; do CFLAGS+=(--env "$w"); done
  return 0
}
WARGS=()
cache_wrapper_args() { # SUITE: WARGS = the wrapper's arguments for the suite (one place: `--run selftests` and `--list cached` both use it); fails when the suite is not in the table
  cache_inputs "$1" || return 1
  WARGS=(--name "selftest:${1##*/}" ${CFLAGS[@]+"${CFLAGS[@]}"} -- bash scripts/run-once.sh --quiet --count "selftest:$1" -- bash "$1")
}
list_cached() { local e t; for e in ${CACHED_SUITES[@]+"${CACHED_SUITES[@]}"}; do cache_wrapper_args "${e%%|*}" || return 1; printf '%s\t%s\n' "${e%%|*}" "${WARGS[*]}"; done # MUT:listcached
  if [[ -r "$SUITE_TSV" ]]; then while IFS=$'\t' read -r t _; do case "$t" in '#'* | '' | @*) continue ;; esac
    for e in ${CACHED_SUITES[@]+"${CACHED_SUITES[@]}"}; do [[ "${e%%|*}" == "$t" ]] && continue 2; done
    cache_wrapper_args "$t" 2>/dev/null && printf '%s\t%s\n' "$t" "${WARGS[*]}"; done <"$SUITE_TSV"; fi; return 0; }
CACHE_WHY=""
ci_cache_mode() { # 0 only when CI mode is asked for in full: GATE_CACHE_CI is exactly 1 AND GATE_CACHE is explicitly readonly or verify. Unset GATE_CACHE, on, off, or any other GATE_CACHE_CI value: not CI mode, the exclusions below apply unchanged
  [[ "${GATE_CACHE_CI:-}" == 1 ]] || return 1 # MUT:cicond
  case "${GATE_CACHE:-}" in readonly|verify) return 0 ;; esac # MUT:cimodes
  return 1
}
cache_refused() { # 0 when an exclusion refuses the cache (sets CACHE_WHY): inside a gate (always), then, unless CI mode, a run id and CI (any non-empty CI or GITHUB_ACTIONS value)
  [[ -z "${EVIDENCE_IN_GATE:-}" ]] || { CACHE_WHY="running inside a recorded gate"; return 0; } # MUT:ingate
  if ci_cache_mode; then return 1; fi # MUT:cilift
  [[ -z "${EVIDENCE_RUN_ID:-}" ]] || { CACHE_WHY="EVIDENCE_RUN_ID is set"; return 0; } # MUT:runid
  [[ -z "${CI:-}" && -z "${GITHUB_ACTIONS:-}" ]] || { CACHE_WHY="CI or GITHUB_ACTIONS is set"; return 0; } # MUT:ci
  return 1
}
cache_allowed() { # not off (unset and empty mean on) and no exclusion refuses it
  [[ "${GATE_CACHE:-on}" != off ]] || return 1 # MUT:off
  if cache_refused; then return 1; fi
  return 0
}
preflight() { # WARGS: ask the wrapper, BEFORE anything runs, whether it can use its cache location (--explain runs nothing): PF_RC = its exit code, PF_ERR = its stderr, PF_MSG = the first line of that
  PF_ERR=$(GATE_CACHE=on bash scripts/gate-run-cached.sh --explain ${WARGS[@]+"${WARGS[@]}"} </dev/null 2>&1 >/dev/null); PF_RC=$?
  PF_MSG=${PF_ERR%%$'\n'*}
}
wrapped_failed() { # CODE: the step's FAIL report for a wrapped run that returned CODE (uses tl of run_suites)
  echo "FAIL"; printf 'gate-cache: exit %d: the wrapper refused or the suite itself exited %d — either way it is a failure; nothing was re-run\n' "$1" "$1"; printf '%s\n' "$tl"
}
PF_RC=0 PF_ERR="" PF_MSG=""
SS_CACHED=0
record_cache_key() { # SUITE: the key the wrapper computes for the suite BEFORE the cache is consulted (--explain runs nothing), next to the results file: `v1 suite key12 run`.
  # The attest compares each hit record's key with this line. It cannot recompute the key itself: PATH is keyed (--env PATH) and the attest job's PATH is not the shard job's.
  local f="${EVIDENCE_RESULTS:-.evidence/results.tsv}" k
  k=$(GATE_CACHE=on bash scripts/gate-run-cached.sh --explain ${WARGS[@]+"${WARGS[@]}"} </dev/null 2>/dev/null | awk '$1 == "key" { print substr($2, 1, 12); exit }')
  [[ "$k" =~ ^[0-9a-f]{12}$ ]] || return 0
  case "$f" in */*) f="${f%/*}/cache-keys.tsv"; mkdir -p -- "${f%/*}" 2>/dev/null || true ;; *) f=cache-keys.tsv ;; esac
  printf 'v1\t%s\t%s\t%s\n' "$1" "$k" "${EVIDENCE_RUN_ID:-}" >>"$f"
}
record_cache_hit() { # SUITE HITLINE: a CI-mode HIT is ATTESTED, never executed: it goes to cache-hits.tsv beside the results file (`v1 suite key12 run mode`) and NEVER to results.tsv, whose lines are the executed oracle
  local f="${EVIDENCE_RESULTS:-.evidence/results.tsv}" key cnt
  key=${2##*key }; key=${key%%)*}
  case "$f" in */*) f="${f%/*}/cache-hits.tsv"; mkdir -p -- "${f%/*}" 2>/dev/null || true ;; *) f=cache-hits.tsv ;; esac
  printf 'v1\t%s\t%s\t%s\t%s\n' "$1" "$key" "${EVIDENCE_RUN_ID:-}" "${GATE_CACHE:-}" >>"$f" # MUT:cisink
  # The case count the entry stored when this content last ran (the wrapper's `gate-cache: COUNT <n>` line), beside the hit record in
  # cache-counts.tsv (`v1 suite key12 run count`): scripts/mutation-baseline.sh reads it, so a HIT is never re-run to be counted.
  cnt=$(printf '%s\n' "$2" | sed -n 's/^gate-cache: COUNT \([0-9]\{1,9\}\)$/\1/p' | tail -n 1)
  if [[ -n "$cnt" ]]; then printf 'v1\t%s\t%s\t%s\t%s\n' "$1" "$key" "${EVIDENCE_RUN_ID:-}" "$cnt" >>"${f%cache-hits.tsv}cache-counts.tsv"; fi # MUT:cicount
}
suite_step() { # SUITE: suite_step_run inside ONE private GOCACHE (scripts/private-gocache.sh, p225): a suite that builds Go in a temp tree never writes the shared cache
  local t=$1 rc
  pgc_enter || return 1
  suite_step_run "$t"; rc=$?
  pgc_leave
  return "$rc"
}
suite_step_run() { # SUITE: ONE suite, the way `--run selftests` has always run it (the sequential loop and every pool worker call this one function). Prints what follows the name on stdout: ok | cached + the wrapper's line | FAIL + the detail. Returns 0 (passed or served from the cache: SS_CACHED says which) or 1 (FAIL)
  local t=$1 tl rc cached ef plain t0=$SECONDS
  cached=0
  if cache_allowed && cache_wrapper_args "$t"; then
    # NOTHING RUNS TWICE. The question "can the wrapper use its cache location?" is asked BEFORE, never after a run, and
    # whatever a wrapped run returns is final: a non-zero exit (116 included: a suite may exit 116 itself) FAILS the step and
    # nothing is re-run. In default mode (GATE_CACHE unset or empty) with no GATE_CACHE_DIR, nobody asked for a cache, so
    # the wrapper is first run with --explain (same arguments; it runs nothing): 116 (no usable default HOME / XDG_CACHE_HOME
    # location) prints one stderr line and runs the suite UNWRAPPED, once; 119 runs it wrapped, once; anything else (117: a
    # usage error or a broken CACHED_SUITES entry) FAILS the step and the suite is not run. An explicit on, readonly or
    # verify, or a GATE_CACHE_DIR the caller set, asks for the cache: no pre-flight, the wrapped run is final (116, 117,
    # 118 and 119 fail the step). The wrapper's own stderr, its "not caching this run" notice included, is passed through.
    plain=0
    if [[ -z "${GATE_CACHE:-}" && -z "${GATE_CACHE_DIR:-}" ]]; then # MUT:preflight # MUT:cachedir
      preflight
      case "$PF_RC" in
        116) echo "gate-cache: not used: $PF_MSG; running the suite uncached" >&2; plain=1 ;; # MUT:degrade
        119) ;;
        *) printf '%s\n' "$PF_ERR" >&2; echo "FAIL"; printf 'gate-cache: exit %d: the wrapper refused; the suite was not run\n' "$PF_RC"; return 1 ;; # MUT:preflightother
      esac
    fi
    if (( plain )); then
      tl=$(bash scripts/run-once.sh --quiet --count "selftest:$t" -- bash "$t"); rc=$? # MUT:swallow
    else
      if ci_cache_mode; then record_cache_key "$t"; fi
      ef=$(mktemp "${TMPDIR:-/tmp}/er-gate-cache.XXXXXX" 2>/dev/null) || ef=/dev/null
      tl=$(GATE_CACHE="${GATE_CACHE:-on}" bash scripts/gate-run-cached.sh ${WARGS[@]+"${WARGS[@]}"} </dev/null 2>"$ef"); rc=$? # MUT:modepass
      if [[ "$ef" != /dev/null ]]; then cat "$ef" >&2; rm -f "$ef"; fi
      case "$rc" in
        116) wrapped_failed "$rc"; return 1 ;; # MUT:rerun
        117|118|119) wrapped_failed "$rc"; return 1 ;; # MUT:refused
      esac
      if [[ "$rc" == 0 && "$tl" == "gate-cache: HIT "* ]]; then cached=1; fi # MUT:hit
      if (( cached )) && ci_cache_mode; then record_cache_hit "$t" "$tl"; fi # MUT:cirecord
    fi
  else
    tl=$(bash scripts/run-once.sh --quiet --count "selftest:$t" -- bash "$t"); rc=$?
  fi
  SS_CACHED=0
  MUTRED_SECS=$(( cached ? -1 : SECONDS - t0 )) # a cache HIT ran nothing: its seconds are not a measurement (-1); read by record_mutred
  record_mutred "$t" "$rc" "$tl"
  if (( rc == 0 )); then
    if (( cached )); then echo "cached"; printf '    %s\n' "$tl"; SS_CACHED=1; else echo "ok"; fi
  else echo "FAIL"; printf '%s\n' "$tl"; return 1; fi
  return 0
}
# THE CI WRITER of the runtime mutation evidence (p608). run-once.sh --quiet --count prints `gate-mutred: N` on a pass (the ONE counter and record writer live in
# scripts/mutred-record.sh, shared with scripts/run-suite.sh); the gate cache stores N beside the entry and a HIT replays it as `gate-cache: MUTRED N`. A run that
# said nothing (a HIT from an entry stored before this) leaves NO record: a number is never invented, and a stale record of an older run is removed.
record_mutred() { # SUITE RC OUTPUT-OF-THE-RUN (the run's whole seconds ride in MUTRED_SECS, -1 or unset = not measured)
  local t=$1 rc=$2 o=$3 secs=${MUTRED_SECS:--1} n
  [[ -r scripts/mutred-record.sh ]] || return 0
  . scripts/mutred-record.sh
  n=$(printf '%s\n' "$o" | sed -n -e 's/^gate-mutred: \([0-9]\{1,9\}\)$/\1/p' -e 's/^gate-cache: MUTRED \([0-9]\{1,9\}\)$/\1/p' | tail -n 1)
  if (( rc != 0 )); then mutred_write "$t" "$rc" 0 "" || true; return 0; fi
  if [[ -n "$n" ]]; then mutred_write "$t" 0 "$n" "$(bash scripts/suite-stamp.sh digest "$t" 2>/dev/null || true)" "$( ((secs >= 0)) && echo "$secs" || true)" || true; else rm -f "$(mutred_dir)/$(printf '%s' "$t" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1).rec" 2>/dev/null || true; fi
}
# The gate step, AFTER the selftests, over THIS run's suites (a shard's slice). MUTATION_PROOF_EVIDENCE=advisory (default): print what is missing, exit 0.
# =required: the check's own verdict. Anything else is refused (exit 2), never read as a default.
mutation_evidence_step() {
  local mode=${MUTATION_PROOF_EVIDENCE:-advisory} f out rc
  case "$mode" in advisory|required) ;; *) echo "evidence-record: MUTATION_PROOF_EVIDENCE='$mode' is not valid; accepted: advisory (default), required" >&2; return 2 ;; esac
  [[ -r scripts/mutred-record.sh && -f scripts/mutation-proof-check.sh ]] || return 0
  . scripts/mutred-record.sh
  # ADVISORY NEVER CHANGES THE GATE'S EXIT CODE: a failure of this step's own plumbing warns and returns 0; required fails closed (2).
  f=$(mktemp "${TMPDIR:-/tmp}/er-mutred.XXXXXX") || { echo "mutation-proof evidence: cannot create a temp file"; [[ "$mode" == required ]] && return 2; echo "mutation-proof evidence: ADVISORY (skipped; MUTATION_PROOF_EVIDENCE=required fails closed)"; return 0; } # MUT:advguard
  if ! printf '%s\n' ${SUITES[@]+"${SUITES[@]}"} >"$f"; then rm -f "$f"; echo "mutation-proof evidence: cannot write the suite list"; [[ "$mode" == required ]] && return 2; echo "mutation-proof evidence: ADVISORY (skipped)"; return 0; fi
  out=$(bash scripts/mutation-proof-check.sh --evidence "$(dirname "$(mutred_dir)")" --only "$f" 2>&1); rc=$?
  rm -f "$f"
  if (( rc == 0 )); then echo "mutation-proof evidence: ok"; return 0; fi
  printf '%s\n' "$out" | sed 's/^/mutation-proof evidence: /'
  if [[ "$mode" == required ]]; then return 1; fi
  echo "mutation-proof evidence: ADVISORY (MUTATION_PROOF_EVIDENCE=required makes this a failure)"; return 0
}
print_summary() { # PASSED CACHED: the step's summary, in the two formats it has always had
  local n=$1 nc=$2
  if (( nc > 0 )); then echo "selftests: $((n-nc)) ok, $nc cached, 0 failed"; else echo "selftests: $n passed"; fi
  if (( nc > 0 )); then echo "selftests: $nc served from the cache -- GATE_CACHE=off make selftests runs them"; fi # MUT:hint
}
cpu_jobs() { # the default pool size, printed: min(4, cores), no more than a cgroup v2 CPU quota. The block between the if and the fi is a COPY of
  # scripts/lint-parallel.sh's `pick_jobs` (the same arithmetic, byte for byte); scripts/tests/selftest-pool-selftest.sh pins the two equal.
  local jobs quota period
  if [ -z "${jobs:-}" ]; then
    jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || jobs=""
    case $jobs in '' | *[!0-9]*) jobs=$(sysctl -n hw.ncpu 2>/dev/null) || jobs="" ;; esac
    case $jobs in '' | *[!0-9]* | 0) jobs=2 ;; esac
    [ "$jobs" -le 4 ] || jobs=4
    # a container's CPU quota (cgroup v2) is invisible to getconf (measured: oversubscribing it is slower)
    if [ -r /sys/fs/cgroup/cpu.max ] && read -r quota period < /sys/fs/cgroup/cpu.max; then
      case $quota$period in
        *[!0-9]*) ;;
        *) quota=$(((quota + period - 1) / period)); [ "$quota" -lt 1 ] || [ "$jobs" -le "$quota" ] || jobs=$quota ;;
      esac
    fi
  fi
  printf '%s' "$jobs"
}
run_suites_seq() { # the sequential loop: one suite after another, stops at the first failure (SELFTEST_JOBS=1)
  local t n=0 nc=0
  for t in ${SUITES[@]+"${SUITES[@]}"}; do
    printf '  %-52s ' "$(basename "$t")"
    suite_step "$t" || return 1
    nc=$((nc+SS_CACHED))
    n=$((n+1))
  done
  print_summary "$n" "$nc"
}
# ---- the pool (two or more suites at once). State is global so the signal handler and the helpers share it. ----
POOL_D=""; POOL_PID=(); POOL_START=(); POOL_DONE=(); POOL_T0=(); POOL_WHY=(); POOL_ID=()
POOL_NEXT=0 POOL_RUNNING=0 POOL_CURSOR=0 POOL_N=0 POOL_NC=0 POOL_F=0 POOL_SKIP=0
pool_exit() { # EXIT (every path): close the wake-up pipe, remove the private directory
  exec 3>&-
  if [[ -n "${POOL_D:-}" ]]; then case $POOL_D in */st.*) rm -rf -- "$POOL_D" ;; esac; fi
}
POOL_SIG=""; POOL_INTR=0; POOL_KILLED=0
POOL_GRACE=70 # MUT:poolgrace  (tenths of a second between the TERM and the KILL: the cache wrapper's own shutdown needs up to 6 s by its own bound, 4.4 s measured worst case, hence 7 s; see gate-run-cached.sh stop_pids)
pool_sig() { # CODE: THE TRAP RECORDS THE SIGNAL AND RETURNS, nothing else (first signal wins). bash 3.2 aborts a handler when the scheduler's `read -t` times out inside it, so a shutdown run here is timing-dependent; pool_halt runs from the scheduler loop instead
  [[ -n "$POOL_SIG" ]] || POOL_SIG=$1
}
# PID REUSE: a worker's pid can be reused once it is gone, which made a dead worker look alive and let a group kill hit a stranger. Each worker's START
# IDENTITY is recorded at launch and compared before kill -0 is trusted and before any signal. Linux: field 22 of /proc/<pid>/stat (clock ticks since boot);
# elsewhere `ps -o lstart=`; unknown identity (neither works) degrades to the old behaviour. The reader is a function so a selftest can fake a mismatch.
pool_ident() { # PID: the start identity on stdout, nothing when it cannot be read
  local s
  if [[ -r /proc/$1/stat ]]; then
    s=$(<"/proc/$1/stat" 2>/dev/null) || return 0
    s=${s##*) } # the fields after the command name: state is field 3, start time field 22 = the 20th here
    # shellcheck disable=SC2086
    set -- $s
    printf '%s' "${20:-}"
  else ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' || true; fi
}
# TAKEOVER WINDOW: identity is compared, then a signal is sent a moment later; a pid freed and reused in between would still be signalled. The window is a few
# microseconds and needs a worker to die and its pid to be reissued inside them; it is stated, not closed (bash has no pidfd).
pool_same() { # INDEX: 0 when the process now holding the worker's pid is the worker (or its identity was never known)
  local cur
  [[ -n "${POOL_ID[$1]:-}" ]] || return 0
  cur=$(pool_ident "${POOL_PID[$1]}")
  [[ -z "$cur" || "$cur" == "${POOL_ID[$1]}" ]]
}
pool_live() { # INDEX: the worker's own process exists (a reused pid is NOT the worker)
  kill -0 "${POOL_PID[$1]}" 2>/dev/null && pool_same "$1" # MUT:poolidlive
}
pool_may_signal() { # INDEX: 0 unless the pid is now someone else's (no process with that pid: only the old group's leftovers can answer to -pid)
  kill -0 "${POOL_PID[$1]}" 2>/dev/null || return 0
  pool_same "$1" # MUT:poolidsignal
}
pool_alive() { # 0 when any launched worker that has not reported still has a process in its group
  local k
  for (( k = 0; k < POOL_NEXT; k++ )); do
    [[ -z "${POOL_DONE[k]:-}" ]] || continue
    pool_may_signal "$k" || continue
    if kill -0 -- "-${POOL_PID[k]}" 2>/dev/null; then return 0; fi
  done
  return 1
}
pool_halt() { # runs from the scheduler loop, outside any trap, every wait bounded: TERM every live worker's group, poll up to POOL_GRACE tenths of a second, KILL what is left, poll up to 2 s more, then account for every launched worker
  local k n
  for (( k = 0; k < POOL_NEXT; k++ )); do
    [[ -z "${POOL_DONE[k]:-}" ]] || continue
    pool_may_signal "$k" || continue
    kill -TERM -- "-${POOL_PID[k]}" 2>/dev/null # MUT:poolterm
  done
  n=0
  while (( n < POOL_GRACE )) && pool_alive; do # MUT:poolbounded
    sleep 0.1; n=$((n+1)) # MUT:poolsleep
  done
  for (( k = 0; k < POOL_NEXT; k++ )); do
    [[ -z "${POOL_DONE[k]:-}" ]] || continue
    pool_may_signal "$k" || continue
    kill -KILL -- "-${POOL_PID[k]}" 2>/dev/null # MUT:poolkill
  done
  n=0
  while (( n < 20 )) && pool_alive; do sleep 0.1; n=$((n+1)); done
  for (( k = 0; k < POOL_NEXT; k++ )); do
    [[ -n "${POOL_DONE[k]:-}" ]] || pool_gone "$k"
  done
}
pool_worker() { # INDEX SUITE: runs in its own process group; leaves its verdict in $POOL_D/INDEX.verdict (one line: suite TAB kind) and wakes the scheduler
  local k=$1 t=$2 rc=0 kind first="" t0=$SECONDS
  trap - INT TERM HUP
  trap 'printf "%s\n" "$k" >&3' EXIT
  # A PRIVATE TEMP ROOT per worker ($POOL_D/tK, mode 0700; TMPDIR is on run-once's allowlist, so the suite sees it): a suite may assert
  # that its temp root is clean (assemble-parity-selftest.sh: "temp root polluted"), and with a root of its own another worker's leftovers
  # can never be mistaken for this suite's. It goes with the pool directory. The sequential path leaves the caller's TMPDIR alone.
  ( exec 3>&-
    { mkdir -m 700 "$POOL_D/t$k" 2>/dev/null && export TMPDIR="$POOL_D/t$k"; } || { echo "FAIL"; echo "selftest-pool: cannot create a private temp root for $t"; exit 1; } # MUT:pooltmp
    suite_step "$t" ) >"$POOL_D/$k.out" 2>"$POOL_D/$k.err" </dev/null; rc=$?
  printf '%s\n' "$((SECONDS - t0))" >"$POOL_D/$k.secs" 2>/dev/null || true # the suite's OWN wall time inside the pool (p380), whole seconds
  case $rc in
    0) first=""; read -r first <"$POOL_D/$k.out" 2>/dev/null || first=""
       if [[ "$first" == cached ]]; then kind=cached; else kind=ok; fi ;;
    1) kind=fail; : > "$POOL_D/stop" ;; # the stop marker BEFORE the verdict: nothing starts after a failure is known
    *) kind=died; : > "$POOL_D/stop" ;; # the step was killed from outside: not a verdict a pass can come from
  esac
  printf '%s\t%s\n' "$t" "$kind" > "$POOL_D/$k.v.tmp" && mv -f "$POOL_D/$k.v.tmp" "$POOL_D/$k.verdict"
}
pool_launch() { # INDEX: start the suite in a process group of its own (job control on for this one command)
  local k=$1
  set -m
  pool_worker "$k" "${SUITES[k]}" &
  POOL_PID[k]=$!
  set +m
  POOL_T0[k]=$SECONDS; POOL_ID[k]=$(pool_ident "${POOL_PID[k]}")
  POOL_START[k]=1; POOL_NEXT=$((k+1)); POOL_RUNNING=$((POOL_RUNNING+1))
  printf '%s\n' "${POOL_PID[k]}" > "$POOL_D/$k.pid"
}
pool_gone() { # INDEX: this worker is finished; a finish with no verdict file stops new suites too, and says what was OBSERVED about it
  local k=$1 alive=no st="" sg=""
  POOL_DONE[k]=1; POOL_RUNNING=$((POOL_RUNNING-1))
  if [[ ! -f "$POOL_D/$k.verdict" ]]; then
    : > "$POOL_D/stop"
    if kill -0 "${POOL_PID[k]}" 2>/dev/null; then
      if pool_same "$k"; then alive=yes; st="not reaped"; else st="the pid is now held by another process (start identity differs)"; fi
    else
      wait "${POOL_PID[k]}" 2>/dev/null; st=$?   # the status of a worker that already ended (127: not ours to wait for any more) # MUT:poolwait
      if (( st > 128 && st < 193 )); then sg=$(kill -l $((st - 128)) 2>/dev/null) || sg=""; fi
    fi
    POOL_WHY[k]="pid ${POOL_PID[k]}, still alive: $alive, wait status: ${st:-n/a}, $([[ -n "$sg" ]] && echo "signal observed: $sg" || echo "no signal observed"), ran $((SECONDS - ${POOL_T0[k]:-$SECONDS}))s"
  fi
}
pool_event() { # block until a worker may have reported (at most a second), then decide from STATE which workers are finished
  local line k
  # THE WAKE-UP LINE IS NEVER AN IDENTITY. `read -t` can return half a line (`1` of `17`, rc 142) and the next read the rest (`7`): a number taken from
  # the pipe once marked a RUNNING worker 7 dead. The read only wakes the scheduler; what is discarded cannot glue to anything, because nothing is kept.
  # the wait is 1 s; a test may shorten it, but only to a positive number below 1 (0 or text would return at once and spin the scheduler)
  local wake=1; [[ "${POOL_WAKE_T:-}" =~ ^0\.[0-9]*[1-9][0-9]*$ ]] && wake=$POOL_WAKE_T
  read -r -t "$wake" line <&3 2>/dev/null || : # MUT:poolwake
  for (( k = 0; k < POOL_NEXT; k++ )); do
    [[ -z "${POOL_DONE[k]:-}" ]] || continue
    # a worker writes its verdict BEFORE its exit trap wakes us: the verdict file, not the pipe, says it reported
    if [[ -f "$POOL_D/$k.verdict" ]]; then pool_gone "$k"; continue; fi # MUT:poolverdictstate
    if ! pool_live "$k"; then # MUT:poolscan
      pool_gone "$k"
      ! pool_may_signal "$k" || kill -KILL -- "-${POOL_PID[k]}" 2>/dev/null # what the dead worker left running (never a stranger that reused the pid)
    fi
  done
}
pool_timing() { # 0 when the per-suite line carries its seconds and cold|cached marker: asked for (SELFTEST_TIMES non-empty) or CI mode (the workflow's own env). Off, the line is exactly the sequential shape.
  [[ -n "${SELFTEST_TIMES:-}" ]] || ci_cache_mode
}
pool_emit() { # INDEX KIND: replay the suite's stdout; with timing on, the FIRST line (ok | cached | FAIL) gains ` <secs>s cold|cached` (the prefix stays, so a grep of `<suite> ok` still matches)
  local k=$1 kind=$2 secs="" mark=cold first="" rest=""
  if ! pool_timing; then cat "$POOL_D/$k.out"; return 0; fi
  { read -r secs <"$POOL_D/$k.secs"; } 2>/dev/null || secs="" # the redirect's own error (no file) is silenced too
  case $secs in ''|*[!0-9]*) secs='?' ;; esac # a timing that was not written is UNKNOWN (`?s`), never a believable 0s: the weights refresh skips it
  if [[ $kind == cached ]]; then mark=cached; fi
  { IFS= read -r first || true; rest=$(cat); } <"$POOL_D/$k.out"
  printf '%s %ss %s\n' "$first" "$secs" "$mark"
  if [[ -n "$rest" ]]; then printf '%s\n' "$rest"; fi
}
pool_flush() { # FINAL: replay, in LIST order, every suite whose worker is finished; stops at the first one still running (and, unless FINAL, at the first one not started)
  local k t kind=""
  while (( POOL_CURSOR < ${#SUITES[@]} )); do
    k=$POOL_CURSOR; t=${SUITES[k]}
    if [[ -n "${POOL_START[k]:-}" ]]; then [[ -n "${POOL_DONE[k]:-}" ]] || return 0 # MUT:poolorder
    else (( $1 )) || return 0; fi
    POOL_CURSOR=$((k+1))
    kind=""
    if [[ -n "${POOL_START[k]:-}" && -f "$POOL_D/$k.verdict" ]]; then IFS=$'\t' read -r _ kind <"$POOL_D/$k.verdict" 2>/dev/null || kind=""; fi
    if [[ -z "${POOL_START[k]:-}" ]]; then POOL_SKIP=$((POOL_SKIP+1)); continue; fi
    # interrupted: a worker the shutdown stopped has no verdict of its own to replay; it is counted in the summary line, not printed as a result
    if (( POOL_INTR )); then case $kind in ok|cached|fail) ;; *) POOL_KILLED=$((POOL_KILLED+1)); continue ;; esac; fi
    printf '  %-52s ' "${t##*/}"
    case $kind in
      ok|cached|fail)
        if [[ -f "$POOL_D/$k.out" && -f "$POOL_D/$k.err" ]]; then
          cat "$POOL_D/$k.err" >&2; pool_emit "$k" "$kind"
          case $kind in ok) POOL_N=$((POOL_N+1)) ;; cached) POOL_N=$((POOL_N+1)); POOL_NC=$((POOL_NC+1)) ;; *) POOL_F=$((POOL_F+1)) ;; esac # MUT:poolfailcount
        else echo "FAIL"; printf 'selftest-pool: the output files of %s are gone: a verdict without its output is a failure\n' "$t"; POOL_F=$((POOL_F+1)); fi ;; # MUT:poolgone
      *) echo "FAIL"; printf 'selftest-pool: no verdict for %s: its worker ended without one (%s): a suite without a verdict is a failure\n' "$t" "${POOL_WHY[k]:-${kind:-no observation recorded}}"; POOL_F=$((POOL_F+1)) ;; # MUT:poolnoverdict
    esac
  done
}
pool_guard() { # THE EXACTLY-ONCE GUARD: the verdict files must be exactly the launched suites, one record each, naming that suite. Prints each problem; returns 1 when there is one.
  local k t f base l first lines bad=0 stopped=0
  [[ -e "$POOL_D/stop" ]] && stopped=1
  for (( k = 0; k < ${#SUITES[@]}; k++ )); do
    t=${SUITES[k]}
    if [[ -n "${POOL_START[k]:-}" ]]; then
      if [[ ! -f "$POOL_D/$k.verdict" ]]; then echo "selftests: exactly-once guard: no verdict for $t"; bad=1; continue; fi
      lines=0; first=""
      while IFS= read -r l || [[ -n "$l" ]]; do lines=$((lines+1)); [[ $lines -gt 1 ]] || first=$l; done <"$POOL_D/$k.verdict"
      if (( lines != 1 )); then echo "selftests: exactly-once guard: $t has $lines verdict records, not one"; bad=1
      elif [[ "$first" != "$t"$'\t'* ]]; then echo "selftests: exactly-once guard: the verdict in slot $k does not name $t"; bad=1; fi
    elif (( ! stopped )); then echo "selftests: exactly-once guard: $t never started and no failure stopped the pool"; bad=1 # MUT:poolneverstarted
    fi
  done
  for f in "$POOL_D"/*verdict*; do
    [[ -e "$f" ]] || continue
    base=${f##*/}; k=${base%.verdict}
    case $k in ''|*[!0-9]*) echo "selftests: exactly-once guard: unexpected record $base"; bad=1; continue ;; esac
    if [[ "$base" != "$k.verdict" || -z "${POOL_START[k]:-}" ]]; then echo "selftests: exactly-once guard: unexpected record $base"; bad=1; fi
  done
  return "$bad"
}
pool_main() { # JOBS: the pool; returns the step's exit status
  local jobs=$1 total=${#SUITES[@]} k guard_bad=0 line signame
  POOL_PID=(); POOL_START=(); POOL_DONE=(); POOL_T0=(); POOL_WHY=(); POOL_ID=()
  POOL_NEXT=0 POOL_RUNNING=0 POOL_CURSOR=0 POOL_N=0 POOL_NC=0 POOL_F=0 POOL_SKIP=0 POOL_SIG="" POOL_INTR=0 POOL_KILLED=0
  POOL_D="" # the traps first: no window between the directory's creation and its cleanup (pool_exit copes with an empty POOL_D)
  trap pool_exit EXIT
  trap 'pool_sig 130' INT # MUT:trapint
  trap 'pool_sig 143' TERM
  trap 'pool_sig 129' HUP
  POOL_D=$(mktemp -d "${TMPDIR:-/tmp}/st.XXXXXX") || { echo "evidence-record: cannot create the pool's directory under ${TMPDIR:-/tmp}" >&2; POOL_D=""; return 2; }
  mkfifo "$POOL_D/q" && exec 3<>"$POOL_D/q" || { echo "evidence-record: cannot create the pool's wake-up pipe" >&2; return 2; }
  # A signal only sets POOL_SIG (the traps above); this loop looks at it before it launches anything and after every wait.
  while (( POOL_NEXT < total )); do
    [[ -z "$POOL_SIG" ]] || break # MUT:poolsigcheck
    if (( POOL_RUNNING >= jobs )); then pool_event; pool_flush 0; continue; fi # MUT:poolbound
    [[ ! -e "$POOL_D/stop" ]] || break # a failure is known: nothing new starts # MUT:poolstop
    pool_launch "$POOL_NEXT"
  done
  while (( POOL_RUNNING > 0 )) && [[ -z "$POOL_SIG" ]]; do pool_event; pool_flush 0; done
  if [[ -n "$POOL_SIG" ]]; then
    # INTERRUPTED: the shutdown, outside any trap and with every wait bounded; a second signal only finds POOL_SIG already set
    POOL_INTR=1
    pool_halt
    pool_flush 1
    case $POOL_SIG in 130) signame=INT ;; 143) signame=TERM ;; *) signame=HUP ;; esac
    echo "selftests: interrupted by $signame: $POOL_F failed, $POOL_N passed, $POOL_KILLED stopped mid-run, $POOL_SKIP not started"
    return "$POOL_SIG"
  fi
  for (( k = 0; k < POOL_NEXT; k++ )); do { wait "${POOL_PID[k]}"; } 2>/dev/null; done
  pool_flush 1
  pool_guard || guard_bad=1 # MUT:poolguard
  if (( POOL_F > 0 || guard_bad )); then
    line="selftests: $POOL_F failed, $POOL_N passed"
    if (( POOL_NC > 0 )); then line="$line ($POOL_NC cached)"; fi
    if (( POOL_SKIP > 0 )); then line="$line, $POOL_SKIP not started after the first failure"; fi
    echo "$line"
    return 1
  fi
  print_summary "$POOL_N" "$POOL_NC"
}
run_suites_pool() { # JOBS: pool_main, then the directory and the traps are gone whatever it returned
  local rc
  pool_main "$1"; rc=$?
  pool_exit; POOL_D="" # before the traps are reset: no window with the default handlers and a live directory
  trap - EXIT INT TERM HUP
  if [[ -n "$POOL_SIG" && "$rc" != "$POOL_SIG" ]]; then echo "selftests: interrupted after the last suite finished" >&2; rc=$POOL_SIG; fi # a signal that arrived after the loops: still honoured
  return "$rc"
}
# SHARDS (`--shard-plan N`, `--run selftests --shard i/N`, `--list suites`): the suite list split over N parallel CI jobs.
# The plan is LPT bin packing: suites by weight (benchmarks/selftest-weights.tsv, `suite<TAB>seconds`; every suite
# must have a row, or the plan REFUSES (exit 2, naming the suites: a new suite is weighed with scripts/selftest-weights.sh
# from a run-once results file) descending then by path, each into the lightest bin so far (lowest index on a tie). It is a
# pure function of the tree (plus SHARD_BASE, below): no clock, no randomness. Every suite lands in exactly one index 0..N-1.
# CACHE-AWARE (SHARD_BASE=<git ref>, set by the PR workflow; unset = the plan above, byte for byte). The gate cache is a per-shard bundle
# (`gate-cache-v1-...-shard<i>-...`, restored INSIDE each shard job), so plan time cannot read it; it predicts instead: a suite whose
# declared inputs (the same --inputs the cache keys, cache_inputs) are untouched between SHARD_BASE and HEAD is a predicted HIT. A predicted
# hit is STICKY (keeps the bin the unset plan gives it, the bin whose bundle master saved it in, or the hit would turn into a miss) and
# weighs SHARD_HIT_WEIGHT seconds (default 1); only the other suites are re-packed (LPT) onto the bins that the hits leave lightest.
# Every shard computes the same plan from the same checkout (fetch-depth 0 + the same SHARD_BASE); a wrong prediction costs balance only,
# never a suite: the accounting (each suite in exactly one bin) is the same code path.
SHARD_WEIGHTS=benchmarks/selftest-weights.tsv
# THE MODEL (benchmarks/shard-model.tsv, fitted by scripts/shard-model.py, `make shard-model-fit`): shard wall = a * sum(weights) + b * max(weight) + c.
# The packing minimises the model's wall instead of the plain sum: each suite goes to the bin where a * (load + w) + b * max(bin max, w) is lowest
# (lowest index on a tie). An absent or unreadable model file, or a = 1 and b = 0: the plain LPT above, byte for byte. The model's own check is
# `scripts/shard-model.py check` (make shard-plan-check): ONE model for the packing and the budget.
SHARD_MODEL_FILE=benchmarks/shard-model.tsv
shard_hits() { # prints the predicted-hit suites, one per line; nothing when SHARD_BASE is unset (or does not resolve: then the plain plan)
  local t w ins
  if [[ -n "${SHARD_HITS_FILE:-}" ]]; then cat -- "$SHARD_HITS_FILE" 2>/dev/null; return 0; fi # the explicit list (tests, simulation): one suite per line, used as given
  [[ -n "${SHARD_BASE:-}" ]] || return 0
  git rev-parse --verify --quiet "${SHARD_BASE}^{commit}" >/dev/null 2>&1 || return 0 # MUT:hitbase
  for t in ${SUITES[@]+"${SUITES[@]}"}; do
    cache_inputs "$t" 2>/dev/null || continue
    ins=(); for w in ${CFLAGS[@]+"${CFLAGS[@]}"}; do case "$w" in --inputs|--tool|--env) ;; *) ins+=("$w") ;; esac; done
    (( ${#ins[@]} > 0 )) || continue
    git diff --quiet "$SHARD_BASE" HEAD -- ${ins[@]+"${ins[@]}"} 2>/dev/null && printf '%s\n' "$t"
  done
  return 0
}
shard_plan() { # N: prints `index<TAB>suite` for every suite of SUITES, grouped by index, resolve order within one index
  local hits; hits=$(shard_hits)
  printf '%s\n' ${SUITES[@]+"${SUITES[@]}"} | SHARD_HITS_LIST="$hits" LC_ALL=C awk -v n="$1" -v wf="$SHARD_WEIGHTS" -v hitw="${SHARD_HIT_WEIGHT:-1}" -v mf="$SHARD_MODEL_FILE" '
    # weights-awk:begin (byte-identical in evidence-record.sh, prepush-guard.sh and land-lock.sh; the rule of scripts/weights-validate.py, pinned by selftest-weights-refresh-selftest.sh; run it under LC_ALL=C)
    function wrow(l,   f) { # 0 skipped, 1 a valid row (wsuite, wval), 2 refused: TAB and printable ASCII only (CR, NEL, U+2028, non-ASCII refused even in a comment), `suite<TAB>seconds`, 1 <= seconds <= 1e300
      if (l ~ /[^\t -~]/) return 2
      if (l ~ /^[ \t]*(#|$)/) return 0
      if (split(l, f, "\t") != 2 || f[1] == "" || f[2] !~ /^[0-9]+(\.[0-9]+)?$/ || f[2] + 0 < 1 || f[2] + 0 > 1e300) return 2
      wsuite = f[1]; wval = f[2] + 0; return 1
    }
    function wload(wf,   l, r, v, n) { # fills w[suite]; 0 ok, 2 refused (wbad says why, wline the row): a file with no row at all, or unreadable, is refused
      n = 0
      while ((r = (getline l < wf)) > 0) { v = wrow(l); if (v == 2) { wbad = "malformed row"; wline = l; close(wf); return 2 } if (v == 1) { n++; w[wsuite] = wval } }
      close(wf)
      if (r < 0) { wbad = "cannot read"; return 2 }
      if (n == 0) { wbad = "no weight row (an empty or comment-only file is refused)"; return 2 }
      return 0
    }
    # weights-awk:end
    function cost(bb, ww) { return ma * (load[bb] + ww) + mb * ((mx[bb] > ww ? mx[bb] : ww)) }
    function put(ii, bb) { asg[ii] = bb; load[bb] += wt[ii]; if (wt[ii] > mx[bb]) mx[bb] = wt[ii] }
    BEGIN {
      ma = 1; mb = 0
      if (mf != "" && (getline l < mf) >= 0) { # the model: a and b; a missing or unreadable file is the plain plan
        do { split(l, g, "\t"); if (g[1] == "a" && g[2] ~ /^-?[0-9.]+$/) { ma = g[2] + 0; hasa = 1 } else if (g[1] == "b" && g[2] ~ /^-?[0-9.]+$/) { mb = g[2] + 0; hasb = 1 } } while ((getline l < mf) > 0)
        close(mf)
        if (!hasa || !hasb || ma <= 0 || mb < 0) { ma = 1; mb = 0 }
      }

      if (wload(wf)) { print "evidence-record: " wf ": " wbad (wline != "" ? ": " wline : "") " (CR / non-ASCII / not `suite<TAB>seconds` with 1 <= seconds <= 1e300; same rule as scripts/weights-validate.py, pinned by selftest-weights-refresh-selftest.sh)" > "/dev/stderr"; bad = 1; exit 2 }
    }
    { s[++m] = $0; o[m] = m; if ($0 in w) wt[m] = w[$0]; else { miss = miss " " $0; wt[m] = 0 } }
    END {
      if (bad) exit 2
      if (miss != "") { print "evidence-record: " wf ": no weight row for:" miss " -- run scripts/selftest-weights.sh on a results file of a full run" > "/dev/stderr"; exit 2 }
      for (i = 2; i <= m; i++) { # insertion sort of o[]: weight descending, then path ascending
        x = o[i]; j = i - 1
        while (j >= 1 && (wt[o[j]] < wt[x] || (wt[o[j]] == wt[x] && s[o[j]] > s[x]))) { o[j+1] = o[j]; j-- }
        o[j+1] = x
      }
      for (b = 0; b < n; b++) { load[b] = 0; mx[b] = 0 }
      for (i = 1; i <= m; i++) {
        best = 0
        for (b = 1; b < n; b++) if (cost(b, wt[o[i]]) < cost(best, wt[o[i]])) best = b
        put(o[i], best)
      }
      hits = ENVIRON["SHARD_HITS_LIST"] # newline-separated; an awk -v cannot carry a newline portably
      if (hits != "") { # cache-aware second pass: predicted hits keep their bin at hitw, the rest is re-packed onto what they leave
        nh = split(hits, hl, "\n"); for (i = 1; i <= nh; i++) ish[hl[i]] = 1
        for (b = 0; b < n; b++) { load[b] = 0; mx[b] = 0 }
        for (i = 1; i <= m; i++) if (s[i] in ish) load[asg[i]] += hitw
        for (i = 1; i <= m; i++) {
          if (s[o[i]] in ish) continue
          best = 0
          for (b = 1; b < n; b++) if (cost(b, wt[o[i]]) < cost(best, wt[o[i]])) best = b
          put(o[i], best)
        }
      }
      for (b = 0; b < n; b++) for (i = 1; i <= m; i++) if (asg[i] == b) print b "\t" s[i]
    }'
}
shard_manifest() { # I N: the manifest of one shard (header: shard, i, N, run id, HEAD; then one `suite<TAB>path` per suite)
  local i="$1" n="$2" f hd t tmp old _k="" _i="" _n="" rid="" _h=""
  hd=$(git rev-parse HEAD 2>/dev/null) || hd=unknown
  f=".evidence/shard-$i-of-$n.tsv"
  mkdir -p .evidence || return 2
  # a manifest of ANOTHER run (a different run id, or one that cannot be read) is stale and would fail every later attest: remove it.
  # A manifest of THIS run id (another shard's) is never touched.
  for old in .evidence/shard-*-of-*.tsv; do
    [[ -f "$old" ]] || continue
    _k=""; rid=""
    IFS=$'\t' read -r _k _i _n rid _h <"$old" || true
    [[ "$_k" == shard && "$rid" == "${EVIDENCE_RUN_ID:-}" ]] || rm -f "$old"
  done
  # the temp name is unique and unpredictable (O_EXCL), never "$f.tmp.$$": a symlink planted at a guessable name would be followed by `>`
  tdir=$(dirname "$f"); tbase=$(basename "$f")
  tmp=$(mktemp "$tdir/.$tbase.XXXXXX") || return 2
  # the in-flight temp is removed on INT, TERM and EXIT too (a signal mid-write would leave it): the traps in force are read first, CHAINED
  # (their command runs after our rm) and put back on return, so whatever cleanup a caller installed still runs. A signal with no prior trap
  # is re-raised with the default action, so the process still dies of it.
  local _o _rc=0 _sig
  SHARD_TMP=$tmp
  for _sig in EXIT INT TERM; do
    _o=$(trap -p "$_sig"); SHARD_PREV_TRAP=""
    [[ -z "$_o" ]] || { eval "set -- $_o"; SHARD_PREV_TRAP=${3:-}; }
    case "$_sig" in EXIT) SHARD_PREV_EXIT=$SHARD_PREV_TRAP ;; INT) SHARD_PREV_INT=$SHARD_PREV_TRAP ;; *) SHARD_PREV_TERM=$SHARD_PREV_TRAP ;; esac
  done
  trap 'rm -f "${SHARD_TMP:-}"; eval "${SHARD_PREV_EXIT:-}"' EXIT
  trap 'rm -f "${SHARD_TMP:-}"; if [[ -n "${SHARD_PREV_INT:-}" ]]; then eval "$SHARD_PREV_INT"; else trap - INT; kill -INT $$; fi' INT
  trap 'rm -f "${SHARD_TMP:-}"; if [[ -n "${SHARD_PREV_TERM:-}" ]]; then eval "$SHARD_PREV_TERM"; else trap - TERM; kill -TERM $$; fi' TERM
  { { printf 'shard\t%s\t%s\t%s\t%s\n' "$i" "$n" "${EVIDENCE_RUN_ID:-}" "$hd"; for t in ${SUITES[@]+"${SUITES[@]}"}; do printf 'suite\t%s\n' "$t"; done; } > "$tmp" \
    && chmod "$(printf '%03o' $((0666 & ~0$(umask))))" "$tmp"; } || _rc=2
  if (( _rc == 0 )) && [[ -d "$f" ]]; then # mv would move the manifest INSIDE a directory with rc 0 (mv -T is GNU-only)
    echo "evidence-record: $f is a directory, not a manifest file" >&2; _rc=2
  fi
  (( _rc != 0 )) || mv -f "$tmp" "$f" || _rc=2
  (( _rc == 0 )) || rm -f "$tmp"
  SHARD_TMP=""
  for _sig in EXIT INT TERM; do # put the callers' traps back
    case "$_sig" in EXIT) _o=$SHARD_PREV_EXIT ;; INT) _o=$SHARD_PREV_INT ;; *) _o=$SHARD_PREV_TERM ;; esac
    if [[ -n "$_o" ]]; then trap -- "$_o" "$_sig"; else trap - "$_sig"; fi
  done
  return "$_rc"
}
run_suites() {
  local jobs
  case "${GATE_CACHE:-}" in ""|off|on|readonly|verify) ;; *) echo "evidence-record: GATE_CACHE='${GATE_CACHE}' is not valid; accepted values: on, readonly, verify (use the cache), off (never), or unset/empty (= on)" >&2; return 2 ;; esac # MUT:garbage
  jobs=${SELFTEST_JOBS-}
  if [[ -z "$jobs" ]]; then jobs=$(cpu_jobs)
  else case $jobs in *[!0-9]*|0*|?????*) echo "evidence-record: SELFTEST_JOBS='$jobs' is not valid; it must be a positive integer (1 to 9999), or unset/empty for min(4, CPUs)" >&2; return 2 ;; esac; fi # MUT:badjobs
  case "${GATE_CACHE:-}" in on|readonly|verify) if cache_refused; then echo "gate-cache: not used: $CACHE_WHY" >&2; fi ;; esac # MUT:explicit
  resolve_suites || { echo "$SUITE_ERR" >&2; return 2; }
  if [[ -n "$shard_n" ]]; then
    local plan idx t mine=()
    plan=$(shard_plan "$shard_n") || return 2
    while IFS=$'\t' read -r idx t; do [[ "$idx" == "$shard_i" ]] && mine+=("$t"); done <<<"$plan"
    SUITES=(${mine[@]+"${mine[@]}"})
    shard_manifest "$shard_i" "$shard_n" || { echo "evidence-record: cannot write the shard manifest under .evidence/" >&2; return 2; }
    echo "selftests: shard $shard_i/$shard_n: ${#SUITES[@]} suite(s)"
    (( ${#SUITES[@]} > 0 )) || return 0 # more shards than suites: an empty slice is a pass, and its manifest says so
  fi
  if (( jobs > ${#SUITES[@]} )); then jobs=${#SUITES[@]}; fi
  local srcr
  if (( jobs <= 1 )); then run_suites_seq; else run_suites_pool "$jobs"; fi
  srcr=$?
  (( srcr == 0 )) || return "$srcr"
  mutation_evidence_step
}
ids_of_group() { local e; for e in "${GATES[@]}"; do [[ "$1" == all || "$(gate_group "${e%%|*}")" == "$1" ]] && printf '%s\n' "${e%%|*}"; done; return 0; }
if [[ "$list_group" == suites ]]; then resolve_suites || { echo "$SUITE_ERR" >&2; exit 2; }; printf '%s\n' ${SUITES[@]+"${SUITES[@]}"}; exit 0; fi
if [[ -n "$plan_n" ]]; then resolve_suites || { echo "$SUITE_ERR" >&2; exit 2; }; shard_plan "$plan_n"; exit $?; fi
if [[ "$list_group" == cached ]]; then list_cached; exit $?; fi
if [[ -n "$list_group" ]]; then ids_of_group "$list_group"; exit 0; fi
if (( run_mode )); then
  PLAN=()
  for a in ${TARGETS[@]+"${TARGETS[@]}"}; do
    case "$a" in
      gates)      while IFS= read -r i; do PLAN+=("gate:$i"); done < <(ids_of_group main) ;;
      check-fast) while IFS= read -r i; do PLAN+=("gate:$i"); done < <(ids_of_group pre; ids_of_group main) ;;
      selftests)  PLAN+=("suites") ;;
      *) gate_cmd "$a" >/dev/null || { echo "evidence-record: unknown gate id or target '$a'" >&2; exit 2; }; PLAN+=("gate:$a") ;;
    esac
  done
  (( ${#PLAN[@]} > 0 )) || { echo "evidence-record: nothing to run" >&2; exit 2; }
  # pids_report: the container's process high-water mark next to its limit, on ONE line, whenever the cgroup says (cgroup v2). Within 10 % of a finite limit is a WARNING
  # (a thread-starved tool aborts: the Rust coreutils sort does, with rc 134), never a failure of its own.
  pids_report() {
    local pk="" mx=""
    [[ -r /sys/fs/cgroup/pids.peak && -r /sys/fs/cgroup/pids.max ]] || return 0
    read -r pk </sys/fs/cgroup/pids.peak 2>/dev/null || return 0; read -r mx </sys/fs/cgroup/pids.max 2>/dev/null || return 0
    printf 'evidence-record: pids peak %s of max %s\n' "$pk" "$mx"
    if [[ "$pk" =~ ^[0-9]+$ && "$mx" =~ ^[0-9]+$ ]] && (( mx > 0 && pk * 10 >= mx * 9 )); then
      local need=64; while (( need <= pk * 2 )); do need=$((need * 2)); done # the next power of two above twice the peak
      printf 'evidence-record: WARNING the pids peak %s is within 10%% of the limit %s: a tool that cannot start a thread aborts (sort: rc 134). Use --pids-limit %s or more\n' "$pk" "$mx" "$need" >&2
    fi
  }
  for step in ${PLAN[@]+"${PLAN[@]}"}; do
    if [[ "$step" == suites ]]; then run_suites; rc=$?; else run_one_gate "${step#gate:}"; rc=$?; fi
    (( rc == 0 )) || { case " ${TARGETS[*]} " in *" check-fast "*) pids_report ;; esac; exit "$rc"; }
  done
  case " ${TARGETS[*]} " in *" check-fast "*) pids_report ;; esac
  exit 0
fi

# canon_text CMD: the canonical command string (CANON) of a GATES entry, by run-once.sh's own `canon`
CANON=""
canon_text() { gate_argv "$1"; CANON=$(canon ${ARGV[@]+"${ARGV[@]}"}); }

# attest_prepare: ONE resolve-set for everything attest mode will ask (every gate except
# probe-selftests, plus one `selftest:<suite>` want per suite): the tree identity is measured once.
# Fills RID[] / RREST[] (`kind<TAB>...` per id).
RID=(); RREST=()
attest_prepare() {
  local gt name cmd t want="" out id rest
  for gt in "${GATES[@]}"; do
    name="${gt%%|*}"; cmd="${gt#*|}"
    [[ "$(gate_group "$name")" == agg ]] && continue
    canon_text "$cmd"; want+="$name"$'\t'"$CANON"$'\n'
  done
  for t in ${SUITES[@]+"${SUITES[@]}"}; do CANON=$(canon bash "$t"); want+="selftest:$t"$'\t'"$CANON"$'\n'; done
  out=$(printf '%s' "$want" | resolve_set)
  while IFS=$'\t' read -r id rest; do
    [[ -n "$id" ]] || continue
    RID+=("$id"); RREST+=("$rest")
  done <<<"$out"
}
RESLINE=""
res_for() { local i; RESLINE=""; for (( i = 0; i < ${#RID[@]}; i++ )); do [[ "${RID[$i]}" == "$1" ]] && { RESLINE="${RREST[$i]}"; return 0; }; done; return 1; }

# CACHE HITS IN THE ATTEST. A suite served from the cache in CI mode has no results line: its record is a line `v1 suite key12 run mode` in
# cache-hits.tsv beside the results file (record_cache_hit). The attest accepts, for a suite, EITHER an executed line OR exactly one hit record
# that is well-formed (12 hex key, THIS run id, mode readonly or verify), under GATE_CACHE_CI=1, for a suite the CURRENT rule says is cacheable.
# Both for one suite, a record for a suite that is not cacheable (forged or stale sidecar), or a malformed record: the attest FAILS.
suite_cacheable() { # SUITE: 0 when the current rule caches it (an explicit CACHED_SUITES entry, or a measured row of the tsv)
  local e
  for e in ${CACHED_SUITES[@]+"${CACHED_SUITES[@]}"}; do [[ "${e%%|*}" == "$1" ]] && return 0; done
  case "$1" in *-selftest.sh) ;; *) return 1 ;; esac # MUT:slice2
  tsv_row "$1"
}
hits_file() { local f="${EVIDENCE_RESULTS:-.evidence/results.tsv}"; case "$f" in */*) printf '%s' "${f%/*}/cache-hits.tsv" ;; *) printf 'cache-hits.tsv' ;; esac; }
hit_for() { # SUITE: 0 usable hit; 1 no usable record; 2 the record's key is not the lookup key its shard computed (cache-keys.tsv)
  local f kf n kk; f=$(hits_file); kf=${f%cache-hits.tsv}cache-keys.tsv
  [[ -f "$f" && "${GATE_CACHE_CI:-}" == 1 && -n "${EVIDENCE_RUN_ID:-}" ]] || return 1
  n=$(awk -F'\t' -v t="$1" -v run="$EVIDENCE_RUN_ID" 'NF == 5 && $1 == "v1" && $2 == t && $3 ~ /^[0-9a-f]{12}$/ && $4 == run && ($5 == "readonly" || $5 == "verify") { c++; k = $3 } END { if (c == 1) print k }' "$f")
  [[ -n "$n" ]] || return 1
  kk=""; [[ ! -f "$kf" ]] || kk=$(awk -F'\t' -v t="$1" -v run="$EVIDENCE_RUN_ID" 'NF == 4 && $1 == "v1" && $2 == t && $4 == run { print $3 }' "$kf") # MUT:keyrun
  [[ "$kk" == "$n" ]] || return 2 # MUT:keycmp
  return 0
}
hits_forged() { # 0 (and HITS_WHY set) when the sidecar holds a malformed record or one for a suite the current rule does not cache
  local f k t rest
  f=$(hits_file); HITS_WHY=""
  [[ -s "$f" ]] || return 1
  while IFS=$'\t' read -r k t rest || [[ -n "$k" ]]; do
    if [[ "$k" != v1 || -z "$t" ]]; then HITS_WHY="cache-hits.tsv: malformed record"; return 0; fi
    suite_cacheable "$t" || { HITS_WHY="cache-hits.tsv: record for $t, which the current rule does not cache (forged or stale sidecar)"; return 0; } # MUT:hitforged
  done <"$f"
  return 1
}
# attest_selftests: `probe-selftests` is never taken from an aggregate line (there is none).
# It is attested only when EVERY suite of the resolved list has its own trusted line
# of this run (same id, command `bash <suite>`, tree, run id, in time, no conflict), and its
# verdict is derived from those lines. Sets ST_RC, ST_EV, ST_N, ST_DUR, ST_UTC; on failure sets why.
attest_selftests() {
  local t kind r1 r2 r3 r4 r5 r6 failed=""
  [[ -z "$SUITE_ERR" ]] || { why="suite-list: $SUITE_ERR"; return 1; }
  (( ${#SUITES[@]} > 0 )) || { why="no-suite-list"; return 1; }
  ST_DUR=0; ST_UTC=""; ST_N=0
  local have hr hits=() HITS_WHY=""
  if hits_forged; then why="$HITS_WHY"; return 1; fi
  for t in ${SUITES[@]+"${SUITES[@]}"}; do
    have=0; if res_for "selftest:$t"; then have=1; [[ "${RESLINE%%$'\t'*}" != miss ]] || have=0; fi # a `miss` row is resolve_set's "no line of this run"
    hit_for "$t"; hr=$?
    if (( hr == 2 )); then why="suite $t: its cache hit record's key is not the lookup key its shard computed (made-up or stale record)"; return 1; fi
    if (( hr == 0 )); then # MUT:hitused
      if (( have )); then why="suite $t: has an executed line AND a cache hit record"; return 1; fi # MUT:hitboth
      hits+=("$t"); ST_N=$((ST_N+1)); continue
    fi
    res_for "selftest:$t" || { why="suite $t: not-asked"; return 1; }
    IFS=$'\t' read -r kind r1 r2 r3 r4 r5 r6 <<<"$RESLINE"
    if [[ "$kind" != attested ]]; then why="suite $t: ${r1:-unresolved}"; return 1; fi
    [[ "$r1" == 0 ]] || failed+="${failed:+, }$t (exit $r1)"
    ST_DUR=$((ST_DUR + r3)); ST_UTC="$r5"; ST_N=$((ST_N+1))
  done
  if [[ -n "$failed" ]]; then ST_RC=1; ST_EV="failing suite(s): $failed"; else ST_RC=0; ST_EV="${ST_N} suites, each with its own passing line of this run"; fi
  if (( ${#hits[@]} > 0 )); then
    printf 'attested from cache: %d suite(s): %s\n' "${#hits[@]}" "${hits[*]}" >&2
    ST_EV+="; attested from cache (NOT executed in this run): ${#hits[@]} suite(s): ${hits[*]}"
  fi
  return 0
}

# SHARDED / CI ATTEST: when the suites ran as shards (manifests `.evidence/shard-<i>-of-<N>.tsv` exist), or under CI with a
# run id, or (duplicates only) with a run id, `probe-selftests` is judged strictly (a shard that is missing must never turn into a silent re-execution of
# everything):
#   * every suite of the resolved list has exactly ONE line of this run on this tree: a duplicate (even with the same exit)
#     FAILS, with a run id set; a missing one FAILS when there are manifests or CI is set (locally, with no manifests, a
#     missing suite still falls back to executing, as before);
#   * with manifests: indices 0..N-1 each present once, one N, this run id, this HEAD, slices disjoint, union = the list.
# SHARD_ERR is empty when all of that holds, else it names what is missing or duplicated; SHARD_STRICT=1 when a gate that
# cannot be attested must FAIL instead of being executed.
SHARD_ERR=""; SHARD_STRICT=0; SHARD_MANIFESTS=()
attest_shard_checks() {
  local f b i n fi_ fn_ rid hd t kind head_now="" nmax="" lines seen=" " idxs=" " ran miss="" dup="" extra="" tree
  SHARD_ERR=""; SHARD_STRICT=0; SHARD_MANIFESTS=()
  for f in .evidence/shard-*-of-*.tsv; do [[ -f "$f" ]] && SHARD_MANIFESTS+=("$f"); done
  [[ -z "${CI:-}" || -z "${EVIDENCE_RUN_ID:-}" ]] || SHARD_STRICT=1 # CI without a run id attests nothing anyway: it keeps the old path (execute)
  (( ${#SHARD_MANIFESTS[@]} == 0 )) || SHARD_STRICT=1
  [[ -n "${EVIDENCE_RUN_ID:-}" || $SHARD_STRICT == 1 ]] || return 0
  (( ${#SUITES[@]} > 0 )) || return 0 # the suite-list error is reported by attest_selftests
  # (1) one line per suite: counted over the well-formed lines of THIS run on THIS tree
  tree=$(tree_id 2>/dev/null) || tree=""
  if [[ -n "$tree" && -s "${EVIDENCE_RESULTS:-.evidence/results.tsv}" ]]; then
    dup=$(awk -F'\t' -v run="${EVIDENCE_RUN_ID:-}" -v tree="$tree" 'NF == 14 && $1 == "v3" && $10 == run && $9 == tree && $2 ~ /^selftest:/ { c[$2]++ } END { for (k in c) if (c[k] > 1) printf "%s(x%d) ", substr(k, 10), c[k] }' "${EVIDENCE_RESULTS:-.evidence/results.tsv}")
    [[ -z "$dup" ]] || SHARD_ERR="duplicate line(s) for this run, each suite must have exactly one: ${dup% }"
  fi
  # (2) the manifests
  if (( ${#SHARD_MANIFESTS[@]} > 0 )); then
    head_now=$(git rev-parse HEAD 2>/dev/null) || head_now=unknown
    for f in ${SHARD_MANIFESTS[@]+"${SHARD_MANIFESTS[@]}"}; do
      b=${f##*/shard-}; b=${b%.tsv}; fi_=${b%%-of-*}; fn_=${b#*-of-}
      case "$fi_$fn_" in ""|*[!0-9]*) SHARD_ERR+="${SHARD_ERR:+; }manifest $f: file name is not shard-<i>-of-<N>.tsv"; continue ;; esac
      lines=0
      while IFS=$'\t' read -r kind i n rid hd || [[ -n "$kind" ]]; do
        lines=$((lines+1))
        if (( lines == 1 )); then
          if [[ "$kind" != shard || "$i" != "$fi_" || "$n" != "$fn_" ]]; then SHARD_ERR+="${SHARD_ERR:+; }manifest $f: header says shard $i of $n, not what its name says"; break; fi
          [[ -z "$nmax" ]] && nmax=$n
          [[ "$n" == "$nmax" ]] || SHARD_ERR+="${SHARD_ERR:+; }manifest $f: N=$n but another manifest says N=$nmax"
          [[ "$rid" == "${EVIDENCE_RUN_ID:-}" ]] || SHARD_ERR+="${SHARD_ERR:+; }manifest $f: run id '$rid' is not this run's '${EVIDENCE_RUN_ID:-}' (a stale manifest of another run or CI attempt: in CI re-run ALL jobs, never only the failed ones; locally delete .evidence/shard-*-of-*.tsv)"
          [[ "$hd" == "$head_now" ]] || SHARD_ERR+="${SHARD_ERR:+; }manifest $f: HEAD ${hd:0:12} is not this checkout's ${head_now:0:12}"
          # one index twice cannot be a clean state: the same N means the same file name (one file), another N is the check above
          idxs="$idxs$i "
        else
          t=$i # the second column of a `suite<TAB>path` row
          if [[ "$kind" != suite || -z "$t" ]]; then SHARD_ERR+="${SHARD_ERR:+; }manifest $f: line $lines is not suite<TAB>path"; continue; fi
          case "$seen" in *" $t "*) SHARD_ERR+="${SHARD_ERR:+; }suite $t is in more than one shard slice" ;; esac
          seen="$seen$t "
        fi
      done <"$f"
      (( lines > 0 )) || SHARD_ERR+="${SHARD_ERR:+; }manifest $f: empty"
    done
    if [[ -n "$nmax" ]]; then
      for (( i = 0; i < nmax; i++ )); do case "$idxs" in *" $i "*) ;; *) miss+="$i " ;; esac; done
      [[ -z "$miss" ]] || SHARD_ERR+="${SHARD_ERR:+; }shard manifest(s) missing for index ${miss% } of $nmax"
      for t in $idxs; do (( t < nmax )) || extra+="$t "; done
      [[ -z "$extra" ]] || SHARD_ERR+="${SHARD_ERR:+; }shard index ${extra% } is outside 0..$((nmax-1))"
    fi
    ran=" ${SUITES[*]} "; miss=""
    for t in ${SUITES[@]+"${SUITES[@]}"}; do case "$seen" in *" $t "*) ;; *) miss+="$t " ;; esac; done
    [[ -z "$miss" ]] || SHARD_ERR+="${SHARD_ERR:+; }suite(s) in no shard slice: ${miss% }"
    miss=""
    for t in $seen; do case "$ran" in *" $t "*) ;; *) miss+="$t " ;; esac; done
    [[ -z "$miss" ]] || SHARD_ERR+="${SHARD_ERR:+; }slice suite(s) not in the resolved list: ${miss% }"
  fi
  return 0
}

# JSON string escaping in pure bash: no interpreter start per field (the selftest drives this
# script dozens of times). Backslash first, then the quote and the three common controls; any
# other control character becomes `?` so the output is always valid JSON.
jstr() {
  local s="$1"
  s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\n'/\\n}; s=${s//$'\r'/\\r}; s=${s//$'\t'/\\t}
  s=${s//[[:cntrl:]]/?}
  printf '"%s"' "$s"
}

sha=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
# WHAT is dirty, not just THAT it is. The first version recorded a bare
# tree_clean:false, and the CI run that produced it was unactionable: the record
# said the attestation was void and gave nobody a way to find out why. Measured
# 2026-08-29 on run 33284769197 -- a fresh CI checkout produced
# dirty-d480857-*.json and there was no way to tell from the artifact what had
# touched the tree.
# .prod/evidence is EXCLUDED from the cleanliness question, and that is not a
# convenience. It is this script's own output directory: gitignored, created by
# this run, and present precisely because the record is being written. Letting it
# count means the record's existence is what voids the record -- the second
# invocation could never produce an attestation, and the first only by accident.
# Reproduced locally: with the tree otherwise clean, `git status --porcelain`
# returned exactly `?? .prod/evidence/`.
#
# .evidence is the same kind of thing: the results file run-once.sh appends to.
#
# Everything else still counts, and is NAMED in the record: a bare
# tree_clean:false says the attestation is void and gives nobody a way to find
# out why. Measured 2026-08-29 on CI run 33284769197, whose artifact was
# dirty-d480857-*.json from a fresh checkout with no way to tell what touched it.
dirty_paths=$(git status --porcelain 2>/dev/null | grep -vE '^\?\? (\.prod/evidence|\.evidence)/?$' | head -20)
if [[ -n "$dirty_paths" ]]; then
  tree_clean=false
  record=".prod/evidence/dirty-${sha}-$(date -u +%Y%m%dT%H%M%SZ).json"
else
  tree_clean=true
  record=".prod/evidence/$sha.json"
fi
mkdir -p .prod/evidence || exit 2

if (( attest )); then resolve_suites || true; attest_prepare; attest_shard_checks; fi
passes=0; fails=0; n_exec=0; n_att=0
declare -a LINES=()
for gt in "${GATES[@]}"; do
  name="${gt%%|*}"; cmd="${gt#*|}"; grp=$(gate_group "$name")
  src=executed; why=""; rline=null; from=""; ev=""; rc=0
  if (( attest )); then
    if [[ "$grp" == agg ]]; then
      ST_RC=0; ST_EV=""
      if [[ -n "$SHARD_ERR" ]]; then
        src=rejected; rc=1; ev="sharded/CI attest refused: $SHARD_ERR" # never executed in its place: the evidence is wrong, not absent
      elif attest_selftests; then
        src=attested; rc=$ST_RC; ev=$ST_EV
        from=$(printf '{ "results_file": %s, "derived_from_suites": %s, "duration_ms": %s, "recorded_utc": "%s" }' \
          "$(jstr "${EVIDENCE_RESULTS:-.evidence/results.tsv}")" "$ST_N" "$ST_DUR" "$ST_UTC")
      elif (( SHARD_STRICT )); then
        src=rejected; rc=1; ev="CI/sharded attest refused to re-execute the suites: ${why:-unresolved}" # in CI or with shards the suites ran as lines of this run or the gate fails
      else
        why="${why:-unresolved}"
      fi
    else
      res_for "$name" || RESLINE="miss"$'\t'"not-asked"
      IFS=$'\t' read -r kind r1 r2 r3 r4 r5 r6 <<<"$RESLINE"
      if [[ "$kind" == attested ]]; then
        src=attested; rc=$r1; rline=$r2; ev=$r6
        from=$(printf '{ "results_file": %s, "line": %s, "duration_ms": %s, "output_sha256": "%s", "recorded_utc": "%s" }' \
          "$(jstr "${EVIDENCE_RESULTS:-.evidence/results.tsv}")" "$r2" "$r3" "$r4" "$r5")
      else
        why="${r1:-unresolved}"
        # SPLIT MODE (pr.yaml job `attest`): the pre and main gates ran in ANOTHER job and arrive as lines. A gate whose
        # line is absent, stale or of another tree is a FAIL naming it, never executed here with this job's unpinned tools.
        # Post gates (mutation-trend, ratified-invariants, tcb-integrity) are produced here and still execute.
        if [[ "${EVIDENCE_PRE_MAIN_FROM_LINES:-}" == 1 && "$grp" != post ]]; then
          src=rejected; rc=1; ev="split attest: no matching line for gate $name (${why}); refused to execute it here"
        fi
      fi
    fi
  fi
  if [[ "$src" == executed ]]; then
    # executed through run-once.sh like every gate: the clean environment, and a line of its own
    # when a run id is set. Its output is captured here, not shown.
    gate_argv "$cmd"
    out=$(bash scripts/run-once.sh "$name" -- ${ARGV[@]+"${ARGV[@]}"} 2>&1); rc=$?
    # the one-line evidence is cut by run-once.sh's summary_of, the same code that wrote
    # the evidence column of the results file, so both sources read alike
    ev=$(printf '%s\n' "$out" | summary_of "$rc")
    n_exec=$((n_exec+1))
  else
    n_att=$((n_att+1))
  fi
  if (( rc == 0 )); then verdict=PASS; passes=$((passes+1)); else verdict=FAIL; fails=$((fails+1)); fi
  printf '  %-24s %-4s %-8s %s\n' "$name" "$verdict" "$src" "${ev:0:84}"
  extra=""
  [[ -z "$from" ]] || extra=", \"attested_from\": $from"
  [[ -z "$why" ]] || extra="$extra, \"why_executed\": $(jstr "$why")"
  LINES+=("    { \"gate\": $(jstr "$name"), \"command\": $(jstr "$cmd"), \"verdict\": \"$verdict\", \"source\": \"$src\", \"results_line\": $rline, \"evidence\": $(jstr "$ev")${extra} }")
done

{
  printf '{\n  "commit": "%s",\n' "$sha"
  printf '  "tree_clean": %s,\n' "$tree_clean"
  printf '  "dirty_paths": %s,\n' "$(jstr "$dirty_paths")"
  printf '  "generated_utc": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '  "spec": "production.yaml",\n'
  printf '  "tier": "%s",\n' "$(grep -m1 -E '^[[:space:]]*tier:' production.yaml 2>/dev/null | tr -d ' ' | cut -d: -f2)"
  printf '  "toolchain_note": "verify-standard.sh is Go-only and refuses to run in this repo; these gates are its equivalent here",\n'
  printf '  "attest_mode": %s,\n' "$([[ $attest == 1 ]] && echo true || echo false)"
  printf '  "totals": { "pass": %d, "fail": %d, "executed": %d, "attested": %d },\n' "$passes" "$fails" "$n_exec" "$n_att"
  printf '  "gates": [\n'
  first=1
  for l in ${LINES[@]+"${LINES[@]}"}; do [[ $first -eq 1 ]] || printf ',\n'; first=0; printf '%s' "$l"; done
  printf '\n  ]\n}\n'
} > "$record"

echo "evidence record: $record"
[[ "$tree_clean" == true ]] || echo "  (working tree DIRTY: this record is NOT an attestation for commit $sha)"
(( fails == 0 )) || { echo "VERDICT: INCOMPLETE -- $fails gate(s) failed; each is a finding, not a reason to soften the gate." >&2; exit 1; }
echo "VERDICT: COMPLETE -- ${passes}/${#GATES[@]} gates passed (${n_att} attested, ${n_exec} executed)"
