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

take_from() { # take_from SHA FILE : the file as SHA has it (removed when SHA has none)
  if git_wt cat-file -e "$1:$2" 2>/dev/null; then git_wt show "$1:$2" > "$wt/$2" && git_wt add -- "$2"; else git_wt rm -q -f -- "$2"; fi
}
stage_to() { # stage_to N FILE OUT : stage N of FILE (empty when that side lacks it)
  git_wt show ":$1:$2" > "$3" 2>/dev/null || : > "$3"
}

do_union() { # do_union FILE : both sides' lines, base lines once
  stage_to 1 "$1" "$dir/b"; stage_to 2 "$1" "$dir/o"; stage_to 3 "$1" "$dir/t"
  git merge-file --union -q "$dir/o" "$dir/b" "$dir/t"; cp "$dir/o" "$wt/$1"; git_wt add -- "$1"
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
  (cd "$wt" && python3 -I -B scripts/registry-dedupe.py "$1" >/dev/null 2>&1)
}
run_counts() { has scripts/counts.py || return 0; (cd "$wt" && python3 -I -B scripts/counts.py --write >/dev/null 2>&1); }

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
      tk="$(policy_for "$pol" "$f" 1)" || tk=""
      if [[ -n "$tk" ]]; then take_from "$tk" "$f"; addauto "take:${f##*/}"; continue; fi
      if union_policy "$pol" "$f"; then do_union "$f"; addauto "union:${f##*/}"; continue; fi
      case "$f" in
        README.md|docs/counts.json)
          stage_to 1 "$f" "$dir/b"; stage_to 2 "$f" "$dir/o"; stage_to 3 "$f" "$dir/t"
          git merge-file --ours -q "$dir/o" "$dir/b" "$dir/t"; cp "$dir/o" "$wt/$f"; git_wt add -- "$f"; addauto counts; continue ;;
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
      has scripts/template-digest.sh && (cd "$wt" && bash scripts/template-digest.sh --write >/dev/null 2>&1)
      if has scripts/tests/assemble-multi-unit-selftest.sh; then
        (cd "$wt" && bash scripts/tests/assemble-multi-unit-selftest.sh --print-golden 2>/dev/null) > "$dir/golden" || true
        if [[ -s "$dir/golden" ]]; then { printf '%s\n' "$hdr"; tail -n +2 "$dir/golden"; } > "$wt/$gold"; fi
      fi
      git_wt add -- "$gold" prod-new/TEMPLATE-DIGEST 2>/dev/null
    fi
  fi

  # after every merge: dedupe the registries it touched, counts --write, fold into the merge commit
  touched="$(git_wt diff --name-only "$prev" HEAD 2>/dev/null; git_wt diff --name-only --cached 2>/dev/null)"
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    is_keyed "$f" || continue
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

  gargs=("$prev" HEAD)
  [[ -z "$only" ]] || gargs+=(--only "$only")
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

print_table
echo "train: ${#names[@]} row(s) merged, tip $(git_wt rev-parse --short=12 HEAD); no remote was touched"
cleanup 0
exit 0
