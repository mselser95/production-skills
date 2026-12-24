#!/usr/bin/env bash
# gocache-hygiene-selftest.sh -- a suite that builds Go in a temp tree must not write the user's SHARED Go build cache (p225).
# provenance: candidate; ttl: 2027-06-15; pinning: true
#
# CAUSE (measured here, case A): without -trimpath a package's directory is part of its compile action ID. A suite that compiles a copy of a
# module in a NEW mktemp dir on every run therefore writes fresh cache entries each time that no later run can read; the shared cache
# (51 GB on 2026-12-15, Go trims only entries unused for 5 days) grows without bound. With -trimpath the second dir reuses the first's entries.
# FIX: the runners (scripts/run-suite.sh, evidence-record.sh suite_step) give each suite a PRIVATE GOCACHE (scripts/private-gocache.sh), removed
# at exit; B proves that helper, C the wiring, D the CHECK: a suite file that runs go in a temp dir but runs outside the runners'
# list without its own GOCACHE / -trimpath, or that points go at a shared cache / cleans it, is flagged.
# Usage: bash scripts/tests/gocache-hygiene-selftest.sh      Exit: 0 all cases behaved; 1 a case failed; 2 cannot run.
set -uo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
_td=${TMPDIR:-/tmp}; tmp="$(mktemp -d "${_td%/}/gocache-hygiene.XXXXXX")" || exit 2
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
CASES=0; FAILED=0
ok()  { CASES=$((CASES+1)); printf '  ok   %s\n' "$1"; }
bad() { CASES=$((CASES+1)); FAILED=$((FAILED+1)); printf '  FAIL %s\n' "$1"; }
chk() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

# ---- D: the scan. flag_suites LIST_FILE FILE... prints "<file>: <reason>" per flagged suite file; LIST_FILE = the suites the runners run.
code_lines() { grep -vE '^[[:space:]]*#' "$1"; }
# CMDPOS: a word in command position (line start, after ; & | ( $( then do, past VAR=value prefixes), so a go command quoted in a message, a
# fixture string or a python table is not read as a call.
CMDPOS='(^|[;&|]|\$\(|[[:space:]]\(|[[:space:]](then|do))[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
flag_suites() {
  local list=$1 f reason; shift
  for f in "$@"; do
    reason=""; code=$(code_lines "$f")   # a variable and here-strings, never a pipe into the quiet grep: it exits at the first match, the writer gets SIGPIPE and pipefail turns that race into a false "no match"
    if grep -qE "(${CMDPOS}(unset[[:space:]]+GOCACHE|env[[:space:]]+-u[[:space:]]+GOCACHE|go[[:space:]]+clean[[:space:]]+-(testcache|cache))|(^|[[:space:];])(export[[:space:]]+)?GOCACHE=(\"?\\\$HOME|\"?~|\"?\\\$\\{HOME\\}|[^ ]*/Library/Caches|[^ ]*/\\.cache/go-build))" <<<"$code"; then
      reason="points go at a shared cache, unsets GOCACHE or cleans a cache"
    elif grep -qE "${CMDPOS}go[[:space:]]+(build|test|vet|run|install)([[:space:]]|\$)" <<<"$code" \
         && grep -qE 'mktemp' <<<"$code" \
         && ! grep -qxF "$(basename "$f")" <(sed 's#.*/##' "$list") \
         && ! grep -qE '(^|[^A-Za-z0-9_])(export[[:space:]]+)?GOCACHE=|-trimpath' <<<"$code"; then
      reason="runs go in a temp dir outside the runners' suite list with neither its own GOCACHE nor -trimpath"
    fi
    [[ -z "$reason" ]] || printf '%s: %s\n' "$f" "$reason"
  done
}

# ---- A: the cause, measured. Same module in two temp dirs, one cold private cache.
if command -v go >/dev/null 2>&1; then
  mk() { mkdir -p "$1/dep"; printf 'module fx\n\ngo 1.21\n' >"$1/go.mod"; printf 'package dep\nfunc F() int { return 1 }\n' >"$1/dep/d.go"; printf 'package main\nimport "fx/dep"\nfunc main(){ _ = dep.F() }\n' >"$1/m.go"; }
  # compile/link OUTPUT objects (-d files); the tiny per-directory "go index" files are keyed by directory in both modes and are not the growth
  nfiles() { local f n=0; while IFS= read -r f; do [[ "$(head -c 8 "$f")" == "go index" ]] || n=$((n+1)); done < <(find "$1" -type f -name '*-d'); echo "$n"; }
  for tp in "" "-trimpath"; do
    gc="$tmp/gc$tp"; mkdir -p "$gc"
    mk "$tmp/a1$tp"; mk "$tmp/a2$tp"
    (cd "$tmp/a1$tp" && GOCACHE="$gc" CGO_ENABLED=0 GOFLAGS='' GOTOOLCHAIN=local GOPROXY=off go build $tp -o /dev/null . ) >/dev/null 2>&1 || { echo "gocache-hygiene: go build failed"; exit 2; }
    n1=$(nfiles "$gc")
    (cd "$tmp/a2$tp" && GOCACHE="$gc" CGO_ENABLED=0 GOFLAGS='' GOTOOLCHAIN=local GOPROXY=off go build $tp -o /dev/null . ) >/dev/null 2>&1 || { echo "gocache-hygiene: go build failed"; exit 2; }
    n2=$(nfiles "$gc")
    if [[ -z "$tp" ]]; then
      if (( n2 > n1 )); then ok "A cause: without -trimpath a second temp dir writes new cache objects ($n1 -> $n2)"; else bad "A cause: no growth without -trimpath ($n1 -> $n2)"; fi
    else
      chk "A cause: with -trimpath a second temp dir reuses the cache (0 new files)" "$n2" "$n1"
    fi
  done
else
  echo "gocache-hygiene: go is required"; exit 2
fi

# ---- B: the helper. A fake 'shared' cache must be untouched; the private one is made, used, removed.
shared="$tmp/shared"; mkdir -p "$shared"; echo keep >"$shared/sentinel"; before=$(find "$shared" | sort | shasum | cut -c1-40)
helper_run() { # helper_run ENV... -- prints "<private dir>|<during>|<after>|<dir exists after>"
  ( export TMPDIR="$tmp/tdir"; mkdir -p "$TMPDIR"; export GOCACHE="$shared"; "$@" bash -c '
      . "$1/scripts/private-gocache.sh"
      pgc_enter || exit 9
      during=$GOCACHE; d=$PGC_DIR
      mkdir -p "$GOCACHE/ab"; echo x >"$GOCACHE/ab/entry"; chmod 444 "$GOCACHE/ab/entry"; chmod 555 "$GOCACHE/ab"
      pgc_leave
      printf "%s|%s|%s|%s\n" "$d" "$during" "${GOCACHE-unset}" "$([[ -e "$d" ]] && echo yes || echo no)"' _ "$repo" 2>/dev/null )
}
out=$(helper_run env CI= PGC_KEEP=); IFS='|' read -r _ during after exists <<<"$out"
[[ "$during" == "$tmp/tdir/gocache."* && "$during" != "$shared" ]] && ok "B private: GOCACHE is a fresh dir under TMPDIR, not the shared one" || bad "B private: GOCACHE during = '$during'"
chk "B private: removed at exit even with read-only entries (go writes them 0444)" "$exists" "no"
chk "B private: the caller's GOCACHE is restored" "$after" "$shared"
chk "B private: the shared cache is byte-identical (never written, never deleted from)" "$(find "$shared" | sort | shasum | cut -c1-40)" "$before"
out=$(helper_run env CI=1 PGC_KEEP=); IFS='|' read -r _ during after exists <<<"$out"
chk "B ci: CI keeps the runner's own (throwaway) cache" "$during" "$shared"
out=$(helper_run env CI= PGC_KEEP=1); IFS='|' read -r _ during after exists <<<"$out"
chk "B keep: PGC_KEEP=1 keeps the caller's deliberate cache" "$during" "$shared"
[[ -f "$shared/sentinel" ]] && ok "B ci/keep: a kept cache is never removed (its sentinel survives pgc_leave)" || bad "B ci/keep: the kept cache lost its sentinel"

# ---- C: wiring. The runners enter the private cache before running the suite and leave after.
rs="$repo/scripts/run-suite.sh"
a=$(grep -n '^pgc_enter ||' "$rs" | head -1 | cut -d: -f1); b=$(grep -n '^bash "\$s"' "$rs" | head -1 | cut -d: -f1); c=$(grep -n '^pgc_leave$' "$rs" | head -1 | cut -d: -f1)
[[ -n "$a" && -n "$b" && -n "$c" && "$a" -lt "$b" && "$b" -lt "$c" ]] && ok "C run-suite.sh: pgc_enter < suite run < pgc_leave" || bad "C run-suite.sh: enter/run/leave order ($a $b $c)"
er="$repo/scripts/evidence-record.sh"
body=$(awk '/^suite_step\(\) \{/{f=1} f{print} f&&/^}/{exit}' "$er")
if grep -q 'pgc_enter' <<<"$body" && grep -q 'suite_step_run "\$t"' <<<"$body" && grep -q 'pgc_leave' <<<"$body"; then ok "C evidence-record.sh: suite_step wraps suite_step_run in the private cache"; else bad "C evidence-record.sh: suite_step does not wrap suite_step_run"; fi
n=$(grep -cE 'suite_step_run "' "$er" | tr -d ' '); chk "C evidence-record.sh: suite_step_run is called from suite_step only" "$n" "1"
if [[ -r "$repo/scripts/private-gocache.sh" ]] && grep -qF '\. "$_cs_d/private-gocache.sh"' "$er"; then ok "C evidence-record.sh sources private-gocache.sh, and the file exists"; else bad "C evidence-record.sh does not source private-gocache.sh, or the file is missing"; fi

# The suite may itself run inside a private-gocache runner (land-lock refresh): start the E cases without its GOTMPDIR/GOCACHE.
unset GOTMPDIR GOCACHE PGC_DIR 2>/dev/null
# ---- E: GOTMPDIR (p273). A go child killed before it can clean up leaves its go-build<N> WORK dir; it must land inside the private dir, which every
# exit path (normal, TERM, the runner's timeout) removes -- never in the real TMPDIR. A fake `go` makes the dir and blocks; no real build.
etmp() { # etmp HELPER MODE -> "<go-build* left in TMPDIR>|<gocache.* left in TMPDIR>|<ran>"; MODE = term | timeout | normal
  local helper=$1 mode=$2 w rt pid kids k
  w=$(mktemp -d "$tmp/e.XXXXXX"); rt="$w/tdir"; mkdir -p "$rt" "$w/bin"
  printf '#!/bin/bash\nmkdir "${GOTMPDIR:-$TMPDIR}/go-buildX" && : >"%s/started"\n[ "$1" = quick ] && exit 0\nexec sleep 30\n' "$w" >"$w/bin/go"; chmod +x "$w/bin/go"
  printf '#!/bin/bash\n. "%s"\npgc_enter || exit 9\ngo %s\nrc=$?\npgc_leave\nexit $rc\n' "$helper" "$([[ $mode == normal ]] && echo quick || echo block)" >"$w/runner.sh"
  # Event-based: the fake go writes "started"; we wait for it (and stop if the runner died), then send TERM ourselves -- through `timeout` in
  # timeout mode, so its signal forwarding is what is exercised -- and assert on what is left behind, never on timeout's rc or a clock.
  if [[ $mode == timeout ]]; then
    TMPDIR="$rt" PATH="$w/bin:$PATH" CI='' PGC_KEEP='' timeout 60 bash "$w/runner.sh" >/dev/null 2>&1 </dev/null &
  else
    TMPDIR="$rt" PATH="$w/bin:$PATH" CI='' PGC_KEEP='' bash "$w/runner.sh" >/dev/null 2>&1 </dev/null &
  fi
  pid=$!
  for _ in $(seq 100); do [[ -e "$w/started" ]] && break; kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if [[ $mode == term ]]; then
    kids=$(pgrep -P "$pid"); for k in $kids; do kill -TERM "$k" 2>/dev/null; done; kill -TERM "$pid" 2>/dev/null
  elif [[ $mode == timeout ]]; then
    kill -TERM "$pid" 2>/dev/null
  fi
  wait "$pid" 2>/dev/null
  # await: the runner's cleanup has removed go-build*/gocache.* (a leftover is the verdict, so wait up to 30s for it to go, never a fixed nap)
  for _ in $(seq 300); do [[ -z "$(find "$rt" -maxdepth 1 \( -name 'go-build*' -o -name 'gocache.*' \) 2>/dev/null)" ]] && break; sleep 0.1; done
  printf '%s|%s|%s\n' "$(find "$rt" -maxdepth 1 -name 'go-build*' | wc -l | tr -d ' ')" "$(find "$rt" -maxdepth 1 -name 'gocache.*' | wc -l | tr -d ' ')" "$([[ -e "$w/started" ]] && echo yes || echo no)"
}
realhelper="$repo/scripts/private-gocache.sh"
chk "E term: TERM-killed suite leaves no go-build* in TMPDIR and no private dir" "$(etmp "$realhelper" term)" "0|0|yes"
chk "E timeout: a suite stopped by timeout leaves no go-build* in TMPDIR and no private dir" "$(etmp "$realhelper" timeout)" "0|0|yes"
chk "E normal: a finished suite leaves nothing" "$(etmp "$realhelper" normal)" "0|0|yes"
gt=$( export TMPDIR="$tmp/tdir2"; mkdir -p "$TMPDIR"; env CI='' PGC_KEEP='' bash -c '. "$1"; pgc_enter; stat -c %a "$GOTMPDIR" 2>/dev/null || stat -f %Lp "$GOTMPDIR"; [[ "$GOTMPDIR" == "$PGC_DIR"/* ]] && echo inside; pgc_leave; echo "${GOTMPDIR-unset}"' _ "$realhelper" )
chk "E private: GOTMPDIR is 0700, inside the private dir, and unset again after pgc_leave" "$(tr '\n' ' ' <<<"$gt")" "700 inside unset "
# mutations of the helper: each must turn the matching case RED
mut() { sed "$1" "$realhelper" >"$tmp/mut-$2.sh"; }
# p693 guard: a helper mutant that does not parse, is identical to the real helper, or whose degraded outcome is not EXACTLY the expected one is a
# suite FAIL and never "caught" (a crashing mutant leaves nothing behind either, which is what the negative check alone would call RED).
# hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
_mg() { local n="$1" m="$2" want="$3" got="$4"; bash -n "$m" 2>/dev/null && ! cmp -s "$m" "$realhelper" && [[ "$got" == "$want" ]] && return 0; bad "E mutation $n: mutant does not parse, is unchanged, or its outcome is [$got] not [$want] (guard) - not counted as caught"; printf '%s: %s case(s), %s failed\n' gocache-hygiene-selftest "$CASES" "$FAILED"; exit 1; }
mut 's/^  export GOTMPDIR=.*$/  :/' notmp
mut 's/^  _pgc_chain EXIT; _pgc_chain INT; _pgc_chain TERM$/  :/' notrap
# The three mutants each wait out the await loop (a leftover is their verdict), ~36 s apiece: run them as background jobs with one output file
# each (distinct etmp work dirs), check every job's rc, and replay the verdicts below in the original order. No bound is shortened.
for j in notmp-term:notmp:term notrap-term:notrap:term notrap-timeout:notrap:timeout; do
  IFS=: read -r jn jm jmode <<<"$j"
  ( etmp "$tmp/mut-$jm.sh" "$jmode" >"$tmp/job-$jn.out" 2>&1; echo $? >"$tmp/job-$jn.rc" ) &
done
wait
for jn in notmp-term notrap-term notrap-timeout; do [[ "$(cat "$tmp/job-$jn.rc" 2>/dev/null)" == 0 ]] || bad "E mutation job $jn did not finish rc=0 ($(cat "$tmp/job-$jn.rc" 2>/dev/null))"; done
r=$(cat "$tmp/job-notmp-term.out"); [[ "$r" == 0\|* ]] && bad "E mutation: dropping the GOTMPDIR export is not caught ($r)" || ok "E mutation: without the GOTMPDIR export the orphan lands in TMPDIR (RED: $r)"
_mg notmp "$tmp/mut-notmp.sh" "1|0|yes" "$r"
[[ "$r" == 0\|* ]] || echo "MUTATION-RED: notmp"
r=$(cat "$tmp/job-notrap-term.out"); [[ "$r" == 0\|0\|* ]] && bad "E mutation: dropping the trap is not caught ($r)" || ok "E mutation: without the trap a killed runner leaves its private dir (RED: $r)"
_mg notrap-term "$tmp/mut-notrap.sh" "0|1|yes" "$r"
[[ "$r" == 0\|0\|* ]] || echo "MUTATION-RED: notrap-term"
r=$(cat "$tmp/job-notrap-timeout.out"); [[ "$r" == 0\|0\|* ]] && bad "E mutation: dropping the trap is not caught on timeout ($r)" || ok "E mutation: without the trap a timed-out runner leaves its private dir (RED: $r)"
_mg notrap-timeout "$tmp/mut-notrap.sh" "0|1|yes" "$r"
[[ "$r" == 0\|0\|* ]] || echo "MUTATION-RED: notrap-timeout"

# ---- D: the check, on fixtures (each must flag / pass as named) and on the real tree (must be clean).
fx="$tmp/fx"; mkdir -p "$fx"
printf 'x-selftest.sh\n' >"$fx/list"
w() { printf '%s\n' "$2" >"$fx/$1"; }
w new-selftest.sh      'd=$(mktemp -d); cd "$d" && go test ./...'
w x-selftest.sh        'd=$(mktemp -d); cd "$d" && go test ./...'
w own-selftest.sh      'd=$(mktemp -d); export GOCACHE="$d/gc"; cd "$d" && go test ./...'
w trim-selftest.sh     'd=$(mktemp -d); cd "$d" && go build -trimpath ./...'
w comment-selftest.sh  '# go test ./... under mktemp is only a comment'
w notemp-selftest.sh   'go vet ./...'
w unset-selftest.sh    'unset GOCACHE'
w clean-selftest.sh    'go clean -cache'
w home-selftest.sh     'GOCACHE=$HOME/Library/Caches/go-build go test ./...'
res=$(cd "$fx" && flag_suites "$fx/list" new-selftest.sh x-selftest.sh own-selftest.sh trim-selftest.sh comment-selftest.sh notemp-selftest.sh unset-selftest.sh clean-selftest.sh home-selftest.sh | cut -d: -f1 | tr '\n' ' ')
chk "D flags exactly the new go-in-temp suite outside the list, and the three shared-cache abusers" "$res" "new-selftest.sh unset-selftest.sh clean-selftest.sh home-selftest.sh "
list="$tmp/real-list"; (cd "$repo" && bash scripts/evidence-record.sh --list suites) >"$list" 2>/dev/null
[[ -s "$list" ]] || { bad "D cannot read the runners' suite list"; }
cd "$repo" || exit 2
files=$(git ls-files 'scripts/tests/*selftest*.sh' '_shared/probes/*selftest*.sh' 'prod-new/*selftest*.sh' 'benchmarks/eval/selftest.d/*.sh' | grep -v '^scripts/tests/gocache-hygiene-selftest.sh$')
# EXCUSED: suites that run go in a temp dir but are not run by this repo's runners, with the reason. A stale row (file gone or no longer flagged) FAILs.
EXCUSED="prod-new/template/scripts/tests/single-suite-run-selftest.sh"  # vendored into generated services and run by THEIR gates, outside these runners; its go test runs in a mktemp fixture. Follow-up: export GOCACHE under its \$work (a template edit: digest + golden)
# Pre-filter (one grep pass, not a fork-heavy scan of every file): flag_suites can only flag a file holding GOCACHE or `go clean` (rule 1), or both a
# go build|test|vet|run|install and a temp-dir call, mk[t]emp (rule 2); every other file is clean by construction, so it is not scanned.
pf1=$(xargs grep -lE 'GOCACHE|go[[:space:]]+clean' <<<"$files" 2>/dev/null)
pf2=$(xargs grep -lE 'go[[:space:]]+(build|test|vet|run|install)([[:space:]]|$)' <<<"$files" 2>/dev/null)
[[ -z "$pf2" ]] || pf2=$(xargs grep -l 'mk[t]emp' <<<"$pf2" 2>/dev/null)
files=$(printf '%s\n%s\n' "$pf1" "$pf2" | grep -v '^$' | sort -u)
# shellcheck disable=SC2086
real=$(flag_suites "$list" $files)
for x in $EXCUSED; do
  if grep -q "^$x:" <<<"$real"; then real=$(grep -v "^$x:" <<<"$real"); else bad "D EXCUSED row is stale: $x (list holds it: $(grep -cxF "$x" "$list"), flagged: $(tr "\n" " " <<<"$real" | cut -c1-200))"; fi
done
if [[ -z "$real" ]]; then ok "D the repo: no suite file runs go in a temp dir outside the runners without a private cache"; else bad "D the repo has flagged suites: $real"; fi

echo "gocache-hygiene-selftest: $CASES case(s), $FAILED failed"
[[ "$FAILED" -eq 0 ]] && echo "gocache-hygiene-selftest: ok -- $CASES case(s)"
exit $((FAILED > 0))
