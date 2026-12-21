#!/usr/bin/env bash
# train.sh [--keep] [--shellcheck-unpinned PATH] [--only g1,g2] [--base REF] [--dir DIR] [--report FILE] MANIFEST
#   -- a local landing train, scripted: merge N branches onto origin/master in a throwaway worktree, resolve what is mechanical,
#   run the cheap gates after each merge, print one table. It NEVER pushes and has no flag that does.
#
# Why: every hand-run train repeated the same steps and the same mistakes -- union duplicates, a forgotten `counts.py --write`,
# the assemble golden not regenerated, the ratchet choice, lint run against the wrong file set.
#
# MANIFEST is a TSV, one row per branch, in merge order: NAME <TAB> SHA [<TAB> POLICY]. Blank lines and `#` lines are skipped.
# POLICY is a comma list of `take=BRANCH`, `take=BRANCH:PATHGLOB` or `union=PATHGLOB` (both sides' lines, for a file the two branches
# each ADD to, e.g. a rules table; beats the mechanical rules for that file). For a take=: for a conflict that nothing mechanical resolves, take BRANCH's
# version of the file (BRANCH is a NAME of a manifest row, or a sha). With a PATHGLOB the policy beats every mechanical rule; without,
# it only applies to the files left over after them. Both sides of an unresolved conflict are named by sha when the run stops.
#
# Per merge (`git merge --no-edit`), on a conflict, per file:
#   1. a take= policy naming this file                  -> that branch's version
#   2. README.md, docs/counts.json                      -> keep ours in the conflicting hunks, then `counts.py --write`
#   3. the assemble golden, prod-new/TEMPLATE-DIGEST    -> ours, then `template-digest.sh --write` and the golden is regenerated
#   4. a registry (*.tsv, benchmarks/mutation-baseline.md) -> UNION of the rows
#   5. a take= policy without a path                    -> that branch's version
#   6. anything else                                    -> STOP: the file and both sides' shas are printed, the tree is left as is
# After every merge (clean or not): `registry-dedupe.py FILE` (when the tree has it) over the selftest-keyed registries the merge
# touched (mutation-baseline.md, selftest-weights.tsv, suite-inputs.tsv), `counts.py --write`; whatever that
# changes is folded into the merge commit. Then `train-gates.sh <prev> HEAD` (the copy next to this script, so every merge is judged
# by one gate set); `--shellcheck-unpinned PATH` is passed through. A failing gate STOPS the run.
#
# TRUST MODEL (security). The merged worktree is DATA ONLY. Every helper this script runs while resolving (`registry-dedupe.py`,
# `counts.py --write`, `template-digest.sh --write`, `assemble-multi-unit-selftest.sh --print-golden`, and the assembler it calls)
# is the copy in the checkout train.sh itself lives in (`$here`, the TRUSTED tree), never the worktree's: a merged branch may change
# those scripts, and running its copy would hand any branch arbitrary code execution. The worktree is passed as an argument
# (`counts.py --root`, an absolute file path) or reached through a symlink in a scratch root that holds the trusted scripts. A helper
# the merged tree has but `$here` lacks STOPS the run (rc 1); there is no fallback to the worktree's copy. When a merge changes a
# file under that helper list a WARNING names it. KNOWN, BY DESIGN: `train-gates.sh` (the trusted copy) runs the MERGED TREE's own gates
# (`counts.py --check`, `check-registries.sh`, `time-budget-check.py`, the shellcheck file set): the gates judge the branch with the
# branch's version of those gates, so run the train only on branches whose authors you would let run code on this host.
# Writes into the worktree never follow a symlink: a conflicting path whose stage modes are not 100644/100755, or whose parent
# directory is a symlink, STOPS the run, and a resolved file is replaced (`git checkout SHA -- path`, or `rm -f` first), not written through.
#
# `guard_outputs` runs before EVERY helper stage (dedupe, counts --write, digest --write, golden regeneration), also after a CLEAN merge:
# a symlinked output path (on disk or mode 120000 in the index) STOPS the run. DEBT (follow-up, not done here): counts.py,
# registry-dedupe.py and template-digest.sh open their outputs in place instead of writing atomically (temp + rename), so a link
# swapped in between the guard and the write is not covered by this script.
#
# The worktree and its branch are removed at the end (--keep keeps them); on a STOP they are kept, as the evidence.
# Exit: 0 all merged and gates ok, 1 stopped (conflict, failing gate, merge error), 2 usage.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

keep=0 unpin="" only="" base="origin/master" dir="" report="" manifest=""
usage() { echo "usage: train.sh [--keep] [--shellcheck-unpinned PATH] [--only gates] [--base REF] [--dir DIR] [--report FILE] MANIFEST" >&2; exit 2; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --keep) keep=1; shift ;;
    --shellcheck-unpinned) [[ $# -ge 2 && -n "$2" ]] || usage; unpin="$2"; shift 2 ;;
    --only) [[ $# -ge 2 ]] || usage; only="$2"; shift 2 ;;
    --base) [[ $# -ge 2 ]] || usage; base="$2"; shift 2 ;;
    --dir) [[ $# -ge 2 ]] || usage; dir="$2"; shift 2 ;;
    --report) [[ $# -ge 2 ]] || usage; report="$2"; shift 2 ;;
    -*) echo "train.sh: unknown flag '$1' (there is no flag that pushes)" >&2; usage ;;
    *) [[ -z "$manifest" ]] || usage; manifest="$1"; shift ;;
  esac
done
[[ -n "$manifest" && -f "$manifest" ]] || usage
# per-merge gates: --only minus `preflight` (that one runs once, at the end)
merge_only="$(printf '%s' "$only" | tr ',' '\n' | grep -vx preflight | paste -sd, -)"
[[ -f "$here/train-gates.sh" ]] || { echo "train.sh: $here/train-gates.sh is missing" >&2; exit 2; }
git rev-parse --git-dir >/dev/null 2>&1 || { echo "train.sh: run it inside the repository" >&2; exit 2; }
git rev-parse --verify -q "$base^{commit}" >/dev/null || { echo "train.sh: base '$base' is not a commit" >&2; exit 2; }

# ---- manifest -> parallel arrays (bash 3.2: no mapfile, no associative arrays)
names=() shas=() pols=()
while IFS=$'\t' read -r n s p || [[ -n "$n" ]]; do
  case "$n" in ''|'#'*) continue ;; esac
  [[ -n "$s" ]] || { echo "train.sh: manifest row '$n' has no sha" >&2; exit 2; }
  full="$(git rev-parse --verify -q "$s^{commit}")" || { echo "train.sh: row '$n': '$s' is not a commit here" >&2; exit 2; }
  names+=("$n"); shas+=("$full"); pols+=("$p")
done < "$manifest"
[[ ${#names[@]} -gt 0 ]] || { echo "train.sh: the manifest has no rows" >&2; exit 2; }

sha_of() { # sha_of NAME|SHA -> full sha (a manifest NAME first)
  local i
  for i in "${!names[@]}"; do [[ "${names[$i]}" == "$1" ]] && { echo "${shas[$i]}"; return 0; }; done
  git rev-parse --verify -q "$1^{commit}"
}

# ---- throwaway worktree
if [[ -z "$dir" ]]; then dir="$(mktemp -d "${TMPDIR:-/tmp}/train.XXXXXX")"; else mkdir -p "$dir"; fi
wt="$dir/wt"; br="train/$$"
git worktree add -q -b "$br" "$wt" "$base" || { echo "train.sh: cannot create the worktree" >&2; exit 2; }
cleanup() { # cleanup 0|1 (1 = stopped: keep the evidence)
  if [[ $keep -eq 1 || "$1" -ne 0 ]]; then echo "worktree kept: $wt (branch $br); remove: git worktree remove --force '$wt' && git branch -D '$br'"; return; fi
  git worktree remove --force "$wt" >/dev/null 2>&1; git branch -D "$br" >/dev/null 2>&1; rm -rf "$dir"
}

# gates: run the sibling train-gates.sh in the worktree (its ROOT is repointed there)
gates_sh="$dir/train-gates.sh"
sed 's|^ROOT=.*|ROOT="$PWD"|' "$here/train-gates.sh" > "$gates_sh"
grep -Fq 'ROOT="$PWD"' "$gates_sh" || { echo "train.sh: cannot repoint train-gates.sh at the worktree" >&2; cleanup 1; exit 2; }
git_wt() { git -C "$wt" -c core.hooksPath=/dev/null "$@"; } # the tree under test may bring its own hooks: the train's gates are train-gates.sh

rows="" # report lines, TAB separated
add_row() { rows="${rows}$1"$'\n'; }
print_table() {
  local out
  out="$(printf '%s' "$rows" | awk -F'\t' 'BEGIN { printf "%-3s %-12s %-9s %-9s %-34s %-6s %s\n", "#", "branch", "sha", "merge", "auto", "gates", "secs" }
    { printf "%-3s %-12s %-9s %-9s %-34s %-6s %s\n", $1, $2, $3, $4, $5, $6, $7 }')"
  printf '%s\n' "$out"
  [[ -z "$report" ]] || printf '%s\n' "$out" > "$report"
}
stop() { # stop MSG : print the table so far and the reason, keep the evidence
  print_table; echo "STOP: $1"; cleanup 1; exit 1
}

# the registries keyed by selftest path, the only ones registry-dedupe.py understands (other .tsv files repeat their first column by design)
is_keyed() { case "$1" in benchmarks/mutation-baseline.md|benchmarks/selftest-weights.tsv|benchmarks/suite-inputs.tsv) return 0 ;; *) return 1 ;; esac; }
is_registry() { case "$1" in *.tsv|benchmarks/mutation-baseline.md) return 0 ;; *) return 1 ;; esac; }
has() { [[ -f "$wt/$1" ]]; }

# the helpers the train runs, relative to the repo root: a merge that changes one gets a WARNING (the trusted copy ran, the gates
# ran the branch's)
helper_list="scripts/registry-dedupe.py scripts/counts.py scripts/template-digest.sh scripts/tests/assemble-multi-unit-selftest.sh scripts/assemble.py scripts/train.sh scripts/train-gates.sh"
need_trusted() { # need_trusted REL : the trusted copy of scripts/REL (under $here) must exist, else STOP; never the worktree's
  [[ -f "$here/$1" ]] && return 0
  add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"NO-TRUSTED-HELPER"$'\t'"$1"$'\t'"-"$'\t'"$((SECONDS - t0))"
  stop "the merged tree has scripts/$1 but the trusted checkout ($here) does not: refusing to run the worktree's copy"
}
warn_helpers() { # warn_helpers PREV : name the helper files this merge changed
  local f h
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    for h in $helper_list; do
      [[ "$f" == "$h" ]] && echo "WARNING: merging $name ($short) changed $f: the train ran the TRUSTED copy from $here, but the gates (train-gates.sh) ran the branch's version of the gates" >&2
    done
  done <<EOF2
$(git_wt diff --name-only "$1" HEAD 2>/dev/null)
EOF2
}
unsafe() { # unsafe FILE WHY : STOP, the path cannot be written safely
  add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"UNSAFE-PATH"$'\t'"$1"$'\t'"-"$'\t'"$((SECONDS - t0))"
  stop "unsafe path $1: $2"
}
guard_parents() { # guard_parents FILE : no parent component of FILE (nor the file itself) is a symlink in the worktree
  local rest="$1" acc="" part
  while [[ "$rest" == */* ]]; do
    part="${rest%%/*}"; rest="${rest#*/}"; acc="${acc:+$acc/}$part"
    [[ -L "$wt/$acc" ]] && unsafe "$1" "parent '$acc' is a symlink in the worktree (refusing to write through it)"
  done
  [[ -L "$wt/$1" ]] && unsafe "$1" "the worktree path is a symlink (refusing to write through it)"
  return 0
}
guard_modes() { # guard_modes FILE : every index stage of FILE is a regular file (100644 / 100755)
  local mode rest
  while read -r mode rest; do
    [[ -n "$mode" ]] || continue
    case "$mode" in 100644|100755) ;; *) unsafe "$1" "stage mode $mode is not 100644/100755 (a symlink, gitlink or other special entry is never resolved by the train)" ;; esac
  done <<EOF2
$(git_wt ls-files -s -u -- "$1")
EOF2
  return 0
}
# every path a trusted helper writes in the worktree (counts.py: README.md + docs/counts.json; registry-dedupe.py: the keyed registries;
# template-digest.sh --write: prod-new/TEMPLATE-DIGEST; the assemble golden). A merged branch that merges CLEANLY can turn any of them
# into a symlink out of the worktree (CWE-59), so this runs before every helper stage, not only on a conflict.
output_paths="README.md docs/counts.json benchmarks/mutation-baseline.md benchmarks/selftest-weights.tsv benchmarks/suite-inputs.tsv prod-new/TEMPLATE-DIGEST scripts/tests/fixtures/assemble-golden-d020897.txt"
guard_outputs() { # guard_outputs : STOP if an output path is a symlink on disk, or mode 120000 in the index
  local o mode rest
  for o in $output_paths; do
    guard_parents "$o"
    while read -r mode rest; do
      [[ "$mode" == 120000 ]] && unsafe "$o" "index mode 120000 (a symlink): the trusted helpers never run over it"
    done <<EOF2
$(git_wt ls-files -s -- "$o")
EOF2
  done
  [[ -L "$wt/prod-new" ]] && unsafe prod-new "the worktree path is a symlink"
  return 0
}
guard_blob() { # guard_blob SHA FILE : FILE in SHA, when present, is a regular file
  local mode
  mode="$(git_wt ls-tree "$1" -- "$2" 2>/dev/null | awk '{print $1}')"
  case "$mode" in ''|100644|100755) return 0 ;; esac
  unsafe "$2" "mode $mode in ${1:0:12} is not 100644/100755"
}

take_from() { # take_from SHA FILE : the file as SHA has it (removed when SHA has none); git replaces the path, it never writes through a link
  guard_blob "$1" "$2"; guard_parents "$2"
  if git_wt cat-file -e "$1:$2" 2>/dev/null; then git_wt checkout -q "$1" -- "$2" && git_wt add -- "$2"; else git_wt rm -q -f -- "$2"; fi
}
put_file() { # put_file SRC FILE : replace the worktree file (never write through a link)
  guard_parents "$2"; rm -f -- "$wt/$2"; cp "$1" "$wt/$2"
}
stage_to() { # stage_to N FILE OUT : stage N of FILE (empty when that side lacks it)
  git_wt show ":$1:$2" > "$3" 2>/dev/null || : > "$3"
}

do_union() { # do_union FILE : both sides' lines, base lines once
  stage_to 1 "$1" "$dir/b"; stage_to 2 "$1" "$dir/o"; stage_to 3 "$1" "$dir/t"
  git merge-file --union -q "$dir/o" "$dir/b" "$dir/t"; put_file "$dir/o" "$1"; git_wt add -- "$1"
}
union_policy() { # union_policy POLICY FILE : is there a `union=GLOB` entry matching FILE
  local e g
  local IFS=','
  for e in $1; do
    case "$e" in union=*) g="${e#union=}"
      # shellcheck disable=SC2254
      case "$2" in $g) return 0 ;; esac ;;
    esac
  done
  return 1
}

# policy_for ROW_INDEX FILE PATHED -> the sha to take, or nothing. PATHED=1: only `take=B:GLOB` entries matching FILE;
# PATHED=0: only the bare `take=B` entries.
policy_for() {
  local pol="$1" f="$2" pathed="$3" e b g
  local IFS=','
  for e in $pol; do
    case "$e" in take=*) ;; *) continue ;; esac
    e="${e#take=}"
    if [[ "$e" == *:* ]]; then b="${e%%:*}"; g="${e#*:}"; [[ $pathed -eq 1 ]] || continue
      # shellcheck disable=SC2254
      case "$f" in $g) sha_of "$b"; return 0 ;; esac
    else [[ $pathed -eq 0 ]] || continue; sha_of "$e"; return 0
    fi
  done
  return 1
}

tool_counts() { git_wt cat-file -e HEAD:scripts/counts.py 2>/dev/null || has scripts/counts.py; }
run_dedupe() { # run_dedupe FILE : 0 ok/absent, 1 ambiguous
  has scripts/registry-dedupe.py || return 0
  has "$1" || return 0
  need_trusted registry-dedupe.py; guard_parents "$1"
  (cd "$wt" && python3 -I -B "$here/registry-dedupe.py" "$1" >/dev/null 2>&1)
}
run_counts() {
  has scripts/counts.py || return 0
  need_trusted counts.py; guard_outputs
  python3 -I -B "$here/counts.py" --write --root "$wt" >/dev/null 2>&1
}
# a scratch root for the two helpers that locate their tree from their own path: the trusted scripts, with prod-new as a symlink to the worktree's
mk_troot() {
  rm -rf "$dir/troot"; mkdir -p "$dir/troot" && cp -R "$here" "$dir/troot/scripts" && ln -s "$wt/prod-new" "$dir/troot/prod-new"
}

prev="$(git_wt rev-parse HEAD)"
i=0
while [[ $i -lt ${#names[@]} ]]; do
  name="${names[$i]}"; sha="${shas[$i]}"; pol="${pols[$i]}"; i=$((i + 1))
  short="${sha:0:8}"; t0=$SECONDS; auto=""; res="clean"
  addauto() { case " $auto " in *" $1 "*) ;; *) auto="${auto:+$auto }$1" ;; esac; }

  if git_wt merge-base --is-ancestor "$sha" HEAD 2>/dev/null; then
    add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"already-in"$'\t'"-"$'\t'"-"$'\t'"0"; continue
  fi
  # shellcheck disable=SC2310
  if ! git_wt merge --no-ff --no-edit -m "train: merge $name ($short)" "$sha" >/dev/null 2>&1; then
    conflicts="$(git_wt diff --name-only --diff-filter=U)"
    if [[ -z "$conflicts" ]]; then add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"ERROR"$'\t'"-"$'\t'"-"$'\t'"$((SECONDS - t0))"; stop "git merge of $name ($short) failed without conflicts"; fi
    res="resolved"; regen=0; ours="$(git_wt rev-parse HEAD)"
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      guard_modes "$f"; guard_parents "$f"
      tk="$(policy_for "$pol" "$f" 1)" || tk=""
      if [[ -n "$tk" ]]; then take_from "$tk" "$f"; addauto "take:${f##*/}"; continue; fi
      if union_policy "$pol" "$f"; then do_union "$f"; addauto "union:${f##*/}"; continue; fi
      case "$f" in
        README.md|docs/counts.json)
          stage_to 1 "$f" "$dir/b"; stage_to 2 "$f" "$dir/o"; stage_to 3 "$f" "$dir/t"
          git merge-file --ours -q "$dir/o" "$dir/b" "$dir/t"; put_file "$dir/o" "$f"; git_wt add -- "$f"; addauto counts; continue ;;
        scripts/tests/fixtures/assemble-golden-d020897.txt|prod-new/TEMPLATE-DIGEST)
          take_from "$ours" "$f"; regen=1; addauto golden; continue ;;
      esac
      if is_registry "$f"; then
        do_union "$f"; addauto union; continue
      fi
      tk="$(policy_for "$pol" "$f" 0)" || tk=""
      if [[ -n "$tk" ]]; then take_from "$tk" "$f"; addauto "take:${f##*/}"; continue; fi
      add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"CONFLICT"$'\t'"$f"$'\t'"-"$'\t'"$((SECONDS - t0))"
      stop "unresolved conflict in $f: ours (the train so far) ${ours:0:12}, theirs ($name) ${sha:0:12}"
    done <<EOF
$conflicts
EOF
    if [[ $regen -eq 1 ]]; then
      # the golden is regenerated on the resolved tree: the digest first, then the assembler's own --print-golden
      gold="scripts/tests/fixtures/assemble-golden-d020897.txt"
      hdr="$(head -n 1 "$wt/$gold" 2>/dev/null)"
      guard_outputs; guard_parents "$gold"; guard_parents prod-new/TEMPLATE-DIGEST; [[ -L "$wt/prod-new" ]] && unsafe prod-new "the worktree path is a symlink"
      if has scripts/template-digest.sh || has scripts/tests/assemble-multi-unit-selftest.sh; then mk_troot || stop "cannot build the trusted scratch root"; fi
      if has scripts/template-digest.sh; then need_trusted template-digest.sh; (cd "$wt" && bash "$dir/troot/scripts/template-digest.sh" --write >/dev/null 2>&1); fi
      if has scripts/tests/assemble-multi-unit-selftest.sh; then
        need_trusted tests/assemble-multi-unit-selftest.sh
        (cd "$wt" && bash "$dir/troot/scripts/tests/assemble-multi-unit-selftest.sh" --print-golden 2>/dev/null) > "$dir/golden" || true
        if [[ -s "$dir/golden" ]]; then { printf '%s\n' "$hdr"; tail -n +2 "$dir/golden"; } > "$dir/golden.out"; put_file "$dir/golden.out" "$gold"; fi
      fi
      git_wt add -- "$gold" prod-new/TEMPLATE-DIGEST 2>/dev/null
    fi
  fi

  # after every merge: dedupe the registries it touched, counts --write, fold into the merge commit
  guard_outputs
  touched="$(git_wt diff --name-only "$prev" HEAD 2>/dev/null; git_wt diff --name-only --cached 2>/dev/null)"
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    is_keyed "$f" || continue
    has "$f" && guard_parents "$f"
    if has scripts/registry-dedupe.py; then
      if ! run_dedupe "$f"; then add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"AMBIGUOUS"$'\t'"$f"$'\t'"-"$'\t'"$((SECONDS - t0))"; stop "registry-dedupe: ambiguous duplicate rows in $f (nothing rewritten)"; fi
      addauto dedupe
    fi
  done <<EOF
$touched
EOF
  run_counts && tool_counts && addauto counts
  git_wt add -u >/dev/null 2>&1
  if [[ "$res" == resolved ]]; then
    git_wt commit -q --no-edit >/dev/null 2>&1 || true
  elif [[ -n "$(git_wt status --porcelain --untracked-files=no)" ]]; then
    git_wt commit -q --amend --no-edit >/dev/null 2>&1
  fi
  [[ -z "$(git_wt status --porcelain --untracked-files=no)" ]] || { add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"ERROR"$'\t'"-"$'\t'"-"$'\t'"$((SECONDS - t0))"; stop "the tree is not committed after merging $name"; }

  warn_helpers "$prev"
  gargs=("$prev" HEAD)
  [[ -z "$merge_only" ]] || gargs+=(--only "$merge_only")
  [[ -z "$unpin" ]] || gargs+=(--shellcheck-unpinned "$unpin")
  glog="$dir/gates.log"
  (cd "$wt" && bash "$gates_sh" "${gargs[@]}") > "$glog" 2>&1; grc=$?
  if [[ $grc -ne 0 ]]; then
    add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"$res"$'\t'"${auto:--}"$'\t'"FAIL"$'\t'"$((SECONDS - t0))"
    grep -E '^(FAIL|     )' "$glog" | head -n 30 | sed 's/^/  gate: /'
    stop "gates failed after merging $name ($short)"
  fi
  add_row "$i"$'\t'"$name"$'\t'"$short"$'\t'"$res"$'\t'"${auto:--}"$'\t'"ok"$'\t'"$((SECONDS - t0))"
  prev="$(git_wt rev-parse HEAD)"
done

# the END of the train: the landing preflight (land-lock.sh --refresh-only) on the final tip, once, no lock, no push
if [[ -z "$only" || ",$only," == *,preflight,* ]]; then
  glog="$dir/preflight.log"
  (cd "$wt" && bash "$gates_sh" "$prev" HEAD --only preflight) > "$glog" 2>&1; grc=$?
  if [[ $grc -ne 0 ]]; then
    add_row "final"$'\t'"preflight"$'\t'"${prev:0:8}"$'\t'"-"$'\t'"-"$'\t'"FAIL"$'\t'"$SECONDS"
    grep -E '^(FAIL|     )' "$glog" | head -n 30 | sed 's/^/  gate: /'
    stop "the landing preflight (land-lock.sh --refresh-only) failed on the final tip"
  fi
  sed 's/^/preflight: /' "$glog" | head -n 3
fi

print_table
echo "train: ${#names[@]} row(s) merged, tip $(git_wt rev-parse --short=12 HEAD); no remote was touched"
cleanup 0
exit 0
