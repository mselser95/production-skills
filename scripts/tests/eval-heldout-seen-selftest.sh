#!/usr/bin/env bash
# eval-heldout-seen-selftest.sh -- proves benchmarks/eval/heldout-seen-check.sh: a promotion record whose skill_tree is at-or-after a heldout task's
# SEEN row is refused; a seen row after the tree, or no row, is allowed; a malformed ledger row is refused; the per-skill unseen count is printed.
# Hermetic. One line per case, then "N ok, M failed". Exit 0 | 1 | 2.
# Mutation (two): a copy of the subject that ignores the ledger (line marked MUT:ledger) must let the seen-before case through.
# provenance: candidate (ttl 2027-03-01) -- pinning: false; the rule is the hypothesis of notes/papers/2026-12-12-heldout-contamination.md
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
subject="$here/../../benchmarks/eval/heldout-seen-check.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/seen-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
T=$'\t'
case_() { # <label> <want-rc> <script> <root> [want-substring]
  local out rc; out="$(bash "$3" "$4" 2>&1)"; rc=$?
  if [[ $rc -eq $2 && ( -z "${5:-}" || "$out" == *"$5"* ) ]]; then ok=$((ok + 1)); echo "ok   $1"; else failed=$((failed + 1)); echo "FAIL $1 (rc $rc, want $2): $out"; fi
}
sub() { # <name> <ledger row or ->: a copy of the subject with its own ledger under $tmp/<name>/s
  mkdir -p "$tmp/$1/s"; cp "$subject" "$tmp/$1/s/heldout-seen-check.sh"
  { echo "# test ledger"; [[ "$2" == "-" ]] || printf '%s\n' "$2"; } >"$tmp/$1/s/heldout-seen.tsv"
}
corpus() { # <name> <promotion-json or ->: two heldout tasks prod-x/t1 (the one under test) and prod-x/t2 (never seen)
  local d="$tmp/$1/c/prod-x"; mkdir -p "$d/t1" "$d/t2"
  if [[ "$2" == "-" ]]; then printf '{"id":"t1","split":"heldout"}\n' >"$d/t1/task.json"
  else printf '{"id":"t1","split":"heldout","promotion":%s}\n' "$2" >"$d/t1/task.json"; fi
  printf '{"id":"t2","split":"heldout"}\n' >"$d/t2/task.json"
}
P='{"host":"claude","n":3,"bare_pass":0,"date":"2026-12-11","skill_tree":{"commit":"bbbbbbb","date":"2026-12-12"}}'
ROW="prod-x/t1${T}2026-12-12${T}aaaaaaa${T}diagnosed a failing cell"
run() { # <name> <label> <want-rc> [substr]
  case_ "$2" "$3" "$tmp/$1/s/heldout-seen-check.sh" "$tmp/$1/c" "${4:-}"
}
# seen on/before the tree date -> refused (same day counts as before); seen after the tree -> allowed; unseen -> allowed
sub before "$ROW"; corpus before "$P";                                   run before "seen before the tree (same day) -> RED" 1 "marked SEEN before the skill tree"
sub older "prod-x/t1${T}2026-12-01${T}aaaaaaa${T}x"; corpus older "$P"; run older "seen days before the tree -> RED" 1 "marked SEEN"
sub after "prod-x/t1${T}2026-12-13${T}aaaaaaa${T}x"; corpus after "$P";  run after "seen after the tree -> GREEN" 0
sub unseen -; corpus unseen "$P";                                        run unseen "unseen task -> GREEN" 0
sub norec "$ROW"; corpus norec -;                                        run norec "seen task, no promotion claim on a tree -> GREEN" 0
sub other "prod-x/t2${T}2026-12-01${T}aaaaaaa${T}x"; corpus other "$P";  run other "another task seen, this one unseen -> GREEN" 0
sub badtree "$ROW"; corpus badtree '{"skill_tree":{"commit":"zz","date":"2026-12-12"}}'; run badtree "skill_tree malformed -> RED" 1 "skill_tree must be"
# a seen task's promotion record must state its tree (object without skill_tree -> RED); legacy string and unseen tasks are exempt
NT='{"host":"claude","n":3,"bare_pass":0,"date":"2026-12-11"}'
sub notree "$ROW"; corpus notree "$NT";                                 run notree "seen task, promotion without skill_tree -> RED" 1 "states no skill_tree"
sub legacy "$ROW"; corpus legacy '"legacy"';                             run legacy "seen task, legacy promotion -> GREEN" 0
sub notree2 "prod-x/t2${T}2026-12-01${T}aaaaaaa${T}x"; corpus notree2 "$NT"; run notree2 "promotion without skill_tree, task unseen -> GREEN" 0
# malformed ledger rows
sub m3 "prod-x/t1${T}2026-12-12${T}aaaaaaa"; corpus m3 -;                run m3 "row with 3 fields -> RED" 1 "4 TAB-separated"
sub mdate "prod-x/t1${T}2026-13-45${T}aaaaaaa${T}x"; corpus mdate -;     run mdate "impossible date -> RED" 1 "real YYYY-MM-DD"
sub mhash "prod-x/t1${T}2026-12-12${T}HEAD${T}x"; corpus mhash -;        run mhash "commit not hex -> RED" 1 "7..40 lowercase hex"
sub mlearn "prod-x/t1${T}2026-12-12${T}aaaaaaa${T} "; corpus mlearn -;   run mlearn "empty learned -> RED" 1 "must not be empty"
sub mtask "prod-x/nope${T}2026-12-12${T}aaaaaaa${T}x"; corpus mtask -;   run mtask "task not in the corpus -> RED" 1 "not a heldout task"
sub msp "prod-x/t1 2026-12-12 aaaaaaa x"; corpus msp -;                  run msp "spaces instead of TABs -> RED" 1 "4 TAB-separated"
# the unseen count is printed per skill
sub cnt "$ROW"; corpus cnt -;                                            run cnt "unseen count printed (prod-x 1/2)" 0 "prod-x 1/2"
# missing ledger is not a pass
sub gone -; rm "$tmp/gone/s/heldout-seen.tsv"; corpus gone -;            run gone "ledger missing -> rc 2" 2
# ancestry: a real repo; the seen commit is an ancestor of the tree -> RED, a descendant -> GREEN (dates deliberately say the opposite)
g="$tmp/git"; mkdir -p "$g"; ( cd "$g" && git init -q && git config user.email t@t && git config user.name t && git config commit.gpgsign false \
  && echo 1 >a && git add a && git commit -qm c1 && echo 2 >a && git commit -qam c2 && echo 3 >a && git commit -qam c3 ) >/dev/null 2>&1
c1="$(git -C "$g" rev-parse --short=12 HEAD~2)"; c3="$(git -C "$g" rev-parse --short=12 HEAD)"
for kind in anc desc; do
  mkdir -p "$g/benchmarks/eval-$kind"; cp "$subject" "$g/benchmarks/eval-$kind/heldout-seen-check.sh"
  if [[ $kind == anc ]]; then seen_c=$c1 tree_c=$c3 seen_d=2026-12-20; else seen_c=$c3 tree_c=$c1 seen_d=2026-12-01; fi
  printf 'prod-x/t1\t%s\t%s\tx\n' "$seen_d" "$seen_c" >"$g/benchmarks/eval-$kind/heldout-seen.tsv"
  mkdir -p "$tmp/$kind/c/prod-x/t1" "$tmp/$kind/c/prod-x/t2"
  printf '{"id":"t1","split":"heldout","promotion":{"skill_tree":{"commit":"%s","date":"2026-12-10"}}}\n' "$tree_c" >"$tmp/$kind/c/prod-x/t1/task.json"
  printf '{"id":"t2","split":"heldout"}\n' >"$tmp/$kind/c/prod-x/t2/task.json"
done
case_ "git: seen commit is an ancestor of the tree (date says after) -> RED" 1 "$g/benchmarks/eval-anc/heldout-seen-check.sh" "$tmp/anc/c" "SEEN before"
case_ "git: seen commit descends from the tree (date says before) -> GREEN" 0 "$g/benchmarks/eval-desc/heldout-seen-check.sh" "$tmp/desc/c"
# mutation: ignore the ledger; the seen-before case must go GREEN (so the real check is what made it RED)
mut="$tmp/mut/heldout-seen-check.sh"; mkdir -p "$tmp/mut"; sed 's/seen\.get(name, \[\]):  # MUT:ledger/[]:/' "$subject" >"$mut"
if [[ "$(grep -c 'for date, commit in \[\]:' "$mut")" -eq 1 ]]; then ok=$((ok + 1)); echo "ok   mutation applied"; else failed=$((failed + 1)); echo "FAIL mutation not applied"; fi
cp "$tmp/before/s/heldout-seen.tsv" "$tmp/mut/"
ok0=$ok
case_ "mutant (ledger ignored) lets the seen-before case through" 0 "$mut" "$tmp/before/c"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: ledger-ignored"; fi
# mutation 2: drop the missing-skill_tree refusal; the notree case must go GREEN
mut2="$tmp/mut2/heldout-seen-check.sh"; mkdir -p "$tmp/mut2"; sed 's/if name in seen and isinstance(p, dict):/if False:/' "$subject" >"$mut2"
if [[ "$(grep -c 'if False:' "$mut2")" -eq 1 ]]; then ok=$((ok + 1)); echo "ok   mutation 2 applied"; else failed=$((failed + 1)); echo "FAIL mutation 2 not applied"; fi
cp "$tmp/notree/s/heldout-seen.tsv" "$tmp/mut2/"
ok0=$ok
case_ "mutant (no-skill_tree rule dropped) lets the seen/no-tree case through" 0 "$mut2" "$tmp/notree/c"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: no-skill-tree-rule-dropped"; fi
# the real corpus + ledger are clean and record the 2026-12-12 case
out="$(bash "$subject" 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"heldout-unseen per skill: "* ]] && grep -q "^prod-new/ledger-invariants-ratified${T}2026-12-12${T}71b24f0a${T}" "$here/../../benchmarks/eval/heldout-seen.tsv"; then
  ok=$((ok + 1)); echo "ok   real corpus ok and the ledger records ledger-invariants-ratified at 71b24f0a"; else failed=$((failed + 1)); echo "FAIL real corpus (rc $rc): $out"; fi
echo "$ok ok, $failed failed"
(( ok + failed )) || exit 2
(( failed == 0 ))
