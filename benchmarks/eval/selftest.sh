#!/usr/bin/env bash
# shellcheck disable=SC2034  # the per-group DO_DECL_<group> lists are read through ${!v} indirection
# selftest.sh -- the harness proves itself, hermetically (no network, no model,
# < 60 s). Every guarded property is shown RED on a fixture where it is false
# and GREEN where it holds; a gate that cannot go red is not a gate.
#
# Exit: 0 every case passed | 1 a case failed | 2 no case ran
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1

# PARTS (S24). The suite is sharded so CI runs the parts in parallel and `make eval` runs them all in turn: `selftest.sh <part>` runs the
# sections (GROUPS: g1 g14 ... below, one `if own gN; then ... fi` region each, in file order) that part owns; every part sets up the fixtures
# (corpus, skills, cell) and nothing else of the others. A group's cases run in exactly ONE part: the part table below is the only owner map,
# and every part's accounting (case 17p) proves (a) the parts' groups are exactly ALL_GROUPS, each once, (b) every region's guard was
# consulted in this run, (c) this part ran exactly the groups it owns. `selftest.sh --parts` prints the part names (the Makefile and the
# workflow matrix are pinned to them). An unset or unknown part refuses (exit 2): a bare run no longer checks anything, so it must not pass.
EVAL_PARTS="adapters adapters2 core rows rows2 g23 kp0 kp1 kp2 kp3"
ALL_GROUPS="g1 g14 g15 g15p g14q g14q2 g16 g18 g19 g21 g22 g23 g24 g25 g26 g27 g28 g29 gkp0 gkp1 gkp2 gkp3"
part_groups() { # <part> -> its groups, one line; non-zero for an unknown part
  case "$1" in
    adapters) echo "g14 g15 g15p g14q g14q2 g16" ;;
    adapters2) echo "g21 g22" ;;
    core)     echo "g1 g24" ;;
    g23)      echo "g23" ;;
    kp0|kp1|kp2|kp3) echo "g$1" ;;   # the keepcell property/mutation slices (selftest.d/kp-units.sh, SLICES in kp-helpers.sh)
    rows)     echo "g18 g19 g25" ;;
    rows2)    echo "g26 g27 g28 g29" ;;
    *) return 1 ;;
  esac
}
if [[ "${1:-}" == --parts ]]; then echo "$EVAL_PARTS"; exit 0; fi
# `--part-of <group>` prints the part that owns the group (the pre-push guard derives which eval legs a change selects from this and from the `own`/`owned`
# guards of selftest.d/, never from a hand-copied list: scripts/prepush-guard.sh, `@eval` rows of benchmarks/prepush-extra-inputs.tsv). Empty + exit 1: no owner.
if [[ "${1:-}" == --part-of ]]; then for po_p in $EVAL_PARTS; do case " $(part_groups "$po_p") " in *" ${2:-} "*) echo "$po_p"; exit 0 ;; esac; done; exit 1; fi
PART="${1:-}"
if [[ -z "$PART" ]] || ! PART_GROUPS="$(part_groups "$PART")"; then
  echo "selftest: FAIL -- part '${PART}' is not one of: $EVAL_PARTS (usage: selftest.sh <part> | --parts)" >&2; exit 2
fi
OWN_SEEN="" OWN_RAN=""
owned() { case " $PART_GROUPS " in *" $1 "*) return 0 ;; esac; return 1; }   # pure: re-opens a region around a helper every part defines
own() { # <group>: record that its guard was consulted; 0 iff this part owns it
  OWN_SEEN="$OWN_SEEN $1"
  case " $PART_GROUPS " in *" $1 "*) OWN_RAN="$OWN_RAN $1"; return 0 ;; esac
  return 1
}

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# THE PARTS (selftest.d/) ARE THE `source "$here/selftest.d/<name>.sh"` LINES BELOW, and that is their one list. Before any case runs: a part that is
# missing or unreadable (`source` would print an error and carry on, its cases silently gone) or a *.sh in selftest.d/ that nothing sources (an orphan)
# refuses the whole suite, exit 2. No `source ... || exit`: a part may legitimately end non-zero.
sd_listed="$(sed -n 's|^source "\$here/selftest\.d/\(.*\)\.sh"$|\1|p' "$here/selftest.sh")"
[[ -n "$sd_listed" ]] || { echo "eval selftest: no selftest.d part is sourced by selftest.sh" >&2; exit 2; }
for sd_p in $sd_listed; do
  [[ -r "$here/selftest.d/$sd_p.sh" ]] || { echo "eval selftest: missing selftest.d/$sd_p.sh" >&2; exit 2; }
done
for sd_f in "$here"/selftest.d/*.sh; do
  [[ -e "$sd_f" ]] || continue
  case $'\n'"$sd_listed"$'\n' in *$'\n'"$(basename "$sd_f" .sh)"$'\n'*) ;; *) echo "eval selftest: selftest.d/$(basename "$sd_f") is not sourced by selftest.sh (orphan part)" >&2; exit 2 ;; esac
done
# HERMETIC FROM THE FIRST LINE: the suite root is created here (the ONE use of the caller's TMPDIR, a mktemp and nothing else) and
# TMPDIR and HOME are re-exported under it BEFORE anything runs, so run.sh's startup sweep, every mktemp and every adapter act inside the
# root and never in the caller's real temp dir or home. `inroot` (below) re-checks this in every helper that starts the harness.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/eval-selftest.XXXXXX")" || { echo "selftest: cannot create the suite root" >&2; exit 2; }
SUITE_ROOT="$tmp"; mkdir -p "$tmp/tmp" "$tmp/home"
export TMPDIR="$tmp/tmp" HOME="$tmp/home"
trap 'rm -rf "$tmp"' EXIT
# GUARD: a generic bound on a case that waits forever (a hung host or grader was only caught by CI's 10-minute job limit). "$GUARD" <cmd...> runs
# the command under coreutils `timeout` ($SELFTEST_CASE_TIMEOUT, default 120 s per invocation, then KILL after 5 s); on a timeout (rc 124, or 137 after
# the KILL) it appends the command to $tmp/timedout and keeps the rc, and the next `note` turns that case into `FAIL <case> -- timed out: ...`. It wraps
# the invocations of run.sh and keepcell.py only (not every trivial command). The path of `timeout` is resolved here, so a case with a reduced PATH
# still gets the guard; with no `timeout` on the host it degrades to a plain exec (the container has it).
GUARD="$tmp/guard.sh"; : >"$tmp/timedout"
tbin="$(command -v timeout || true)"
if [[ -n "$tbin" ]]; then
  cat >"$GUARD" <<EOF
#!/bin/bash
"$tbin" -k 5 "\${SELFTEST_CASE_TIMEOUT:-120}" "\$@"; rc=\$?
if [ "\$rc" -eq 124 ] || [ "\$rc" -eq 137 ]; then printf '%s\n' "\$*" | head -c 200 >>"$tmp/timedout"; echo >>"$tmp/timedout"; fi
exit "\$rc"
EOF
else printf '#!/bin/bash\nexec "$@"\n' >"$GUARD"; fi
chmod +x "$GUARD"
# WATCHDOG for the signal/pid cases (26d/26e/26j), which cannot sit behind GUARD (the pid they signal must be run.sh's own): a SIDECAR, not in the
# process chain. wdstart <pid> [-]: after $SELFTEST_WD_SECS (30) it records the hang in $tmp/timedout (the next `note` FAILs by name) and KILLs the pid
# (`-` as 2nd arg: its process group). wdstop kills the sidecar and its sleep (no orphan).
wdstart() {
  local pid="$1" grp="${2:-}" secs="${SELFTEST_WD_SECS:-30}"
  ( trap 'kill "$sp" 2>/dev/null; exit 0' TERM; sleep "$secs" & sp=$!; wait "$sp"
    printf 'watchdog: pid %s still running after %ss\n' "$pid" "$secs" >>"$tmp/timedout"; kill -KILL -- "${grp}${pid}" 2>/dev/null ) &
  WDPID=$!
}
wdstop() { kill "$WDPID" 2>/dev/null; wait "$WDPID" 2>/dev/null; return 0; }
# A case lost to a helper that this part never defined ("command not found") registers NO note, so nothing would fail. bash 4+ calls this
# handler for every unknown command (also inside $(...) and ( ... ) subshells, which inherit it): it records the name, still reports and returns
# 127, and case 17c fails the part if any name was recorded. On bash 3.2 (macOS /bin/bash) the handler is never called: there 17c passes vacuously
# and the id-multiset comparison (README) is the only guard.
command_not_found_handle() { printf '%s\n' "$1" >>"$tmp/cnf"; echo "${0##*/}: $1: command not found" >&2; return 127; }
# inroot [path...]: fail the WHOLE suite (one line, exit 97) unless the exported TMPDIR is under $SUITE_ROOT/tmp, the exported HOME under
# $SUITE_ROOT/home and every path given (the TMPDIR/HOME a helper overrides with) under $SUITE_ROOT. `..` is never accepted.
_under() { case "$1" in *"/.."*|*"../"*) return 1 ;; "$2"|"$2"/*) return 0 ;; esac; return 1; }
# shellcheck disable=SC2120  # the callers that pass paths live in the selftest.d/ parts, which are linted on their own
inroot() {
  local p
  _under "${TMPDIR:-}" "$SUITE_ROOT/tmp" || { echo "selftest: FATAL: TMPDIR '${TMPDIR:-}' is not under the suite root $SUITE_ROOT/tmp: refusing to start the harness outside it" >&2; exit 97; }
  _under "${HOME:-}" "$SUITE_ROOT/home" || { echo "selftest: FATAL: HOME '${HOME:-}' is not under the suite root $SUITE_ROOT/home: refusing to start the harness outside it" >&2; exit 97; }
  for p in "$@"; do
    _under "$p" "$SUITE_ROOT" && [[ "$p" != "$SUITE_ROOT" ]] || { echo "selftest: FATAL: '$p' is not under the suite root $SUITE_ROOT: refusing to start the harness outside it" >&2; exit 97; }
  done
}
pass=0 total=0
note() { # name ok(0/1) detail
  total=$((total + 1))
  if [[ -s "$tmp/timedout" ]]; then   # a guarded invocation (GUARD, below) hit its time limit since the last note: THIS case fails, by name
    set -- "$1" 1 "timed out: $(head -c 300 "$tmp/timedout" | tr '\n' ';')"; : >"$tmp/timedout"
  fi
  if [[ "$2" -eq 0 ]]; then pass=$((pass + 1)); printf '  ok    %s\n' "$1"
  else printf '  FAIL  %s -- %s\n' "$1" "$3"; fi
}
# Platform-guarded cases. Seatbelt (sandbox-exec) and the macOS keychain CLI (security) exist on
# Darwin only; a case that needs one is guarded with `darwin_only <id>`, which on any other
# platform prints `SKIP <id> (darwin-only)` and returns 1. The ONE declaration of which cases
# those are is the next line; the accounting at the bottom fails on any drift, on either platform.
DO_DECL_g14q2="14q2 14u2"
DO_DECL_g14q="14r 14s 14s2 14s3 14t 14u 14v 14v2 14v3 14v4 19x2"
DO_DECL_g15="15a 15b 15n 15o"
DO_DECL_g15p="15i 15p 15q 15r 15s 15t 15u 15v 15w 15x 15y 15z1 15z2 15z3 15z4"
DO_DECL_g19="19q"
DO_DECL_g21="21a"
DO_DECL_g22="22s"
DO_DECL_g24="24a 24b 24c 24d 24e 24f 24g 24h 24i 24j 24k 24l 24m 24n 24o 24p 24q 24r"
DO_DECL_g26="26l"
# (declared per group, all together HERE, not in each group's region; the part's accounting (17) wants the ids of the groups it ran, nothing else)
DARWIN_ONLY_DECLARED=""; for g in $ALL_GROUPS; do v="DO_DECL_$g"; DARWIN_ONLY_DECLARED="$DARWIN_ONLY_DECLARED ${!v:-}"; done
PLATFORM="$(uname)"; DO_SEEN="" DO_SKIPPED=""
# The interpreter a sandbox CELL runs. A venv python (the PyYAML one the pre-push guard needs first on PATH) lives under a denied root
# (/var/folders, /Users), so inside a cell its pyvenv.cfg and symlink are unreadable and it dies (rc 71). The cell is given the BASE
# interpreter (sys._base_executable: outside every denied root, or re-allowed by --allow-read base_prefix); with no venv it is the same python3.
PYBASE="$(python3 -I -B -c 'import sys;print(sys._base_executable)')"; export PYBASE
darwin_only() {
  DO_SEEN="$DO_SEEN $1"
  [[ "$PLATFORM" == Darwin ]] && return 0
  DO_SKIPPED="$DO_SKIPPED $1"; printf '  SKIP  %s (darwin-only)\n' "$1"; return 1
}
# On a platform with no seatbelt the claude adapter refuses an unconfined run (exit 79); every case
# that is not ABOUT the sandbox opts out explicitly, as a user would, and asserts the row says so.
nosb_default=(); [[ "$PLATFORM" == Darwin ]] || nosb_default=(EVAL_CLAUDE_NO_SANDBOX=1)
want_sandbox=seatbelt; [[ "$PLATFORM" == Darwin ]] || want_sandbox=off
rowval() { python3 -I -B -c 'import json,sys
rows=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]
v=rows[int(sys.argv[3])].get(sys.argv[2],"<absent>")
print(str(v).lower() if isinstance(v,bool) else v)' "$1" "$2" "${3:--1}"; }
section() { awk -v s="--$2--" '/^--.*--$/ {on = ($0 == s); next} on' "$1"; }   # body of one stub-record section
nrows() { grep -c . "$1" 2>/dev/null || echo 0; }

# ---- fixtures ---------------------------------------------------------------
# mktask <root> <skill> <id> <split> <grader: good|always0|always1|jsonobj> [prompt]
#   TASK_KIND=<kind> (default seeded) is written as task.json "kind"; TASK_LANG=<lang> (default go) as "language".
#   jsonobj: passes iff the agent output file is a JSON object with found==1; its reference writes
#   {"found":1} (or $REF_OUT) to the output file instead of touching done.txt.
mktask() {
  local d="$1/$2/$3"; mkdir -p "$d/fixture" "$d/reference"
  printf '{"id":"%s","skill":"%s","split":"%s","kind":"%s","language":"%s","prompt":"%s","timeout_s":%s,"max_budget_usd":0.5,"agent_mode":"read-only"}\n' \
    "$3" "$2" "$4" "${TASK_KIND:-seeded}" "${TASK_LANG:-go}" "${6:-Create done.txt in the repo.}" "${TASK_TIMEOUT:-20}" >"$d/task.json"
  echo "fixture file" >"$d/fixture/README.md"
  case "$5" in
    good) printf '#!/usr/bin/env bash\nif [ -f "$1/done.txt" ]; then echo "{\\"found\\":1,\\"false_positives\\":0}"; exit 0; fi\necho "{\\"found\\":0,\\"false_positives\\":0}"; exit 1\n' >"$d/grade.sh" ;;
    always0) printf '#!/usr/bin/env bash\necho "{\\"found\\":1}"; exit 0\n' >"$d/grade.sh" ;;
    always1) printf '#!/usr/bin/env bash\necho "{\\"found\\":0}"; exit 1\n' >"$d/grade.sh" ;;
    jsonobj) cat >"$d/grade.sh" <<'GRADER'
#!/usr/bin/env bash
if python3 -I -B -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if isinstance(d,dict) and d.get("found")==1 else 1)' "$2" 2>/dev/null; then
  echo '{"found":1,"false_positives":0}'; exit 0
fi
echo '{"found":0,"false_positives":0}'; exit 1
GRADER
    ;;
  esac
  if [[ "$5" == jsonobj ]]; then
    local refout='{"found":1}'; [[ -n "${REF_OUT:-}" ]] && refout="$REF_OUT"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q >"$2"\n' "$refout" >"$d/reference/solve.sh"
  else
    printf '#!/usr/bin/env bash\ntouch "$1/done.txt"\n' >"$d/reference/solve.sh"
  fi
  chmod +x "$d/grade.sh" "$d/reference/solve.sh"
  echo "$d"
}
corpus="$tmp/corpus"; good="$(mktask "$corpus" prod-review t-good heldout good)"
# a skills root whose references/ is a SYMLINK, as in the real repo
skills="$tmp/skills"; mkdir -p "$skills/prod-review" "$tmp/shared"
echo "---
name: prod-review
---" >"$skills/prod-review/SKILL.md"; echo "shared reference text" >"$tmp/shared/ref.md"
ln -s ../../shared "$skills/prod-review/references"

# cell <results> <task> <arm> <mode> [extra env assignments...]
cell() {
  local res="$1" task="$2" arm="$3" mode="$4"; shift 4
  inroot
  env STUB_MODE="$mode" STUB_SOLVE_CMD="$task/reference/solve.sh" EVAL_SKILLS_ROOT="$skills" "$@" \
    "$GUARD" bash "$here/run.sh" --task "$task" --arm "$arm" --host stub --rep 1 --out "$res" >/dev/null 2>&1
}

if own g1; then
# ---- 1-4: the stub through the runner ----------------------------------------
r="$tmp/r1.jsonl"; cell "$r" "$good" skill solve
ok=1; [[ "$(rowval "$r" pass)" == true && "$(rowval "$r" tokens_in)" == 1200 && "$(rowval "$r" cost_usd)" == 0.01 && "$(rowval "$r" exit)" == 0 ]] && ok=0
note "1 stub solve -> pass:true, usage carried" $ok "row: $(cat "$r" 2>&1 | cut -c1-300)"
python3 -I -B - "$r" <<'PY' && ok=0 || ok=1
import json, sys
need = "task skill split arm host model rep pass metrics tokens_in tokens_out cost_usd duration_s exit timed_out skill_sha harness_sha ts".split()
r = json.loads(open(sys.argv[1]).readline())
sys.exit(0 if all(k in r for k in need) and r["metrics"].get("found") == 1 else 1)
PY
note "1b row carries every contract key + grader metrics" $ok "missing keys in $(cat "$r" | cut -c1-200)"

r="$tmp/r2.jsonl"; cell "$r" "$good" skill noop
ok=1; [[ "$(rowval "$r" pass)" == false && "$(rowval "$r" exit)" == 0 ]] && ok=0
note "2 stub noop -> pass:false" $ok "row: $(cat "$r" 2>&1 | cut -c1-300)"

r="$tmp/r3.jsonl"; secs=$((4000 + RANDOM % 900)); tt="$(TASK_TIMEOUT=2 mktask "$corpus" prod-review t-slow dev good)"
cell "$r" "$tt" skill timeout STUB_CHILD_SECS="$secs"
# EVENT, not clock: wait until the killed cell's child is gone (a generous 20 s guard only ends the wait; 3b below fails if it is still alive)
for _ in $(seq 200); do pgrep -f "sleep $secs" >/dev/null || break; sleep 0.1; done
ok=1; [[ "$(nrows "$r")" == 1 && "$(rowval "$r" timed_out)" == true && "$(rowval "$r" pass)" == false ]] && ok=0
note "3 stub timeout -> row, timed_out:true, pass:false" $ok "row: $(cat "$r" 2>&1 | cut -c1-300)"
# p695: "no process found" proves nothing unless the process lister can SEE one (a sandbox denial or a minimal container finds nothing and every absence check passes vacuously): start a sentinel child and require pgrep to list it.
pl_usable() { local p out me n=1; me="${BASHPID:-$$}"; sleep 300 & p=$!; out="$(pgrep -P "$me" 2>/dev/null)"; case $'\n'"$out"$'\n' in *$'\n'"$p"$'\n'*) n=0 ;; esac; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return $n; }
if pl_usable; then
stray="$(pgrep -f "sleep $secs" || true)"
if [[ -z "$stray" ]]; then r=0; else r=1; fi; note "3b no stray child survives the timeout" "$r" "pid(s) still alive: $stray"
[[ -n "$stray" ]] && kill $stray 2>/dev/null
elif [[ ${CI:-} == true ]]; then note "3b no stray child survives the timeout" 1 "pgrep cannot list a sentinel child on a CI host"
else printf "  SKIP (host)  %s (pgrep cannot list processes here)\n" "3b no stray child survives the timeout"; fi

r="$tmp/r4.jsonl"; cell "$r" "$good" skill crash
ok=1; [[ "$(nrows "$r")" == 1 && "$(rowval "$r" pass)" == false && "$(rowval "$r" error)" == *"host exit 3"* ]] && ok=0
note "4 stub crash -> row with error" $ok "row: $(cat "$r" 2>&1 | cut -c1-300)"

# ---- 5-6: isolation ----------------------------------------------------------
mkdir -p "$tmp/t5s" "$tmp/t5b"; cell "$tmp/r5.jsonl" "$good" skill solve EVAL_KEEP=1 TMPDIR="$tmp/t5s"; rec="$(find "$tmp/t5s" -name stub-record.txt | head -1)"
ok=1; grep -q '^\./skills/prod-review/SKILL.md$' "$rec" && grep -q '^\./skills/prod-review/references/ref.md$' "$rec" \
  && [[ -z "$(section "$rec" home-symlinks)" ]] && ok=0
note "5a arm skill: SKILL.md in isolated home, symlinked reference dereferenced" $ok "record: $(grep -c . "$rec") lines; symlinks: $(section "$rec" home-symlinks | tr '\n' ' ')"
ok=1; grep -qx 'Use the prod-review skill for this.' "$rec" && ok=0
note "5a2 arm skill: prompt gets the one-line suffix" $ok "prompt tail: $(tail -n 3 "$rec")"
cell "$tmp/r5b.jsonl" "$good" bare solve EVAL_KEEP=1 TMPDIR="$tmp/t5b"; rec="$(find "$tmp/t5b" -name stub-record.txt | head -1)"
ok=1; ! grep -q 'SKILL.md\|skills' "$rec" && ! grep -q 'Use the .* skill' "$rec" && ok=0
note "5b arm bare: nothing installed, prompt unchanged" $ok "record: $(grep -n 'skill' "$rec" | head -3)"

wl="$(section "$rec" workdir)"   # captured, then matched (no early-exit grep on a pipe under pipefail)
ok=1; [[ "$wl" == *README.md* && "$wl" != *grade.sh* && "$wl" != *reference* && "$wl" != *task.json* && "$wl" != *solve.sh* ]] && ok=0
note "6 grade.sh / reference / task.json never in the agent's workdir" $ok "workdir listing: $(echo "$wl" | tr '\n' ' ')"

# ---- 7: lint goes red where it must ------------------------------------------
fi
lint_case() { # name root want_rc want_substring
  local out rc; out="$(bash "$here/lint.sh" "$2" 2>&1)"; rc=$?
  if [[ $rc -eq $3 && "$out" == *"$4"* ]]; then r=0; else r=1; fi; note "$1" "$r" "rc=$rc want=$3, wanted '$4' in: $(echo "$out" | tail -n 4 | tr '\n' ' ')"
}
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/kp-helpers.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/kp-units.sh"
if owned g1; then
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/01-lib-lint.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/02-lib-keepcell.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/03-lib-report-runner.sh"
fi
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/04-fixtures-adapters.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g14-g15p.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g14q-g16.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g18-g21.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g22-g23.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g24.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g25.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g26.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g27.sh"
# shellcheck source=/dev/null  # NOT followed: every selftest.d/ part is linted on its own (scripts/lint-parallel.sh lints each tracked file); following them re-merges the suite into one analysis of ~6 GB
source "$here/selftest.d/g28.sh"
source "$here/selftest.d/g29.sh"
# 20 runs in EVERY part (not a group): in CI each leg is its own checkout, so a part that left bytecode behind is only seen by its own run
# ---- 20: no bytecode litter outside the corpus -----------------------------------------------------
pyc="$(find "$here" -name __pycache__ -not -path "$here/corpus/*" 2>/dev/null | head -3 | tr '\n' ' ')"
if [[ -z "$pyc" ]]; then ok=0; else ok=1; fi
note "20 no __pycache__ under benchmarks/eval outside corpus/ after the run" $ok "found: $pyc"

# 17g the case guard (GUARD, top of file): a command that outlives its limit fails the case BY NAME in seconds, not at CI's job limit. A fake host that
# sleeps 300 s runs under a 3 s override; the guard must return 124 within 10 s and leave the marker, and `note` must turn the next case into a FAIL
# that names it. The mutant guard (the 124/137 test cannot match, so no marker) must go RED.
guardcheck() { # guardcheck <guard script> -> failing ids
  local g="$1" bad="" t0 rc el mk out
  : >"$tmp/timedout"; t0=$SECONDS
  SELFTEST_CASE_TIMEOUT=3 "$g" bash -c 'exec sleep 300' >/dev/null 2>&1; rc=$?; el=$((SECONDS - t0))
  mk="$(cat "$tmp/timedout")"; : >"$tmp/timedout"
  [[ $rc -eq 124 ]] || bad="$bad rc=$rc"
  (( el <= 10 )) || bad="$bad wall=${el}s"
  [[ "$mk" == *"sleep 300"* ]] || bad="$bad nomarker"
  printf 'bash -c x\n' >"$tmp/timedout"
  out="$( total=0 pass=0; note "hung-case-name" 0 "" )"; : >"$tmp/timedout"
  [[ "$out" == *"FAIL  hung-case-name -- timed out"* ]] || bad="$bad nofail"
  echo "$bad"
}
kp="$(guardcheck "$GUARD")"; note "17g a command that outlives its limit (fake host sleeping 300 s, limit 3 s) returns 124 in <= 10 s, is recorded, and the next case FAILs by name with 'timed out'" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "bad: $kp"
sed 's/-eq 124/-eq 999/; s/-eq 137/-eq 999/' "$GUARD" >"$tmp/guard-mut.sh"; chmod +x "$tmp/guard-mut.sh"
cmp -s "$GUARD" "$tmp/guard-mut.sh" && { [[ -z "$tbin" ]] || note "17h mutation applied" 1 "sed changed nothing"; }
if [[ -n "$tbin" ]]; then kp="$(guardcheck "$tmp/guard-mut.sh")"; if [[ "$kp" == *nomarker* ]]; then r=0; else r=1; fi; note "17h mutant guard (timeout never recorded) is RED on 'nomarker'" "$r" "got: $kp"; fi

# 17i the sidecar watchdog (wdstart): a runner that outlives its limit (here: sleep 6 against SELFTEST_WD_SECS=3, in its own session like case 26e) is KILLed at
# ~3 s (rc 137), the hang is recorded and `note` FAILs the next case by name. The mutant (wdstart does nothing) lets it run to the end: no kill, no record.
wdcheck() { # wdcheck [mutant] -> failing ids
  local bad="" pid rc mk
  [[ "${1:-}" == mutant ]] && wdstart() { WDPID=; }
  : >"$tmp/timedout"
  python3 -I -B -c 'import os,sys;os.setsid();os.execvp(sys.argv[1],sys.argv[1:])' sleep 6 >/dev/null 2>&1 & pid=$!
  SELFTEST_WD_SECS=3 wdstart "$pid" -; wait "$pid"; rc=$?; wdstop
  mk="$(cat "$tmp/timedout")"; : >"$tmp/timedout"
  [[ $rc -eq 137 ]] || bad="$bad rc=$rc"; [[ "$mk" == *"watchdog: pid $pid"* ]] || bad="$bad norecord"
  echo "$bad"
}
kp="$(wdcheck)"; note "17i the sidecar watchdog KILLs a runner that outlives its limit (3 s override vs sleep 6): rc 137 in <= 5 s, the hang recorded for the next case" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "bad: $kp"
kp="$(wdcheck mutant)"; if [[ "$kp" == *norecord* ]]; then r=0; else r=1; fi; note "17j mutant watchdog (no kill, no record) is RED on 'norecord'" "$r" "got: $kp"

# part accounting (17p): the owner map is a partition of ALL_GROUPS, every region's guard ran here, this part ran exactly its groups
sorted_ids() { printf '%s\n' "$@" | grep . | sort | tr '\n' ' ' || true; }
union=""; for p in $EVAL_PARTS; do union="$union $(part_groups "$p")"; done
if [[ "$(sorted_ids $union)" == "$(sorted_ids $ALL_GROUPS)" && "$(sorted_ids $OWN_SEEN)" == "$(sorted_ids $ALL_GROUPS)" && "$(sorted_ids $OWN_RAN)" == "$(sorted_ids $PART_GROUPS)" ]]; then ok=0; else ok=1; fi
note "17p part '$PART' accounting: parts own [$(sorted_ids $union)] of [$(sorted_ids $ALL_GROUPS)], guards consulted [$(sorted_ids $OWN_SEEN)], ran [$(sorted_ids $OWN_RAN)] of owned [$(sorted_ids $PART_GROUPS)]" $ok "owned-by-parts=[$(sorted_ids $union)] all=[$(sorted_ids $ALL_GROUPS)] consulted=[$(sorted_ids $OWN_SEEN)] ran=[$(sorted_ids $OWN_RAN)] owned=[$(sorted_ids $PART_GROUPS)]"

# 17q the kp slices (kp-helpers.sh SLICES): unit ids unique, the count pinned (a unit cannot be dropped or added silently), every unit this part owns
# ran at least one case, and this part ran exactly the units at its positions (0-based call order) mod KP_N.
KP_UNITS_PINNED=43
kq_dup="$(printf '%s\n' $KP_UNITS | sort | uniq -d | tr '\n' ' ')"; kq_n=$(printf '%s\n' $KP_UNITS | grep -c . || true)
kq_want=""; kq_i=0; for kq_u in $KP_UNITS; do case " $PART_GROUPS " in *" gkp$((kq_i % KP_N)) "*) kq_want="$kq_want $kq_u" ;; esac; kq_i=$((kq_i + 1)); done
if [[ -z "$kq_dup" && "$kq_n" -eq "$KP_UNITS_PINNED" && -z "$KP_EMPTY" && "$(sorted_ids $kq_want)" == "$(sorted_ids $KP_MINE)" ]]; then ok=0; else ok=1; fi
note "17q kp slices: $kq_n units (pinned $KP_UNITS_PINNED), ids unique, part '$PART' ran exactly its positions mod $KP_N, every owned unit ran a case" $ok "dup=[$kq_dup] units=$kq_n pinned=$KP_UNITS_PINNED empty=[$KP_EMPTY] want=[$(sorted_ids $kq_want)] ran=[$(sorted_ids $KP_MINE)]"

# darwin-only accounting: skipped cases are never counted as passed and never silent (for the groups this part ran; the partition above covers the rest)
want_all=""; for g in $OWN_RAN; do v="DO_DECL_$g"; want_all="$want_all ${!v:-}"; done
want="$(sorted_ids $want_all)"; seen="$(sorted_ids $DO_SEEN)"; skipped="$(sorted_ids $DO_SKIPPED)"
if [[ "$PLATFORM" == Darwin ]]; then wskip=""; else wskip="$want"; fi
if [[ "$seen" == "$want" && "$skipped" == "$wskip" ]]; then ok=0; else ok=1; fi
note "17 darwin-only accounting: declared [$want] seen [$seen] skipped [$skipped] (platform $PLATFORM expects skipped [$wskip])" $ok "declared=[$want] seen=[$seen] skipped=[$skipped] expected-skipped=[$wskip]"
cnf=""; [[ -s "$tmp/cnf" ]] && cnf="$(sort -u "$tmp/cnf" | tr '\n' ' ')"
if [[ -z "$cnf" ]]; then ok=0; else ok=1; fi
note "17c no case was lost to a command that was not found (bash 4+; vacuous on bash 3.2)" $ok "command(s) not found: $cnf"
nskip=$(printf '%s\n' $DO_SKIPPED | grep -c . || true)
if (( total == 0 )); then echo "selftest: FAIL -- no case ran; nothing checked is not a pass" >&2; exit 2; fi
echo "selftest: $pass/$total ok, $nskip skipped (darwin-only)"
[[ $pass -eq $total ]]
