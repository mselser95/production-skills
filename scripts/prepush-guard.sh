#!/usr/bin/env bash
# prepush-guard.sh -- the cheap, CONTENT-SCOPED gate that runs on every `git push` (via .githooks/pre-push).
#
# WHY (2026-12-12): master went red four times in one day because agents pushed straight to master (commits made with
# `--no-verify`) without any local check that takes seconds: a selftest mutant anchored on text another commit changed;
# the assemble golden not regenerated after a template edit; a parser reading another script's text broke when that text
# was ported; new shell code with unguarded empty arrays; a new selftest without its weights / suite-inputs rows (every
# selftests shard died in evidence-record); a shellcheck warning. A commit hook is skipped by `commit --no-verify`; a
# pre-push hook is skipped only by `push --no-verify`, which is a separate, deliberate act.
#
# WHAT IT RUNS, for the files changed between BASE and HEAD (what the push adds), in parallel, each with its own time:
#   registry   a selftest added/renamed/changed or a benchmarks registry touched: every suite evidence-record resolves has a row in
#              selftest-weights.tsv, suite-inputs.tsv and mutation-baseline.md, the baseline total is derived from its rows, counts.py --check
#   clock-stale  any *.sh, or the clock-verdict checker / its allowlist, changed: scripts/clock-verdict-check.py --stale-only (a fix that makes an
#              allowlist row obsolete must drop the row in the same commit: af205efb/5992250c; only STALE rows refuse, a finding is CI's)
#   baseline-rows  the suites above that ran (or hold a passing stamp): their case count (the stamp's, scripts/suite-stamp.sh count; nothing runs twice)
#              against benchmarks/mutation-baseline.md through scripts/mutation-baseline.sh --touched: a row more than 5 cases AND 10% below the count
#              REFUSES (bf2f5166: 56db3cfc added 11 cases without raising the row, `attest` went red on master). A suite with no count is not judged.
#   portab     a *.sh under _shared/ or prod-*/ changed: _shared/probes/bash-portability-selftest.sh (EMPTYARR, BASH4, PARSE ...)
#   portab-files  any changed *.sh: the checker alone (`bash-portability-selftest.sh --files`: STATORDER, SEDBSD, GNUFLAG, BASH4 ...) on those files
#   lint       every changed *.sh / .githooks file, `-x -S warning`, the severity `make lint` uses
#   tmp-hygiene  any shell changed: scripts/tmp-hygiene-check.py, the last step of `make lint` (gate shell-correctness; whole tree, ~1 s)
#   hygiene    any shell changed: gate-hygiene-fitness.sh (default scope + ratchet), and prepush-hygiene.sh (GREPQ-UNDER-PIPEFAIL, portable)
#   skill-weight  a */SKILL.md, */references/**, _shared/**, the skill-weight baseline or registries/waivers.yaml changed: _shared/probes/skill-weight.sh
#   template   prod-new/template/** changed: template-digest.sh; prod-new/** changed: the assemble golden
#              (scripts/tests/assemble-multi-unit-selftest.sh)
#   suites     every selftest that READS a changed file: the rows of benchmarks/suite-inputs.tsv (and, for suites whose row is the
#              unmeasured `.`, benchmarks/prepush-extra-inputs.tsv), plus every changed selftest itself. Run in their default
#              mode when their summed weight (selftest-weights.tsv) fits PREPUSH_SUITE_BUDGET (default 120 s of CPU, 4 in parallel);
#              otherwise LISTED and the push is refused until PREPUSH_HEAVY=ok (then they are skipped, and CI is the net).
#              BEFORE that cap, a per-push WALL budget (PREPUSH_WALL_BUDGET, default 60 s at the weights' estimate) ranks them: suites that
#              caught a real fault (`@catcher` rows of benchmarks/prepush-extra-inputs.tsv) and the selftests the push changes always run; the others run cheapest
#              first while the estimate fits and the rest are printed `deferred: <suite> (est N s) -- CI runs it` (never silent), with their
#              quick part (benchmarks/prepush-quick.tsv) run instead when the suite offers one. `--plan` prints `defer`/`note` lines.
# A failure prints the exact command to reproduce and exits 1, which blocks the push.
#
# Usage: prepush-guard.sh [--base REV] [--head REV] [--plan]   (default: merge-base with origin/master .. HEAD)
#   --plan  run NOTHING: print what WOULD run for BASE..HEAD, one `select<TAB>kind<TAB>name<TAB>seconds` line per check and a final
#           `estimate<TAB>seconds` (suite weight / 4 workers + the static checks). It reads git objects and the CURRENT tree's
#           mapping data (benchmarks/*.tsv), so it replays any historical diff against today's mapping; the recall measure uses it
#           (notes/papers/2026-12-12-prepush-selection-recall.md). Exit 0.
#   --list-stale  READ-ONLY, runs nothing (a --plan): print `stale<TAB><suite>` for every suite this push would run whose passing stamp for the
#           current inputs (scripts/suite-stamp.sh check; SUITE_STAMP_DIR honoured) is missing or stale; a host-incapable suite (rc 4, the check the PREPUSH_HEAVY=ok branch uses) is printed `deferred<TAB><suite>` instead: CI runs it, never refresh it here.
#           scripts/land-lock.sh's preflight uses it to refresh those OUTSIDE the lock. Exit 0.
#   --red-only  run ONLY the red-master check (the verdict code below, unchanged) and exit: 0 not red / fix declared, 1 REFUSED. Same env.
# Exit: 0 clean, 1 a check failed or heavy suites need PREPUSH_HEAVY=ok, 2 the guard itself could not run (never a pass).
# Red master: a push is REFUSED (exit 1) while the newest CONCLUDED CI run among ALL ancestors of origin/master, newest first (git rev-list --topo-order, fetched first; NOT the first-parent line,
#   which merge-landed pushes hide the red on the second parent of; success or failure; cancelled, pending and run-less commits are walked past, up to PREPUSH_RED_WALK=60) is a failure, because a push onto a red master cannot tell its own
#   red from the inherited one (2026-12-12/14 history, notes/papers/2026-12-13-semantic-merge-conflicts.md: 49 of 61 red heads sat on a red parent).
#   The fix-forward push says so: PREPUSH_RED_MASTER=fix. Read through scripts/ci-status.sh (shared cache; PREPUSH_CI_STATUS overrides the path);
#   an unreadable status fails OPEN with a note (CI is the net). Skipped under CI and for --plan.
# bash 3.2 clean (macOS): no mapfile, no associative arrays, no bare empty-array expansion.
set -uo pipefail

self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")
base=""; head=""; plan=0; liststale=0; redonly=0
while (( $# )); do
  case "$1" in
    --base) base="${2:-}"; shift 2 ;;
    --head) head="${2:-}"; shift 2 ;;
    --plan) plan=1; shift ;;
    --list-stale) plan=1; liststale=1; shift ;;
    --red-only) redonly=1; shift ;;
    *) echo "prepush-guard: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "prepush-guard: not in a git repository" >&2; exit 2; }
cd "$root" || exit 2
# A hook may run with GIT_DIR (and friends) exported (a push from a linked worktree, `GIT_DIR=... git push`). Every suite this guard runs, and the
# throwaway worktree, must discover their own repository, or a selftest that builds a fixture repo operates on THIS one (seen 2026-12-12: the
# guard's own selftest committed a fixture into the branch being pushed).
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT|GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_NOSYSTEM) ;; *) unset "$v" ;; esac; done
[[ -n "$head" ]] || head=HEAD
head=$(git rev-parse --verify -q "$head^{commit}") || { echo "prepush-guard: cannot resolve head" >&2; exit 2; }
if [[ -z "$base" ]]; then
  base=$(git merge-base "$head" origin/master 2>/dev/null) || { echo "prepush-guard: no merge-base with origin/master; pass --base" >&2; exit 2; }
fi
if [[ "$base" =~ ^0+$ ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
  # Unknown remote tip / new branch with no local base: judge against the EMPTY tree -- everything counts as changed (fail closed).
  base=$(git hash-object -t tree /dev/null)
fi

# ---- red master -----------------------------------------------------------------------------------------------------------------
# Run TWICE: at the START (fail fast) and again as the LAST thing before the guard exits 0 (2026-12-14: 8416ba9b's CI failed at 09:03:01Z and the
# push e685cce9 was created at 09:03:57Z, after ~100 s of suites; its start check had seen the run still pending). The end check reads fresh:
# CI_STATUS_TTL=0 for that one call bypasses the 60 s cache age (the conditional ETag request and the fetch lock stay: the rate-limit protection).
# red_master_check <start|end>: exits 1 when refused (names which check), returns otherwise.
red_master_check() {
  local when="$1" ttl="" cis tipsha redsha steps walk commits cur st
  [[ "$when" == end ]] && ttl=0
if [[ "$plan" == 0 && -z "${PREPUSH_IN_WT:-}" && -z "${CI:-}${GITHUB_ACTIONS:-}" ]]; then
  cis="${PREPUSH_CI_STATUS:-scripts/ci-status.sh}"
  # A stale local origin/master is a hole of its own: fetch it first (a failed fetch keeps the local ref and says so; the verdict is then only as fresh as it).
  git fetch -q origin master >/dev/null 2>&1 || echo "prepush-guard: note: could not fetch origin/master; judging the red-master check on the local ref" >&2
  tipsha=$(git rev-parse -q --verify origin/master 2>/dev/null || true)
  if [[ -n "$tipsha" && -r "$cis" ]]; then
    redsha=""; steps=0; walk="${PREPUSH_RED_WALK:-60}"
    case "$walk" in ''|*[!0-9]*) walk=60 ;; esac
    # ALL ancestors of origin/master, descendants first (--topo-order), not the first-parent line: agents land by merging origin/master INTO their
    # branch and pushing that merge, so a tip's first parent is the agent's branch commit (no master run) and the red tip is on the SECOND parent
    # (2026-12-14: 790e5e1d, 4c06e508 and 09a0f053 landed on a red cc66d07a that way). Every push to master contains the previous tip, so the
    # tips are a chain by ancestry and --topo-order visits them newest first; a commit with no run of its own is walked past.
    commits=$(git rev-list --topo-order -n "$walk" "$tipsha" 2>/dev/null || true)
    for cur in $commits; do
      # ci-status.sh exits 1 for failure and 2 for pending (its documented contract) AND prints the word: under pipefail a `|| st=""` here
      # wiped the word of every red commit, so this check never refused anything (found 2026-12-14). The word is the verdict, not the rc.
      st=$(CI_STATUS_TTL="${ttl:-${CI_STATUS_TTL:-60}}" bash "$cis" conclusion "$cur" 2>/dev/null | head -n1 | tr -d '[:space:]' || true)
      case "$st" in
        success) break ;;
        failure) redsha="$cur"; break ;;
      esac
      steps=$((steps+1))
    done
    if [[ -n "$redsha" ]]; then
      if [[ "${PREPUSH_RED_MASTER:-}" == fix ]]; then
        [[ "$when" == start ]] && echo "prepush-guard: origin/master is RED at ${redsha:0:8}; PREPUSH_RED_MASTER=fix -- pushing as a fix-forward" >&2
      else
        echo "prepush-guard: REFUSED at the $when check -- origin/master's newest concluded CI run is RED at ${redsha:0:8} ($steps commit(s) below the tip in topological order)." >&2
        echo "  A push onto a red master hides its own failure in the inherited one. Wait for the fix, or if THIS push is the fix:" >&2
        echo "  PREPUSH_RED_MASTER=fix git push ...   (scripts/ci-status.sh failures ${redsha:0:8} names what is red)" >&2
        exit 1
      fi
    fi
  fi
fi
}
red_master_check start
[[ "$redonly" == 1 ]] && exit 0


TMPBASE="${TMPDIR:-/tmp}"
T=$(mktemp -d "${TMPBASE%/}/prepush.XXXXXX") || { echo "prepush-guard: mktemp failed" >&2; exit 2; }
WT=""
cleanup() { [[ -n "$WT" ]] && git -C "$root" worktree remove --force "$WT" >/dev/null 2>&1; rm -rf "$T"; }
trap cleanup EXIT

# The checks read the WORKING TREE. They must read the pushed commit: when HEAD is not the pushed sha, or tracked files are dirty,
# check out the pushed sha in a throwaway worktree and run this very script there.
if [[ -z "${PREPUSH_IN_WT:-}" && "$plan" == 0 ]]; then
  if [[ "$(git rev-parse HEAD)" != "$head" || -n "$(git status --porcelain --untracked-files=no)" ]]; then
    WT="$T/wt"
    git worktree add -q --detach "$WT" "$head" >/dev/null 2>&1 || { echo "prepush-guard: cannot check out $head to check it" >&2; exit 2; }
    ( cd "$WT" && PREPUSH_IN_WT=1 bash "$self" --base "$base" --head "$head" )
    wtrc=$?
    [[ "$wtrc" == 0 ]] && red_master_check end   # the inner run skips the check (PREPUSH_IN_WT); the outer one owns it
    exit "$wtrc"
  fi
fi

t0=$SECONDS
git diff --name-only --no-renames "$base" "$head" > "$T/changed" || { echo "prepush-guard: git diff failed" >&2; exit 2; }
nchanged=$(wc -l < "$T/changed" | tr -d ' ')
if [[ "$nchanged" == 0 ]]; then red_master_check end; echo "prepush-guard: no changed files, nothing to check"; exit 0; fi
has() { grep -Eq "$1" "$T/changed"; }
: > "$T/jobs"   # NAME<TAB>REPRODUCE

# job NAME REPRODUCE-COMMAND: run it in the background, log + rc + seconds under $T.
job() {
  local name="$1" cmd="$2"
  printf '%s\t%s\n' "$name" "$cmd" >> "$T/jobs"
  if [[ "$plan" == 1 ]]; then return 0; fi
  ( s=$SECONDS; bash -c "$cmd" > "$T/$name.log" 2>&1; echo $? > "$T/$name.rc"; echo $((SECONDS - s)) > "$T/$name.sec" ) &
}

# ---- registry -----------------------------------------------------------------------------------------------------------------
if has '(^|/)[^/]*-selftest\.sh$|^benchmarks/(selftest-weights\.tsv|suite-inputs\.tsv|mutation-baseline\.md|prepush-extra-inputs\.tsv)$|^scripts/(evidence-record|counts)\.'; then
  git diff --name-only --no-renames --diff-filter=A "$base" "$head" | grep -E '(^|/)[^/]*-selftest\.sh$' > "$T/added" || true
  job registry "bash scripts/prepush-registry.sh $(tr '\n' ' ' < "$T/added")" 
fi
# ---- clock-verdict allowlist: a stale row (af205efb/5992250c) -----------------------------------------------------------------------
if has '\.sh$|^scripts/clock-verdict-(allow\.tsv|check\.py)$' && [[ -f scripts/clock-verdict-check.py ]]; then
  job clock-stale 'python3 -I -B scripts/clock-verdict-check.py --stale-only'
fi
# ---- bash portability -----------------------------------------------------------------------------------------------------------
if has '^(_shared|prod-[^/]+)/.*\.sh$' && [[ -f _shared/probes/bash-portability-selftest.sh ]]; then
  job portab 'bash _shared/probes/bash-portability-selftest.sh'
fi
# ---- bash portability on the shell this push CHANGES (4608a911: a BSD-first `stat -f ... || stat -c` line under scripts/ went through; CI went red twice) ----
# The portab job above runs the whole selftest and only for _shared/ and prod-*/; this one runs the CHECKER (the selftest's `--files` mode, the same
# rules, never a copy of them) on exactly the changed *.sh of any directory. Seconds, no fixtures.
: > "$T/pt.files"
while IFS= read -r f; do
  case "$f" in *.sh) [[ -f "$f" ]] && printf '%s\n' "$f" >> "$T/pt.files" ;; esac
done < "$T/changed"
if [[ -s "$T/pt.files" && -f _shared/probes/bash-portability-selftest.sh ]]; then
  ptfiles=""; while IFS= read -r f; do ptfiles="$ptfiles $(printf '%q' "$f")"; done < "$T/pt.files"
  job portab-files "bash _shared/probes/bash-portability-selftest.sh --files$ptfiles"
fi
# ---- shellcheck -----------------------------------------------------------------------------------------------------------------
: > "$T/sc.files"
while IFS= read -r f; do
  case "$f" in *.sh|.githooks/*) [[ -f "$f" ]] && printf '%s\n' "$f" >> "$T/sc.files" ;; esac
done < "$T/changed"
if [[ -s "$T/sc.files" ]]; then
  if command -v shellcheck >/dev/null 2>&1 || [[ "$plan" == 1 ]]; then
    # `-x` follows every sourced file, so a verdict does not depend on which files share the call; the severity is `make lint`'s.
    # The reproduce line names the files, not a temp list.
    scfiles=""; while IFS= read -r f; do scfiles="$scfiles $(printf '%q' "$f")"; done < "$T/sc.files"
    job shellcheck "shellcheck -x -S \"\${LINT_SEVERITY:-warning}\" --$scfiles"
  else
    echo "prepush-guard: shellcheck is not installed -- cannot lint ${nchanged} changed file(s); brew install shellcheck" >&2; exit 2
  fi
fi
# ---- gate-hygiene (the check that failed CI on this very guard: GREPQ-UNDER-PIPEFAIL and its rules) --------------------------------
# MEASURED BLIND SPOT: gate-hygiene-fitness.sh finds its candidates with `grep -Z`, which on macOS (BSD grep / ugrep: decompress) matches nothing, so
# on a Mac it is silent for GREPQ-UNDER-PIPEFAIL; CI (GNU grep) flags it. scripts/prepush-hygiene.sh is that one rule, portably (awk), and runs here too.
if [[ -s "$T/sc.files" && -f scripts/prepush-hygiene.sh ]]; then
  # a hit the ratchet holds (file, rule, hash of the trimmed line: benchmarks/gate-hygiene-ratchet.tsv) passes here as in gate-hygiene; any other hit in a changed file fails.
  job hygiene-grepq "bash scripts/prepush-hygiene.sh ${scfiles# } --ratchet"
fi
# MODE: the default scope (every tracked *.sh) judged against benchmarks/gate-hygiene-ratchet.tsv, the same as evidence-record's gate-hygiene. NOT changed-files-only:
# the ratchet's stale-row check is global (a deleted or fixed file leaves a stale row), and explicit paths skip the ratchet and miss files outside them (~5 s CPU).
if has '\.sh$|^benchmarks/gate-hygiene-ratchet\.tsv$' && [[ -f prod-new/template/scripts/gate-hygiene-fitness.sh ]]; then
  job gate-hygiene 'bash prod-new/template/scripts/gate-hygiene-fitness.sh'
fi
# ---- tmp-hygiene (2026-12-24: master 7f5ee6dc went red in `make check-fast`, gate shell-correctness = `make lint`'s last step, "FAIL" lines of the template-less temp-dir rule) ----
# `make lint` ends with scripts/tmp-hygiene-check.py (a temp-dir call with no template, hard-coded /tmp, process substitution), a ~1 s whole-tree scan against
# scripts/tmp-hygiene-baseline.tsv; the guard ran the shell lint and gate-hygiene but not this, so a template-less temp-dir call went through. The scan has no
# per-file mode (the baseline's stale-row check is global), so it runs whole, exactly as CI does, whenever any shell or its baseline/allowlist changes.
if has '\.sh$|^\.githooks/|^scripts/tmp-hygiene-(check\.py|baseline\.tsv|allow\.tsv)$' && [[ -f scripts/tmp-hygiene-check.py ]]; then
  job tmp-hygiene 'python3 -I scripts/tmp-hygiene-check.py'
fi
# ---- skill weight (the 500-line SKILL.md ceiling, file-list ratchet, byte ceilings; ~2 s) ----------------------------------------
# WHY (2026-12-12): 0cbebbd1 took prod-new/SKILL.md to 502 lines and master went red; a SKILL.md-only push ran only the assemble golden.
# The probe needs python3 + PyYAML and FAILS closed without it. Missing PyYAML is NOT a silent skip: like a missing shellcheck the guard
# refuses (exit 2) and says so; the one documented override is PREPUSH_SKILLWEIGHT=skip (loud, and CI is then the net).
if has '^[^/]+/SKILL\.md$|^[^/]+/references/|^_shared/|^benchmarks/skill-weight-baseline\.md$|^registries/waivers\.yaml$' && [[ -f _shared/probes/skill-weight.sh ]]; then
  if [[ "$plan" == 1 ]] || { command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; }; then
    job skill-weight 'bash _shared/probes/skill-weight.sh'
  elif [[ "${PREPUSH_SKILLWEIGHT:-}" == skip ]]; then
    echo "prepush-guard: PREPUSH_SKILLWEIGHT=skip -- skill-weight NOT RUN (PyYAML missing); CI is the net" >&2
  else
    echo "prepush-guard: skill-weight not run: PyYAML missing (python3 -c 'import yaml' fails); pip install pyyaml, or push with PREPUSH_SKILLWEIGHT=skip" >&2; exit 2
  fi
fi
# ---- mirror drift (057a06b9: _shared side edited, template mirror not, install.sh refused SOURCE DRIFT, 3 shards red) -------------
# The pairs are DERIVED from install.sh's `mirrors=(` array by scripts/mirror-drift-check.sh --pairs; a push touching EITHER side of any pair
# (or install.sh / the checker) selects the cheap cmp check, which names both paths and the fix.
if [[ -f scripts/mirror-drift-check.sh && -f install.sh ]]; then
  bash scripts/mirror-drift-check.sh --pairs 2>/dev/null | tr '\t' '\n' | sort -u > "$T/mirror.paths" || true   # not a grep -q at the end of a pipe: SIGPIPE under pipefail
  if has '^(install\.sh|scripts/mirror-drift-check\.sh)$' || { [[ -s "$T/mirror.paths" ]] && grep -qxFf "$T/mirror.paths" "$T/changed"; }; then
    job mirror-drift 'bash scripts/mirror-drift-check.sh'
  fi
fi
# ---- template / assemble golden -------------------------------------------------------------------------------------------------
if has '^prod-new/(template/|TEMPLATE-DIGEST$)|^scripts/template-digest\.sh$'; then job template-digest 'bash scripts/template-digest.sh'; fi
if has '^prod-new/'; then job assemble-golden 'bash scripts/tests/assemble-multi-unit-selftest.sh'; fi

# ---- gates that read a changed file (DATA: `@gate` rows of benchmarks/prepush-extra-inputs.tsv) ------------------------------------
# WHY (recall measure, notes/papers/2026-12-12-prepush-selection-recall.md): the CI jobs that failed on master after a push the guard let through
# were GATES of scripts/evidence-record.sh (time-budget, gates-are-driven-template), which no mapping named. A row is
# `@gate<TAB><gate id><TAB><git pathspec>...`: when the push changes one of the pathspecs, that gate's command (read from the GATES list of
# evidence-record.sh, the one place it is written) runs. A row naming a gate evidence-record does not list refuses the push (exit 2): a
# mapping that selects nothing is the silent failure this table exists to end.
if [[ -f benchmarks/prepush-extra-inputs.tsv && -f scripts/evidence-record.sh ]]; then
  while IFS=$'\t' read -r tag gid specs_rest; do
    [[ "$tag" == @gate && -n "$gid" ]] || continue
    IFS=$'\t' read -r -a gcols <<< "$specs_rest"
    (( ${#gcols[@]} > 0 )) || { echo "prepush-guard: @gate $gid has no pathspec" >&2; exit 2; }
    git diff --quiet "$base" "$head" -- "${gcols[@]}" 2>/dev/null && continue
    gcmd=$(sed -n "s/^  \"$gid|\(.*\)\"\$/\1/p" scripts/evidence-record.sh | head -n 1)
    gcmd=$(printf '%s' "$gcmd" | sed 's/\\\([\"$`\\]\)/\1/g')   # the row is a bash double-quoted string: undo its \" \$ \\ \` escapes (gates-are-driven-modules was refused as a syntax error)
    [[ -n "$gcmd" ]] || { echo "prepush-guard: @gate $gid is not a gate of scripts/evidence-record.sh (benchmarks/prepush-extra-inputs.tsv)" >&2; exit 2; }
    # a gate whose tool this host lacks is deferred to CI by name, never refused (`--plan` selects it regardless)
    if [[ "$plan" == 0 && "$gid" == ci-workflows-valid ]] && ! command -v actionlint >/dev/null 2>&1; then
      echo "prepush-guard: deferred: gate ci-workflows-valid -- this host lacks 'actionlint'; CI runs it (not refused)" >&2; continue
    fi
    job "gate-$gid" "$gcmd"
  done < benchmarks/prepush-extra-inputs.tsv
fi
# rules-current reads docs/RULES.md AND every path an R row names (a deleted or renamed enforcer is a finding, an exit code in a named script too): that
# set lives in the document, so it is DERIVED from it, never copied (p138, 2026-12-14). A token is a backticked word with a `/` or a file extension; `:function` is cut.
if [[ -f docs/RULES.md && -f scripts/rules-check.py ]] && ! grep -q '^gate-rules-current	' "$T/jobs" 2>/dev/null; then
  grep -oE '`[^` ]+`' docs/RULES.md | tr -d '`' | sed 's/:.*$//' | grep -E '/|\.[a-z]+$' | grep -v '^gate' | sort -u > "$T/rules.paths" || true
  if [[ -s "$T/rules.paths" ]] && awk 'NR==FNR { p[$0]; next } { for (t in p) if ($0 == t || index($0, t "/") == 1) { found = 1; exit } } END { exit !found }' "$T/rules.paths" "$T/changed"; then
    job gate-rules-current 'python3 -I -B scripts/rules-check.py'
  fi
fi

# ---- eval harness legs that own a changed file (DATA: `@eval` rows of benchmarks/prepush-extra-inputs.tsv) ---------------------------
# WHY (ecc9bdb7, 2026-12-12): a BSD-only `stat -f` in a selftest.d case turned CI leg `core` of the eval job red; the legs are neither suites in
# selftest-weights.tsv nor gates of evidence-record.sh, so nothing selected them. The part that owns a group is DERIVED (selftest.sh `--part-of`,
# the `if own gN` regions and the `if owned gN` wrapper of selftest.sh), never copied: a rename that drops a group's owner refuses the push (exit 2).
ev_groups() { # <selftest.d file> -> the groups it holds, one per line (none: the file runs in every part)
  local b; b=$(basename "$1")
  { grep -oE '^[[:space:]]*if own [A-Za-z0-9]+' "$1" 2>/dev/null | awk '{print $NF}'
    awk -v b="selftest.d/$b" '/^if owned [A-Za-z0-9]+/ {g=$3; sub(/;.*/, "", g); next} /^fi[[:space:]]*$/ {g=""; next} g != "" && index($0, "source \"$here/" b "\"") {print g}' benchmarks/eval/selftest.sh
  } | sort -u
}
ev_file_parts() { # <selftest.d file or ALL-marker> -> parts, one per line
  local f="$1" gs g p
  gs=$(ev_groups "$f")
  if [[ -z "$gs" ]]; then echo "$evall" | tr ' ' '\n'; return 0; fi
  for g in $gs; do
    p=$(bash benchmarks/eval/selftest.sh --part-of "$g") || { echo "prepush-guard: @eval: group $g (in $f) has no owning part in benchmarks/eval/selftest.sh" >&2; return 2; }
    echo "$p"
  done
}
ev_helpers_of() { # <basename> -> the helper functions of selftest.sh that mention it, when EVERY mention is inside one and no top-level code calls it (else: fail, all parts)
  local b="$1" names h
  names=$(awk -v b="(^|[^A-Za-z0-9_.-])$(printf '%s' "$b" | sed 's/[.]/[.]/g')" '/^[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{/ {fn=$1; sub(/\(.*/, "", fn); next} /^\}/ {fn=""; next} $0 ~ b && $0 !~ /^[[:space:]]*#/ {print (fn == "" ? "-" : fn)}' benchmarks/eval/selftest.sh | sort -u)
  [[ -n "$names" ]] || return 1
  grep -qxF -- '-' <<< "$names" && return 1
  for h in $names; do
    [[ "$(grep -cw "$h" benchmarks/eval/selftest.sh)" == 1 ]] || return 1   # called from selftest.sh itself: every part
  done
  echo "$names"
}
if [[ -f benchmarks/prepush-extra-inputs.tsv && -f benchmarks/eval/selftest.sh ]] && grep -q '^@eval	' benchmarks/prepush-extra-inputs.tsv; then
  evall=$(bash benchmarks/eval/selftest.sh --parts) || { echo "prepush-guard: benchmarks/eval/selftest.sh --parts failed" >&2; exit 2; }
  : > "$T/evparts"
  while IFS=$'\t' read -r tag evk specs_rest; do
    [[ "$tag" == @eval && -n "$evk" ]] || continue
    IFS=$'\t' read -r -a ecols <<< "$specs_rest"
    (( ${#ecols[@]} > 0 )) || { echo "prepush-guard: @eval $evk has no pathspec" >&2; exit 2; }
    case "$evk" in @owner|@refs|'*') ;; *) case " $evall " in *" $evk "*) ;; *) echo "prepush-guard: @eval $evk is not a part of benchmarks/eval/selftest.sh --parts ($evall)" >&2; exit 2 ;; esac ;; esac
    git diff --name-only --no-renames "$base" "$head" -- "${ecols[@]}" 2>/dev/null > "$T/evfiles"
    [[ -s "$T/evfiles" ]] || continue
    case "$evk" in
      '*') echo "$evall" | tr ' ' '\n' | awk '{print $0 "\tS"}' >> "$T/evparts" ;;
      @owner)
        while IFS= read -r ef; do
          if [[ -f "$ef" ]]; then
            evt=S; [[ -n "$(ev_groups "$ef")" ]] && evt=D
            evo=$(ev_file_parts "$ef") || exit 2; printf '%s\n' "$evo" | awk -v t="$evt" '{print $0 "\t" t}' >> "$T/evparts"
          else echo "$evall" | tr ' ' '\n' | awk '{print $0 "\tS"}' >> "$T/evparts"; fi
        done < "$T/evfiles" ;;
      @refs)
        while IFS= read -r ef; do
          refs=$(grep -lE "(^|[^A-Za-z0-9_.-])$(basename "$ef" | sed 's/[.]/[.]/g')" benchmarks/eval/selftest.sh benchmarks/eval/selftest.d/*.sh 2>/dev/null)
          # selftest.sh mentioning the file ONLY inside helper functions (lint_case runs lint.sh) selects the callers of those helpers, not every part
          if grep -qxF benchmarks/eval/selftest.sh <<< "$refs"; then
            helpers=$(ev_helpers_of "$(basename "$ef")") || helpers=""
            if [[ -n "$helpers" ]]; then
              { grep -vxF benchmarks/eval/selftest.sh <<< "$refs"
                for hf in $helpers; do grep -lw "$hf" benchmarks/eval/selftest.d/*.sh 2>/dev/null; done; } | sed '/^$/d' | sort -u > "$T/evrefs"
              refs=$(cat "$T/evrefs")
            fi
          fi
          if [[ -z "$refs" ]] || grep -qxF benchmarks/eval/selftest.sh <<< "$refs"; then echo "$evall" | tr ' ' '\n' | awk '{print $0 "\tS"}' >> "$T/evparts"; continue; fi
          while IFS= read -r rf; do evo=$(ev_file_parts "$rf") || exit 2; printf '%s\n' "$evo" | awk '{print $0 "\tS"}' >> "$T/evparts"; done <<< "$refs"
        done < "$T/evfiles" ;;
      *) printf '%s\tD\n' "$evk" >> "$T/evparts" ;;
    esac
  done < benchmarks/prepush-extra-inputs.tsv
  # ---- per-push wall budget for the legs (same rule as the suites below; PREPUSH_WALL_BUDGET) ---------------------------------------
  # A leg is a CATCHER (tag D) when the push touches a group it owns DIRECTLY (a selftest.d file's `if own gN` region, or an explicit part row):
  # it always runs. A leg selected only through a SHARED file (selftest.sh, lint.sh, lib: tag S) is taken cheapest first while the estimated wall
  # (max(longest, sum/3 workers)) stays inside the budget; the rest is printed `deferred: eval leg <part> (est N s) -- CI runs it`, never silent.
  evsum=0; : > "$T/evdefer"
  sort -u "$T/evparts" | awk -F'\t' '{t[$1]=($2=="D"?"D":(t[$1]=="D"?"D":"S"))} END {for (p in t) print p "\t" t[p]}' > "$T/evparts.u"
  evwb=${PREPUSH_WALL_BUDGET:-60}; evs=0; evm=0
  while IFS=$'\t' read -r _ evp evt; do
    evw=$(awk -F'\t' -v p="$evp" '$1==p {print $2; exit}' benchmarks/prepush-eval-weights.tsv 2>/dev/null); evw=${evw:-90}
    keep=0
    if [[ "$evt" == D ]]; then keep=1
    else
      nsum=$((evs + evw)); nmx=$(( evm > evw ? evm : evw )); nest=$(( (nsum + 2) / 3 )); (( nmx > nest )) && nest=$nmx
      (( nest <= evwb )) && keep=1
    fi
    if (( keep )); then
      evs=$((evs + evw)); (( evw > evm )) && evm=$evw
      evsum=$((evsum + evw))
      if [[ "$plan" == 1 ]]; then printf 'select\teval\t%s\t%s\n' "$evp" "$evw" >> "$T/plan.out"; else printf '%s\n' "$evp" >> "$T/evlegs"; fi
    else
      printf '%s\t%s\n' "$evp" "$evw" >> "$T/evdefer"
      if [[ "$plan" == 1 ]]; then printf 'defer\teval\t%s\t%s\tCI runs it\n' "$evp" "$evw" >> "$T/plan.out"
      else echo "prepush-guard: deferred: eval leg $evp (est ${evw} s) — CI runs it" >&2; fi
    fi
  done < <(awk -F'\t' '{print ($2=="D"?0:1) "\t" $1 "\t" $2}' "$T/evparts.u" | while IFS=$'\t' read -r k p t; do
      w=$(awk -F'\t' -v p="$p" '$1==p {print $2; exit}' benchmarks/prepush-eval-weights.tsv 2>/dev/null); printf '%s\t%s\t%s\t%s\n' "$k" "${w:-90}" "$p" "$t"; done \
      | sort -t$'\t' -k1,1n -k2,2n -k3,3 | awk -F'\t' '{print $2 "\t" $3 "\t" $4}')
  # ONE job, at most 3 legs at a time: nine legs at once on a busy host ran 3x their CI time and a timing case of leg adapters went red (2026-12-12)
  if [[ -s "$T/evlegs" ]]; then
    job eval "xargs -P 3 -I{} bash -c 'p=\$1; s=\$SECONDS; if o=\$(bash benchmarks/eval/selftest.sh \"\$p\" 2>&1); then echo \"ok   eval leg \$p (\$((SECONDS-s))s)\"; else echo \"FAIL eval leg \$p -- reproduce: bash benchmarks/eval/selftest.sh \$p\"; printf \"%s\\n\" \"\$o\" | grep -v \"^  ok \" | tail -n 25; exit 1; fi' _ {} < '$T/evlegs'"
  fi
  echo "$evsum" > "$T/plan.evsum"
fi

# ---- suites that read a changed file ----------------------------------------------------------------------------------------------
{
  : > "$T/cand"
  rows="$T/rows"; : > "$rows"
  for tsv in benchmarks/suite-inputs.tsv benchmarks/prepush-extra-inputs.tsv; do
    [[ -f "$tsv" ]] && grep -v '^#' "$tsv" | grep -v '^@' >> "$rows"
  done
  while IFS=$'\t' read -r suite specs_rest; do
    [[ -n "$suite" ]] || continue
    set --
    IFS=$'\t' read -r -a cols <<< "$suite	$specs_rest"
    for c in "${cols[@]:1}"; do
      case "$c" in .|tool:*|@*|"") continue ;; esac
      set -- "$@" "$c"
    done
    (( $# > 0 )) || continue
    git diff --quiet "$base" "$head" -- "$@" 2>/dev/null || printf '%s\n' "${cols[0]}" >> "$T/cand"
  done < "$rows"
  # BLIND SUITES (p538): a suite whose suite-inputs row is the unmeasured `.` (reads the WHOLE repo) and that has no guard-only row in
  # prepush-extra-inputs.tsv maps no file to itself above, so no push but one that edits the selftest ever selected it
  # (pinned-tool-lint-selftest: a script naming a pinned tool went through, CI went red). Sound reading of `.`: any change selects it.
  # Prose-only pushes (notes/, *.md) do not trigger it: a documentation change is not a code input of any suite the guard can name (an unrelated notes push stays free).
  # The wall budget below still bounds what runs; the rest is deferred to CI by name, never silent.
: > "$T/blind.cand"
  if grep -qvE '^notes/|\.md$' "$T/changed" && [[ -f benchmarks/suite-inputs.tsv ]]; then
    awk -F'\t' '!/^#/ && !/^@/ && NF >= 2 { dot = 0; for (i = 2; i <= NF; i++) { if ($i == ".") dot = 1; else if ($i !~ /^(tool:|@)/ && $i != "") { dot = 0; break } } if (dot) print $1 }' benchmarks/suite-inputs.tsv | sort -u > "$T/dot.suites"
    { [[ -f benchmarks/prepush-extra-inputs.tsv ]] && grep -v '^#' benchmarks/prepush-extra-inputs.tsv | grep -v '^@' | cut -f1; } | sort -u > "$T/extra.suites" || true
    comm -23 "$T/dot.suites" "$T/extra.suites" > "$T/blind.cand"
  fi
  # a changed selftest is always a candidate itself (covers the suites whose row is the unmeasured `.`)
  # Every changed selftest runs (a touched suite must run) EXCEPT a vendored template copy that is no row of benchmarks/suite-inputs.tsv (the set `evidence-record.sh --run selftests` enumerates): a vendored template copy
  # (prod-new/template/scripts/tests/*-selftest.sh, run by a generated service's OWN gates) is no suite here, and run in place in the unassembled template it fails on the placeholder module path.
  grep -E '(^|/)[^/]*-selftest\.sh$' "$T/changed" | while IFS= read -r f; do [[ -f "$f" ]] || continue; if [[ "$f" == prod-new/template/* ]] && ! awk -F'\t' -v s="$f" '$1==s {f=1} END {exit !f}' benchmarks/suite-inputs.tsv; then continue; fi; printf '%s\n' "$f"; done >> "$T/cand"
  # already scheduled above, or deleted: not twice
  # BLIND-ONLY (p538 fix): a blind candidate that no measured/extra row, catcher or changed selftest selected ranks in tier 2, strictly after every
  # really-selected suite and bounded by the budget they leave, so it can never displace one (old selection is a subset of the new one).
  sort -u "$T/cand" > "$T/cand.real"
  : > "$T/blind.only"
  [[ -s "$T/blind.cand" ]] && comm -23 "$T/blind.cand" "$T/cand.real" > "$T/blind.only"
  sort -u "$T/cand" "$T/blind.cand" | grep -vxF -e _shared/probes/bash-portability-selftest.sh -e scripts/tests/assemble-multi-unit-selftest.sh > "$T/cand.u"
  # the weights table is read by the ONE rule of scripts/weights-validate.py (the awk block below is byte-identical to evidence-record.sh's and land-lock.sh's, pinned by
  # selftest-weights-refresh-selftest.sh): a bad row refuses a real run here, never a silent default of 60 s (`--plan` runs nothing: it warns and plans with the default, because prepush-budget-selftest.sh plans over a table it has appended a junk row to). A missing table keeps the default (the registry check names it).
  if [[ -f benchmarks/selftest-weights.tsv ]]; then
    LC_ALL=C awk -v wf=benchmarks/selftest-weights.tsv '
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
    BEGIN { if (wload(wf)) { print "prepush-guard: " wf ": " wbad (wline != "" ? ": " wline : "") " (same rule as scripts/weights-validate.py)" > "/dev/stderr"; exit 2 } }' || { (( plan )) && echo "prepush-guard: --plan reads a refused weights table with the default 60 s per suite (a real run refuses)" >&2 || exit 2; }
  fi
  : > "$T/suites.run"; wsum=0
  while IFS= read -r s; do
    [[ -f "$s" ]] || continue
    w=$(awk -F'\t' -v s="$s" '$1==s {print $2; exit}' benchmarks/selftest-weights.tsv 2>/dev/null)
    w=${w:-60}   # a suite with no weight row counts as heavy-ish; the registry check names the missing row
    printf '%s\t%s\n' "$s" "$w" >> "$T/suites.run"; wsum=$((wsum + w))
  done < "$T/cand.u"
  # ---- per-push wall budget (PREPUSH_WALL_BUDGET, default 60 s at the weights' estimate) -------------------------------------------
  # Rank: tier 0 = a suite that caught a real fault (`@catcher` rows of benchmarks/prepush-extra-inputs.tsv: replay + coupling notes of 2026-12-12) or a selftest this
  # push changes; tier 1 = the rest. Tier 0 is NEVER deferred (one over the budget by itself runs anyway, and the guard says why). Tier 1 is
  # taken cheapest first while the estimated wall (max(longest, sum/4 workers)) stays inside the budget; the rest is DEFERRED to CI, printed
  # by name with its estimate, and its cheapest discriminating part (benchmarks/prepush-quick.tsv: suite<TAB>command<TAB>seconds) runs if it has one.
  wbudget=${PREPUSH_WALL_BUDGET:-60}
  : > "$T/deferred"; : > "$T/notes"
  if [[ -s "$T/suites.run" ]]; then
    while IFS=$'\t' read -r s w; do
      r=""
      [[ -f benchmarks/prepush-extra-inputs.tsv ]] && r=$(awk -F'\t' -v s="$s" '$1=="@catcher" && $2==s {print $3; exit}' benchmarks/prepush-extra-inputs.tsv)
      if grep -qxF "$s" "$T/blind.only"; then printf '2\t%s\t%s\t-\n' "$w" "$s"
      elif [[ -n "$r" ]]; then printf '0\t%s\t%s\t%s\n' "$w" "$s" "caught real faults: $r"
      elif (( w > ${PREPUSH_SUITE_BUDGET:-120} )); then printf '0\t%s\t%s\t%s\n' "$w" "$s" "heavier than PREPUSH_SUITE_BUDGET: the heavy gate (PREPUSH_HEAVY=ok) decides, never a silent skip"
      elif grep -qxF "$s" "$T/changed"; then printf '0\t%s\t%s\t%s\n' "$w" "$s" "a selftest this push changes"
      else printf '1\t%s\t%s\t-\n' "$w" "$s"; fi
    done < "$T/suites.run" | sort -t$'\t' -k1,1n -k2,2n -k3,3 | awk -F'\t' -v b="$wbudget" '
      { sum_w=sum+$2; mx_w=(mx>$2?mx:$2); est=int((sum_w+3)/4); if (mx_w>est) est=mx_w
        if ($1==0 || est<=b) { sum=sum_w; mx=mx_w; print "run\t" $3 "\t" $2;
          if ($1==0 && $2>b) print "note\t" $3 "\t" $2 "\t" $4 }
        else print "defer\t" $3 "\t" $2 }' > "$T/budget.out"
    awk -F'\t' '$1=="run" {print $2 "\t" $3}' "$T/budget.out" > "$T/suites.kept"
    awk -F'\t' '$1=="defer" {print $2 "\t" $3}' "$T/budget.out" > "$T/deferred"
    awk -F'\t' '$1=="note" {print $2 "\t" $3 "\t" $4}' "$T/budget.out" > "$T/notes"
    mv "$T/suites.kept" "$T/suites.run"
    wsum=$(awk -F'\t' '{t+=$2} END {print t+0}' "$T/suites.run")
    while IFS=$'\t' read -r s w; do
      qrow=""; [[ -f benchmarks/prepush-quick.tsv ]] && qrow=$(awk -F'\t' -v s="$s" '$1==s {print $2; exit}' benchmarks/prepush-quick.tsv)
      if [[ -n "$qrow" ]]; then printf '%s\n' "$s" >> "$T/quick.names"; job "quick-$(basename "$s" .sh)" "$qrow"; fi
    done < "$T/deferred"
    while IFS=$'\t' read -r s w r; do
      [[ "$plan" == 1 ]] && continue
      echo "prepush-guard: running $s (est ${w}s) although over the ${wbudget}s wall budget by itself: $r" >&2
    done < "$T/notes"
    while IFS=$'\t' read -r s w; do
      [[ "$plan" == 1 ]] && continue
      q=""; grep -qxF "$s" "$T/quick.names" 2>/dev/null && q=" -- its quick part ran"
      echo "prepush-guard: deferred: $s (est ${w} s) — CI runs it$q" >&2
    done < "$T/deferred"
  fi
  budget=${PREPUSH_SUITE_BUDGET:-120}
  nsuites=$(wc -l < "$T/suites.run" | tr -d ' ')
  if [[ "$plan" == 1 ]]; then
    while IFS=$'\t' read -r s w; do [[ -n "$s" ]] && printf 'select\tsuite\t%s\t%s\n' "$s" "$w" >> "$T/plan.out"; done < "$T/suites.run"
    while IFS=$'\t' read -r s w; do [[ -n "$s" ]] && printf 'defer\tsuite\t%s\t%s\tCI runs it\n' "$s" "$w" >> "$T/plan.out"; done < "$T/deferred"
    while IFS=$'\t' read -r s w r; do [[ -n "$s" ]] && printf 'note\tsuite\t%s\t%s\tover the %ss wall budget by itself, runs anyway: %s\n' "$s" "$w" "$wbudget" "$r" >> "$T/plan.out"; done < "$T/notes"
    echo "$wsum" > "$T/plan.wsum"
  elif (( nsuites > 0 )); then
    if (( wsum <= budget )); then
      cut -f1 "$T/suites.run" > "$T/suites.list"
      job suites "xargs -P 4 -I{} bash -c 'f=\$1; s=\$SECONDS; if o=\$( if [ -f scripts/run-suite.sh ]; then bash scripts/run-suite.sh \"\$f\"; else bash \"\$f\"; fi 2>&1 ); then if [ -f scripts/prepush-summary.sh ] && grep -qxF \"\$f\" '$T/changed' && ! m=\$(printf \"%s\\n\" \"\$o\" | bash scripts/prepush-summary.sh output \"\$f\" 2>&1); then echo \"FAIL \$f -- summary line not countable by the mutation-trend gate; reproduce: bash \$f | bash scripts/prepush-summary.sh output \$f\"; printf \"%s\\n\" \"\$m\"; exit 1; fi; echo \"ok   \$f (\$((SECONDS-s))s)\"; else echo \"FAIL \$f -- reproduce: bash \$f\"; printf \"%s\\n\" \"\$o\" | tail -n 25; exit 1; fi' _ {} < '$T/suites.list'"
    elif [[ "${PREPUSH_HEAVY:-}" == ok ]]; then
      # PREPUSH_HEAVY=ok is an ACKNOWLEDGEMENT, not a claim: it is accepted per suite only against a PASSING stamp for the CURRENT input digest
      # (scripts/suite-stamp.sh, written by scripts/run-suite.sh and by this guard's own runs). A suite the host cannot run (a tool it needs is
      # absent: benchmarks/prepush-host-needs.tsv) is deferred to CI by name, never refused and never stamped.
      if [[ ! -f scripts/suite-stamp.sh ]]; then
        echo "prepush-guard: PREPUSH_HEAVY=ok -- WARNING: scripts/suite-stamp.sh is absent from this tree, so NOTHING is checked: SKIPPING $nsuites suite(s) of ~${wsum}s weight (budget ${budget}s):" >&2
        cut -f1 "$T/suites.run" | sed 's/^/  skipped: /'
      else
        : > "$T/hv.bad"; : > "$T/hv.ok"; : > "$T/hv.ci"
        while IFS=$'\t' read -r s w; do
          [[ -n "$s" ]] || continue
          v=$(bash scripts/suite-stamp.sh check "$s" 2>/dev/null); vrc=$?
          case "$vrc" in
            0) printf '%s\n' "$s" >> "$T/hv.ok" ;;
            4) printf '%s\t%s\n' "$s" "${v#host-incapable }" >> "$T/hv.ci" ;;
            *) printf '%s\t%s\n' "$s" "${v:-unreadable (exit $vrc)}" >> "$T/hv.bad" ;;
          esac
        done < "$T/suites.run"
        while IFS=$'\t' read -r s tool; do
          echo "prepush-guard: deferred: $s -- this host lacks '$tool'; CI runs it (not stamped, not refused)" >&2
        done < "$T/hv.ci"
        if [[ -s "$T/hv.bad" ]]; then
          echo "prepush-guard: PREPUSH_HEAVY=ok REFUSED: $(wc -l < "$T/hv.bad" | tr -d ' ') listed suite(s) have no passing stamp for the current inputs (the acknowledgement is evidence, not a claim):" >&2
          awk -F'\t' '{printf "  %s: %s stamp  run: bash scripts/run-suite.sh %s\n", $1, $2, $1}' "$T/hv.bad" >&2
          echo "BLOCKED" > "$T/heavy"
        else
          echo "prepush-guard: PREPUSH_HEAVY=ok -- accepted on evidence: $(wc -l < "$T/hv.ok" | tr -d ' ') suite(s) of ~${wsum}s weight (budget ${budget}s) have a passing stamp for the current inputs, $(wc -l < "$T/hv.ci" | tr -d ' ') deferred to CI (host lacks a tool); SKIPPING $nsuites suite(s):"
          cut -f1 "$T/suites.run" | sed 's/^/  skipped: /'
        fi
      fi
    else
      echo "prepush-guard: $nsuites suite(s) read the changed files, ~${wsum}s of weight, over the ${budget}s budget:" >&2
      awk -F'\t' '{printf "  %s (~%ss)  reproduce: bash %s\n", $1, $2, $1}' "$T/suites.run" >&2
      echo "prepush-guard: run each with: bash scripts/run-suite.sh <suite> (it stamps the result), then push with PREPUSH_HEAVY=ok git push ... -- the guard accepts the acknowledgement only for suites with a passing stamp" >&2
      echo "BLOCKED" > "$T/heavy"
    fi
  fi
}
wait

# ---- plan: print, run nothing -------------------------------------------------------------------------------------------------------
if [[ "$plan" == 1 && "$liststale" == 1 ]]; then
  if [[ -f scripts/suite-stamp.sh && -f "$T/plan.out" ]]; then
    while IFS=$'\t' read -r kind what s _; do
      [[ "$kind" == select && "$what" == suite ]] || continue
      bash scripts/suite-stamp.sh check "$s" >/dev/null 2>&1; strc=$?
      # ONE predicate for push time and for this list: scripts/suite-stamp.sh check (rc 4 = host-incapable, see benchmarks/prepush-host-needs.tsv),
      # the same call the PREPUSH_HEAVY=ok branch above makes. A suite the guard would defer to CI is `deferred`, never `stale`.
      if [[ "$strc" == 4 ]]; then printf 'deferred\t%s\n' "$s"; elif [[ "$strc" != 0 ]]; then printf 'stale\t%s\n' "$s"; fi
    done < "$T/plan.out"
  fi
  exit 0
fi
if [[ "$plan" == 1 ]]; then
  { while IFS=$'\t' read -r name _; do [[ -n "$name" ]] && printf 'select\tjob\t%s\t5\n' "$name"; done < "$T/jobs"; [[ -f "$T/plan.out" ]] && cat "$T/plan.out"; } 
  wsum=$(cat "$T/plan.wsum" 2>/dev/null || echo 0)
  wsum=$((wsum + $(cat "$T/plan.evsum" 2>/dev/null || echo 0)))   # eval legs (p71) weigh like suites
  est=$(( (wsum + 3) / 4 )); (( est < 5 )) && est=5
  printf 'estimate\t%s\t%s changed file(s), suite weight %ss over 4 workers (budget %ss%s)\n' "$est" "$nchanged" "$wsum" "${PREPUSH_SUITE_BUDGET:-120}" "$( (( wsum > ${PREPUSH_SUITE_BUDGET:-120} )) && echo ', OVER: the push is refused until PREPUSH_HEAVY=ok')"
  exit 0
fi

# ---- mutation-baseline rows of the suites this push ran (bf2f5166): the count comes from the suite's stamp, nothing runs twice -------
if [[ -s "$T/suites.run" && -f scripts/suite-stamp.sh && -f scripts/mutation-baseline.sh ]]; then
  : > "$T/touched.tsv"
  while IFS=$'\t' read -r s _; do
    n=$(bash scripts/suite-stamp.sh count "$s" 2>/dev/null) && printf '%s\t%s\n' "$s" "$n" >> "$T/touched.tsv"
  done < "$T/suites.run"
  if [[ -s "$T/touched.tsv" ]]; then
    printf 'baseline-rows\tbash scripts/mutation-baseline.sh --touched <suite<TAB>count of the stamps>\n' >> "$T/jobs"
    bs=$SECONDS
    bash scripts/mutation-baseline.sh --touched "$T/touched.tsv" > "$T/baseline-rows.log" 2>&1; echo $? > "$T/baseline-rows.rc"
    echo $((SECONDS - bs)) > "$T/baseline-rows.sec"
  fi
fi

# ---- verdict --------------------------------------------------------------------------------------------------------------------
fail=0
while IFS=$'\t' read -r name cmd; do
  [[ -n "$name" ]] || continue
  rc=$(cat "$T/$name.rc" 2>/dev/null || echo 2); sec=$(cat "$T/$name.sec" 2>/dev/null || echo ?)
  if [[ "$rc" == 0 ]]; then
    printf 'prepush-guard: ok    %-16s %ss\n' "$name" "$sec"
    if [[ "$name" == suites ]]; then sed 's/^/                 /' "$T/$name.log"; fi
  else
    fail=1
    printf 'prepush-guard: FAIL  %-16s %ss\n' "$name" "$sec" >&2
    tail -n 30 "$T/$name.log" | sed 's/^/    | /' >&2
    [[ "$name" == suites ]] || printf '    reproduce: %s\n' "$cmd" >&2
  fi
done < "$T/jobs"
[[ -f "$T/heavy" ]] && fail=1
[[ "$fail" == 0 ]] && red_master_check end   # MUT:noendcheck
printf 'prepush-guard: %s changed file(s), %ss total%s\n' "$nchanged" $((SECONDS - t0)) "$([[ $fail == 0 ]] && echo ', push allowed' || echo ', PUSH BLOCKED (git push --no-verify skips this guard; CI will not)')"
exit "$fail"
