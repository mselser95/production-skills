#!/usr/bin/env bash
# lint-parallel-selftest.sh -- proves scripts/lint-parallel.sh does what its header says.
#
# Hermetic: every case copies a small temp git repo under one temp root. Two kinds of case:
#   fake cases  -- a FAKE `shellcheck` first on PATH logs every file it is asked to lint
#                  and calls a file "dirty" when its content contains the word DIRTY (or
#                  its path matches $FAKE_DIRTY); it can also exit with a chosen code,
#                  kill itself, nap, hang or ignore TERM. They pin the mechanics.
#   real cases  -- named t_real_*: the REAL shellcheck on small fixtures (cross-file
#                  sourcing, the directory-relative source-path fixtures, rc options).
#                  Without shellcheck they are SKIPPED, the line says why and the final
#                  line counts skips apart from ok.
# Every subject run is guarded: a hang is a FAIL line, never a stuck selftest.
# One line per case, then "N ok, M failed, K skipped (R runs of the subject)".
# Exit 0 all ok, 1 any failure, 2 none ran.
#
# Usage: lint-parallel-selftest.sh [--mutations]
#   --mutations  apply ONE mutation at a time to a scratch COPY of the subject (the lines
#                carrying a `# MUT:<id>` marker) or of this selftest, run the cases that
#                guard it, and require RED. Prints RED/GREEN per mutation; exit 1 on any GREEN.
# Env:   LINT_PARALLEL_SUBJECT   script under test (default ../lint-parallel.sh)
#        LINT_SELFTEST_ONLY      space-separated case names (used by --mutations)
#        LINT_MUT_ONLY           space-separated mutation ids: run only those
#        LINT_SELFTEST_KILLLOG   file: every word refused as a signal target is appended to it (test mode)
#        LINT_SELFTEST_RUNS      set: append the number of subject runs to each case line
#        LINT_SELFTEST_FORCE_RCF set: the abbreviated-option probe reports "supported"
#                                (it can only make a case RUN; nothing in the environment skips one)
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
subject=${LINT_PARALLEL_SUBJECT:-$here/../lint-parallel.sh}
SELF="$here/${BASH_SOURCE[0]##*/}"
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset LINT_CACHE LINT_CACHE_DIR GATE_CACHE GATE_CACHE_DIR LINT_JOBS LINT_SEVERITY LINT_FILE_TIMEOUT SHELLCHECK_OPTS FAKE_DIRTY FAKE_RC FAKE_RC_ON FAKE_KILL FAKE_NAP FAKE_HANG FAKE_HANG_ON FAKE_IGNORE_TERM FAKE_EXIT_ON_TERM FAKE_SPAWN XDG_CONFIG_HOME
SD="SCRIPT""DIR" # the directory-relative source-path keyword, for the real fixtures

PERL=$(command -v perl) || { echo "prerequisite missing: perl (the selftest starts its helpers in their own process group with it)" >&2; exit 2; }
# A launcher that ignores SIGPIPE (a python subprocess, a CI runner) hands that to every child, and a write to a closed pipe is then an
# error the script shrugs off, not a death: the guard against piping a nested run into `head` could not see it. Start with the default.
[ -n "${LINT_SELFTEST_PIPE_DEFAULT:-}" ] || exec env LINT_SELFTEST_PIPE_DEFAULT=1 "$PERL" -e '$SIG{PIPE} = "DEFAULT"; exec @ARGV or die "exec: $!"' "$BASH" "$0" "$@"
T=$(mktemp -d "${TMPDIR:-/tmp}/lp.XXXXXX") || exit 2
BASH_BIN=$BASH
ORIG_PATH=$PATH
ORIG_TMPDIR=${TMPDIR:-}
REALSLEEP=$(command -v sleep)
KILLLOG=${LINT_SELFTEST_KILLLOG:-} # test mode: every word refused as a signal target is appended here
SELF_PGID=$(ps -o pgid= -p $$ 2> /dev/null | tr -d ' ')
# SIGNAL SAFETY. A kill aimed at 0, 1, a negative, a word that is not a pid, this shell or its OWN process group takes the
# caller's terminal down with it (a pid list read from a file or from pgrep is data, not trusted). Every pid read as data
# (pgrep output, a pids file) goes through safe_kill or group_kill; a `$!` of this shell is signalled directly.
note_refusal() { [ -z "${KILLLOG:-}" ] || printf 'refused [%s]\n' "$1" >> "$KILLLOG"; }
safe_kill() { # safe_kill <SIG> <pid>: signal one process, only if it is a plain pid that is not ours
  case $2 in '' | *[!0-9]*) note_refusal "$2"; return 1 ;; esac
  [ "$2" -gt 1 ] && [ "$2" != "$$" ] && [ "$2" != "$SELF_PGID" ] || { note_refusal "$2"; return 1; } # MUT:safekill
  kill -"$1" "$2" 2> /dev/null
}
group_kill() { # group_kill <SIG> <pid>: signal the process group led by <pid> ONLY if it verifiably is <pid>'s own and not ours; else the pid and its descendants
  local own k
  case $2 in '' | *[!0-9]*) return 1 ;; esac
  [ "$2" -gt 1 ] || return 1
  own=$(ps -o pgid= -p "$2" 2> /dev/null | tr -d ' ')
  if [ "$own" = "$2" ] && [ "$2" != "$SELF_PGID" ]; then # MUT:groupif
    kill -"$1" -- "-$own" 2> /dev/null
    return
  fi
  for k in $(pgrep -P "$2" 2> /dev/null); do group_kill "$1" "$k"; done
  safe_kill "$1" "$2"
}
spawn_group() { # spawn_group <cmd...>: exec cmd as the leader of a NEW process group (explicit setpgrp, not `set -m`)
  # a background job of a shell without job control starts with INT and QUIT ignored (inherited through exec), and a launcher under nohup hands HUP down ignored (bash cannot trap a signal it inherits ignored): undo all three
  exec "$PERL" -e '$SIG{INT} = $SIG{QUIT} = $SIG{HUP} = "DEFAULT"; setpgrp(0, 0) or die "setpgrp: $!"; exec @ARGV or die "exec: $!"' -- "$@"
}
# PROCESS HYGIENE. No pattern here matches a process that is not this run's: every helper carries $T in its
# command line (sleeps go through the wrapper $C/bin/sleep, which records its pid and runs as `$C/sl <n>`; the
# subject gets TMPDIR under $C, so its workers carry $C too; fakes are scripts under $C) or has its pid in
# $C/files.pids. $C/foreign.pids holds deliberate decoys, killed unconditionally.
alive() { # is pid $1 a running process? A finished helper nobody has reaped yet (a zombie: a container whose pid 1 is no init never reaps) is not
  kill -0 "$1" 2> /dev/null || return 1
  [ "$(ps -o stat= -p "$1" 2> /dev/null | cut -c1)" != Z ] || return 1 # MUT:zombie
  [ -z "${2:-}" ] || ! recycled "$1" "$2" # MUT:recycled
}
recycled() { # pid pidfile: did pid start more than 2 s after the file was last written? A helper records its own pid when it starts, so such a
  # process is a stranger that was handed the pid of a helper long gone (a busy host wraps pids within minutes), never a survivor of this run
  local et
  et=$(ps -o etime= -p "$1" 2> /dev/null | tr -d ' ') && [ -n "$et" ] || return 1
  "$PERL" -e 'my @t = reverse split /[-:]/, $ARGV[0]; my @m = (1, 60, 3600, 86400); my $e = 0; $e += $t[$_] * $m[$_] for 0 .. $#t; exit(((time - $e) > ((stat $ARGV[1])[9] + 2)) ? 0 : 1)' "$et" "$2"
}
leak_check() { # print the pids of this run that are alive: carrying $T, or recorded in a pid file; one settle, one re-check
  local p out="" f n=0
  while [ "$n" -lt 2 ]; do
    out=""
    for p in $(pgrep -f "$T"); do out="$out $p"; done
    for f in "$T"/*/files.pids "$T"/*/foreign.pids; do # MUT:leakpids
      [ -f "$f" ] || continue
      for p in $(cat "$f"); do alive "$p" "$f" && out="$out $p"; done
    done
    [ -n "$out" ] || break
    n=$((n + 1)); [ "$n" -ge 2 ] || sleep 0.3
  done
  printf '%s' "$out"
}
reap_word() { # one word of a pgrep answer: signal it only if it is a decimal pid whose command line still carries $T
  case $1 in '' | *[!0-9]*) note_refusal "$1"; return 1 ;; esac
  case $(ps -o args= -p "$1" 2> /dev/null) in *"$T"*) safe_kill KILL "$1" ;; esac
}
reap_all() { # KILL (never TERM: a helper may ignore it) everything of this run, then say what is still alive
  local p f
  for p in $(pgrep -f "$T"); do reap_word "$p"; done # MUT:reapkill
  for f in "$T"/*/files.pids; do
    [ -f "$f" ] || continue
    for p in $(cat "$f"); do
      case $(ps -o command= -p "$p" 2> /dev/null) in *"$T"*) safe_kill KILL "$p" ;; esac
    done
  done
  for f in "$T"/*/foreign.pids; do
    [ -f "$f" ] || continue
    for p in $(cat "$f"); do safe_kill KILL "$p"; done
  done
  [ -z "$(pgrep -f "$T")" ]
}
cleanup() { for p in ${SHARD_PIDS:-}; do safe_kill TERM "$p"; done; reap_all; case $T in */lp.*) rm -rf -- "$T" ;; esac; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
mkdir -p "$T/home"; export HOME="$T/home"
HARD=${LINT_SELFTEST_HARD:-40} # seconds: the guard that turns a hung subject into a FAIL line; a mutant run injects a short one, so "never signals" is detected in seconds

# ---- fixtures ---------------------------------------------------------------------
newcase() { # name -> C R FILES_LOG; a repo with a, b, dup(=a), "sp ace/c d"
  C="$T/k$(printf %s "$1" | cksum | cut -d" " -f1)"; R="$C/repo"; FILES_LOG="$C/files"
  mkdir -p "$C/bin"; : > "$FILES_LOG"
  export FILES_LOG
  cat > "$C/bin/shellcheck" <<'FAKE'
#!/bin/sh
[ "${1:-}" != --version ] || { echo "ShellCheck - fake ${FAKE_VER:-1}"; exit 0; }
[ -z "${FAKE_MARK:-}" ] || : > "$FAKE_MARK"
echo $$ >> "$FILES_LOG.pids"
printf '%s\n' "$*" >> "$FILES_LOG.argv"
for a in "$@"; do f=$a; done
sev=$3
printf '%s\n' "$f" >> "$FILES_LOG"
[ -z "${FAKE_IGNORE_TERM:-}" ] || trap '' TERM
[ -z "${FAKE_EXIT_ON_TERM:-}" ] || trap 'exit 0' TERM
if [ -n "${FAKE_SPAWN:-}" ]; then case $f in *b.sh*) trap '' TERM; sleep "$FAKE_SPAWN" & sleep "$FAKE_SPAWN" ;; esac; fi
[ -z "${FAKE_NAP:-}" ] || sleep "$FAKE_NAP"
if [ -n "${FAKE_HANG_ON:-}" ]; then case $f in *"$FAKE_HANG_ON"*) exec sleep "$FAKE_HANG" ;; esac; fi
if [ -n "${FAKE_KILL:-}" ]; then case $f in *"$FAKE_KILL"*) kill -9 $$ ;; esac; fi
if [ -n "${FAKE_RC:-}" ]; then case $f in *"${FAKE_RC_ON:-}"*) echo "fake tool failure"; exit "$FAKE_RC" ;; esac; fi
if [ -n "${FAKE_HOLD_ON:-}" ]; then case $f in *"$FAKE_HOLD_ON"*) echo go > "$FAKE_FIFO"; sleep 1 ;; esac; fi
dirty=0
while IFS= read -r l || [ -n "$l" ]; do case $l in *DIRTY*) dirty=1 ;; esac; done < "$f"
[ -z "${FAKE_DIRTY:-}" ] || case $f in *"$FAKE_DIRTY"*) dirty=1 ;; esac
if [ "$dirty" = 1 ]; then echo "In $f line 1: finding (severity $sev)"; exit 1; fi
exit 0
FAKE
  chmod +x "$C/bin/shellcheck"
  printf '#!/bin/bash\necho $$ >> "$FILES_LOG.pids"\nexec -a "${FILES_LOG%%/files}/sl" "%s" "$@"\n' "$REALSLEEP" > "$C/bin/sleep"
  chmod +x "$C/bin/sleep"; mkdir -p "$C/tmp"
  if [ ! -d "$T/tmpl" ]; then
    mkdir -p "$T/tmpl/sp ace"
    printf 'echo a\n' > "$T/tmpl/a.sh"; printf 'echo b\n' > "$T/tmpl/b.sh"; printf 'echo a\n' > "$T/tmpl/dup.sh"
    printf 'echo c\n' > "$T/tmpl/sp ace/c d.sh"; printf 'text\n' > "$T/tmpl/readme.txt"
    ( cd "$T/tmpl" && git init -q . && git add -A && git commit -qm init )
  fi
  rm -rf -- "$R"; cp -R "$T/tmpl" "$R"
  unset FAKE_DIRTY FAKE_RC FAKE_RC_ON FAKE_KILL FAKE_NAP FAKE_HANG FAKE_HANG_ON FAKE_IGNORE_TERM FAKE_EXIT_ON_TERM FAKE_SPAWN FAKE_VER LINT_JOBS LINT_SEVERITY LINT_FILE_TIMEOUT SHELLCHECK_OPTS LIM FAKE_MARK LINT_CACHE_DIR GATE_CACHE GATE_CACHE_DIR
  export LINT_JOBS=2 LINT_CACHE=off # every case but the cache ones remembers nothing: they switch it on themselves
}
fail() { FAILS="$FAILS $1;"; }
expect() { [ "$2" = "$3" ] || fail "$1: want [$2] got [$3]"; }
guarded() { # guarded <seconds> cmd... : run in $R, stdout/stderr to $C/out,$C/err, set RC; a hang past the guard is a FAIL
  local lim=$1 pid g; shift
  printf x >> "$T/runs"; rm -f "$C/hung"
  [ "${TMPDIR:-}" != "$ORIG_TMPDIR" ] || export TMPDIR="$C/tmp" # the subject's workers then carry $C in their command lines
  ( cd "$R" && spawn_group "$@" ) > "$C/out" 2> "$C/err" &
  pid=$!
  echo "$pid" >> "$FILES_LOG.pids"
  # the subject leads its own process group (explicit setpgrp, no `set -m`): TERM it first (the tool's handler kills its workers),
  # KILL the group after a grace, but only once `ps` confirms the group IS the child's own (group_kill falls back to the pid tree)
  ( trap 'kill $(jobs -p) 2>/dev/null; wait; exit 0' TERM; "$C/bin/sleep" "$lim" & wait $!; : > "$C/hung"; safe_kill TERM "$pid"; "$C/bin/sleep" 1 & wait $!; group_kill KILL "$pid" ) &  # MUT:guardkill
  g=$!; echo "$g" >> "$FILES_LOG.pids"
  wait "$pid"; RC=$?
  kill -TERM "$g" 2>/dev/null; wait "$g" 2>/dev/null
  [ ! -e "$C/hung" ] || fail "HUNG: killed by the ${lim}s guard"
}
lc() { guarded "${LIM:-$HARD}" env PATH="$C/bin:$ORIG_PATH" "$BASH_BIN" "$subject"; } # fake shellcheck first on PATH
lcr() { guarded "${LIM:-$HARD}" env PATH="$ORIG_PATH" "$BASH_BIN" "$subject"; }     # the REAL shellcheck
have_real() { command -v shellcheck >/dev/null || { SKIP="real shellcheck is not installed"; return 1; }; }
linted() { wc -l < "$FILES_LOG" | tr -d ' '; }
calls() { wc -l < "$FILES_LOG.argv" | tr -d ' '; }
sumline() { grep '^shellcheck:' "$C/out" | head -1; }
commit_all() { ( cd "$R" && git add -A && git commit -qm c ); }
sorted_log() { LC_ALL=C sort "$FILES_LOG" | tr '\n' ' '; }
rmfix() { rm "$R/a.sh" "$R/b.sh" "$R/dup.sh" "$R/sp ace/c d.sh"; }
physroot() { ( cd "$R" && pwd -P ); }
tmp_empty() { expect "$1" 0 "$(find "$2" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"; }
bgrun() { # start the subject in its own process group (so INT is deliverable) with env pairs; sets BGPID, BGG
  ( cd "$R" && spawn_group env TMPDIR="$C/tmp" "$@" PATH="$C/bin:$ORIG_PATH" "$BASH_BIN" "$subject" ) > "$C/out" 2> "$C/err" &
  BGPID=$!
  echo "$BGPID" >> "$FILES_LOG.pids"
  printf x >> "$T/runs"; rm -f "$C/hung"
  ( trap 'kill $(jobs -p) 2>/dev/null; wait; exit 0' TERM; "$C/bin/sleep" 25 & wait $!; : > "$C/hung"; safe_kill TERM "$BGPID"; "$C/bin/sleep" 1 & wait $!; group_kill KILL "$BGPID" ) &
  BGG=$!; echo "$BGG" >> "$FILES_LOG.pids"
}
bgend() { wait "$BGPID"; RC=$?; kill -TERM "$BGG" 2>/dev/null; wait "$BGG" 2>/dev/null; [ ! -e "$C/hung" ] || fail "HUNG: killed by the 25s guard"; }
wait_napping() { # <marker> <n>: bounded poll (20 s) until n fake shellcheck sleeps of this case (`$C/sl <marker>`) exist
  local i
  for i in $(seq 1 200); do
    [ "$(pgrep -f "$C/sl $1" | wc -l | tr -d ' ')" -lt "$2" ] || return 0
    "$REALSLEEP" 0.1
  done
  fail "fewer than $2 workers asleep after 20 s"
}
unrelated_sleep() { "$C/bin/sleep" 4423 & SIB=$!; echo "$SIB" >> "$FILES_LOG.pids"; }
end_unrelated() { kill -0 "$SIB" 2> /dev/null || fail "$1: an unrelated sibling sleep was killed"; kill -KILL "$SIB" 2> /dev/null; wait "$SIB" 2> /dev/null; }
LIBARR='#!/bin/bash\nARR=(1 2)\necho "${ARR[@]}"\n'
SRCSH='#!/bin/bash\n. ./lib.sh\necho "$ARR"\n'

# ---- fake cases: what is linted, and how ---------------------------------------------
t_cold_lints_each_real_file_once_and_remembers_nothing() {
  # a.sh and dup.sh are byte-identical REAL files: both are linted
  TMPDIR="$C/tmp" lc; expect rc 0 "$RC"
  expect lints 4 "$(linted)"
  expect summary "shellcheck: 4 real file(s) linted for 4 tracked path(s); 0 symlink(s) resolve to a file already linted; severity=warning" "$(sumline)"
  tmp_empty temp_dir_removed_on_exit "$C/tmp"
  : > "$FILES_LOG"; lc; expect second_run_lints_everything_again 4 "$(linted)"
}
t_identical_real_files_get_two_invocations() {
  # regression guard for four review rounds: no verdict is shared between different real files
  rm "$R/b.sh" "$R/sp ace/c d.sh"; commit_all
  lc; expect rc 0 "$RC"; expect lints 2 "$(linted)"; expect files "a.sh dup.sh " "$(sorted_log)"
  printf 'echo DIRTY\n' > "$R/a.sh"; printf 'echo DIRTY\n' > "$R/dup.sh"; lc; expect rc1 1 "$RC"
  grep -q '^In a.sh line 1' "$C/out" && grep -q '^In dup.sh line 1' "$C/out" || fail "both copies must report: $(cat "$C/out")"
}
t_findings_printed_under_the_real_path() {
  printf 'echo DIRTY\n' > "$R/b.sh"
  lc; expect rc1 1 "$RC"
  grep -q 'In b.sh line 1: finding' "$C/out" || fail "findings not printed"
  grep -q 'findings in 1 of 4 real file' "$C/err" || fail "no findings summary on stderr"
  grep -q 'also reachable' "$C/out" && fail "an also-reachable line without a link"
}
t_one_file_per_call_with_x() {
  lc; expect rc 0 "$RC"
  expect calls 4 "$(calls)"
  expect every_call_is_x_S_dashdash 0 "$(grep -vc -- '^-x -S warning -- ' "$FILES_LOG.argv")"
  grep -qx -- '-x -S warning -- sp ace/c d.sh' "$FILES_LOG.argv" || fail "spaced path not passed whole: $(cat "$FILES_LOG.argv")"
  : > "$FILES_LOG.argv"; LINT_SEVERITY=style lc; grep -q -- '-x -S style -- ' "$FILES_LOG.argv" || fail "severity not passed"
}
t_untracked_sh_is_not_linted() {
  printf 'echo DIRTY\n' > "$R/scratch.sh"; lc; expect rc 0 "$RC"
  expect lints 4 "$(linted)"
}
t_zero_tracked_sh_is_exit_2() {
  ( cd "$R" && git rm -q a.sh b.sh dup.sh "sp ace/c d.sh" && git commit -qm none )
  lc; expect rc 2 "$RC"
  grep -q 'ZERO shell scripts' "$C/err" || fail "no ZERO message"
}
t_shellcheck_missing_is_exit_2() {
  mkdir -p "$C/empty"
  guarded "$HARD" env PATH="$C/empty" "$BASH_BIN" "$subject"
  expect rc 2 "$RC"
  grep -q 'shellcheck missing' "$C/err" || fail "no missing message: $(cat "$C/err")"
}
t_exit_2_is_tool_error_and_beats_findings() {
  FAKE_DIRTY=a.sh FAKE_RC=2 FAKE_RC_ON=b.sh lc; expect rc 2 "$RC"
  grep -q "TOOL ERROR on b.sh: shellcheck exit '2' (not a finding): fake tool failure" "$C/err" || fail "the tool's first stderr line is not shown: $(cat "$C/err")"
  grep -q 'In a.sh line 1' "$C/out" || fail "the finding was lost behind the tool error"
  grep -q 'findings in' "$C/err" && fail "a tool error was reported as findings"
  FAKE_RC=1 FAKE_RC_ON=b.sh lc; expect exit_1_with_output_is_a_finding 1 "$RC"
  FAKE_KILL=b.sh lc; expect killed_rc 2 "$RC"
  grep -q 'TOOL ERROR on b.sh' "$C/err" || fail "a killed shellcheck is not a tool error"
}
t_output_is_identical_for_one_and_four_jobs() {
  local i; mkdir -p "$R/zz" "$R/mm"
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do printf 'echo %s %s\n' "$i" "$([ $((i % 3)) = 0 ] && echo DIRTY)" > "$R/f$i.sh"; done
  for i in 1 2 3 4; do printf 'echo DIRTY %s\n' "$i" > "$R/zz/z$i.sh"; printf 'echo DIRTY m%s\n' "$i" > "$R/mm/m$i.sh"; done
  commit_all
  LINT_JOBS=1 lc; cp "$C/out" "$C/out1"; expect rc1 1 "$RC"
  LINT_JOBS=4 lc; cmp -s "$C/out1" "$C/out" || fail "stdout differs between LINT_JOBS=1 and 4"
  [ "$(grep -c '^In ' "$C/out")" = 12 ] || fail "expected 12 findings, got $(grep -c '^In ' "$C/out")"
  grep '^In ' "$C/out" | cut -d' ' -f2 > "$C/order"
  LC_ALL=C sort "$C/order" | cmp -s - "$C/order" || fail "findings are not in path order: $(tr '\n' ' ' < "$C/order")"
  LINT_JOBS=0 lc; expect jobs_0 2 "$RC"; LINT_JOBS=abc lc; expect jobs_abc 2 "$RC"; LINT_JOBS=-1 lc; expect jobs_neg 2 "$RC"
  LINT_FILE_TIMEOUT=0 lc; expect timeout_0 2 "$RC"; LINT_FILE_TIMEOUT=abc lc; expect timeout_abc 2 "$RC"
}
t_odd_filenames() {
  printf 'echo bs\n' > "$R/back\\slash.sh"; printf 'echo dash\n' > "$R/-dash.sh"; commit_all
  lc; expect rc 0 "$RC"
  grep -qxF 'back\slash.sh' "$FILES_LOG" || fail "backslash path not linted whole: $(cat "$FILES_LOG")"
  grep -qxF -- '-dash.sh' "$FILES_LOG" || fail "dash path not linted whole"
  rm "$R/back\\slash.sh"; commit_all
  printf 'echo t\n' > "$R/tab"$'\t'"x.sh"; commit_all; lc; expect rc_tab 2 "$RC"
  rm "$R/tab"$'\t'"x.sh"; commit_all
  if printf 'echo n\n' > "$R/nl"$'\n'"x.sh" 2> /dev/null; then
    commit_all; lc; expect rc_newline 2 "$RC"
    grep -q 'newline or a tab' "$C/err" || fail "no refusal message for the newline path"
  else INFO="newline filename not creatable here; refusal not exercised"; fi
}
t_unreadable_file_is_exit_2() {
  rm "$R/b.sh"; lc; expect rc 2 "$RC"
  grep -q 'cannot read tracked file b.sh' "$C/err" || fail "no message naming the file: $(cat "$C/err")"
  expect nothing_linted 0 "$(linted)"
}

# ---- fake cases: symlinks (a tracked symlink IS its target) --------------------------------
t_symlink_to_tracked_script_is_one_invocation() {
  ln -s a.sh "$R/lnk.sh"; commit_all; printf 'echo DIRTY\n' > "$R/a.sh"
  lc; expect rc1 1 "$RC"
  expect lints 4 "$(linted)"; grep -qx 'lnk.sh' "$FILES_LOG" && fail "the link was linted as a script of its own"
  grep -q '^In a.sh line 1' "$C/out" || fail "finding not under the real path: $(cat "$C/out")"
  grep -q '^In lnk.sh' "$C/out" && fail "finding printed under the link"
  grep -qx 'also reachable as: lnk.sh' "$C/out" || fail "no also-reachable line: $(cat "$C/out")"
  expect summary "shellcheck: 4 real file(s) linted for 5 tracked path(s); 1 symlink(s) resolve to a file already linted; severity=warning" "$(sumline)"
}
t_nine_links_and_two_real_identical_files_are_two_invocations() {
  local i; rm "$R/b.sh" "$R/sp ace/c d.sh"
  for i in 1 2 3 4 5 6 7 8 9; do ln -s a.sh "$R/l$i.sh"; done; commit_all
  lc; expect rc 0 "$RC"; expect lints 2 "$(linted)"; expect files "a.sh dup.sh " "$(sorted_log)"
  expect summary "shellcheck: 2 real file(s) linted for 11 tracked path(s); 9 symlink(s) resolve to a file already linted; severity=warning" "$(sumline)"
}
t_symlink_chain() {
  ln -s a.sh "$R/l1.sh"; ln -s l1.sh "$R/l2.sh"; commit_all; printf 'echo DIRTY\n' > "$R/a.sh"
  lc; expect rc1 1 "$RC"; expect lints 4 "$(linted)"
  grep -qx 'also reachable as: l1.sh, l2.sh' "$C/out" || fail "chain not resolved to the file: $(cat "$C/out")"
}
t_relative_and_absolute_link_inside_the_repo() {
  mkdir "$R/sub"; ln -s ../a.sh "$R/sub/rel.sh"; ln -s "$(physroot)/b.sh" "$R/abs.sh"; commit_all
  printf 'echo DIRTY\n' > "$R/a.sh"; printf 'echo DIRTY\n' > "$R/b.sh"
  lc; expect rc1 1 "$RC"; expect lints 4 "$(linted)"
  grep -qx 'also reachable as: sub/rel.sh' "$C/out" || fail "relative link: $(cat "$C/out")"
  grep -qx 'also reachable as: abs.sh' "$C/out" || fail "absolute link: $(cat "$C/out")"
}
t_link_target_outside_the_repo_is_exit_2() {
  printf 'echo x\n' > "$C/outside.sh"; ln -s "$C/outside.sh" "$R/out.sh"; commit_all
  lc; expect rc_absolute 2 "$RC"
  grep -q '^lint: tracked link out.sh -> [^ ]* points outside the repository' "$C/err" || fail "link not named: $(cat "$C/err")"
  expect nothing_linted 0 "$(linted)"
  rm "$R/out.sh"; ln -s ../outside.sh "$R/out.sh"; commit_all; lc; expect rc_relative 2 "$RC"
}
t_dangling_link_is_exit_2() {
  ln -s nowhere.sh "$R/dang.sh"; commit_all
  lc; expect rc 2 "$RC"; grep -q '^lint: tracked link dang.sh: dangling (target ' "$C/err" || fail "not named as dangling: $(cat "$C/err")"
}
t_link_to_a_directory_is_exit_2() {
  mkdir "$R/adir"; printf 'x\n' > "$R/adir/f.txt"; ln -s adir "$R/dirlink.sh"; commit_all
  lc; expect rc 2 "$RC"; grep -q '^lint: tracked link dirlink.sh: target [^ ]* is a directory' "$C/err" || fail "not named as a directory link: $(cat "$C/err")"
}
t_link_to_an_untracked_in_repo_file_is_linted_with_a_note() {
  printf 'echo u\n' > "$R/untracked-target.txt"; ln -s untracked-target.txt "$R/u.sh"
  ( cd "$R" && git add u.sh && git commit -qm link )
  lc; expect rc 0 "$RC"
  grep -qx 'note: u.sh -> untracked-target.txt (target is not tracked)' "$C/err" || fail "no note: $(cat "$C/err")"
  expect summary "shellcheck: 5 real file(s) linted for 5 tracked path(s); 0 symlink(s) resolve to a file already linted; 1 symlink(s) lead to an untracked file, linted only through the link; severity=warning" "$(sumline)"
  grep -qx 'untracked-target.txt' "$FILES_LOG" || fail "the target was not linted: $(cat "$FILES_LOG")"
  grep -qx 'u.sh' "$FILES_LOG" && fail "the link itself was linted"
}
t_link_named_sh_whose_target_is_not() {
  printf 'echo DIRTY\n' > "$R/tool.bash"; ln -s tool.bash "$R/t.sh"; commit_all
  lc; expect rc1 1 "$RC"
  grep -qx 'tool.bash' "$FILES_LOG" || fail "the target was not linted: $(cat "$FILES_LOG")"
  grep -q '^In tool.bash' "$C/out" && grep -qx 'also reachable as: t.sh' "$C/out" || fail "no finding under the target: $(cat "$C/out")"
  grep -q '^note:' "$C/err" && fail "a tracked target got an untracked note"
}
t_links_in_any_creation_order_give_the_same_output() {
  printf 'echo DIRTY\n' > "$R/a.sh"
  ln -s a.sh "$R/lb.sh"; ln -s a.sh "$R/la.sh"; commit_all
  lc; cp "$C/out" "$C/out1"
  ( cd "$R" && git rm -q lb.sh la.sh && git commit -qm rm ); ln -s a.sh "$R/la.sh"; ln -s a.sh "$R/lb.sh"; commit_all
  lc; cmp -s "$C/out1" "$C/out" || fail "output depends on the order the links were made"
  grep -qx 'also reachable as: la.sh, lb.sh' "$C/out" || fail "links not listed in byte order: $(cat "$C/out")"
}

t_link_target_with_newline_or_tab_is_exit_2() {
  # readlink adds ONE newline: a name that ends in a newline, holds one, or holds a tab must not be cut or split
  local nl=$'\n' tab=$'\t' name v
  printf 'echo DIRTY\n' > "$R/x.sh$nl"; printf 'echo a\n' > "$R/a${nl}b"; printf 'echo t\n' > "$R/t${tab}x"; commit_all
  for v in "x.sh$nl" "a${nl}b" "t${tab}x"; do
    ln -s "$v" "$R/l.sh"; ( cd "$R" && git add l.sh && git commit -qm l ); name=$(printf %s "$v" | tr '\n\t' 'NT')
    lc; expect "rc_$name" 2 "$RC"
    grep -q '^lint: tracked link l.sh: a path on its way contains a newline or a tab' "$C/err" || fail "$name: link not refused by name: $(head -2 "$C/err")"
    ( cd "$R" && git rm -qf l.sh && git commit -qm r )
  done
}
t_hang_guard_kills_the_whole_group() {
  # the guard TERMs the subject, then KILLs its process group: a TERM-ignoring child must not be left behind
  printf '#!/bin/bash\ntrap "" TERM\n"%s/bin/sleep" 6123 &\nwait\n' "$C" > "$C/hang.sh"
  guarded 1 "$BASH_BIN" "$C/hang.sh"
  case $FAILS in *HUNG*) FAILS="" ;; *) fail "the guard did not fire" ;; esac
  sleep 0.3
  if pgrep -f "$C/sl 6123" > /dev/null; then fail "the guard left an orphan behind"; fi # MUT:hangpat
}
t_signal_helpers_never_reach_the_callers_group() {
  # The helpers run in a child of their own SESSION, with a sentinel in that session's group standing for the caller:
  # nothing that is not a plain foreign pid, and no group that is not the target's own, may be signalled.
  local out="$C/sg.out" i
  { declare -f note_refusal safe_kill group_kill; cat << 'EOS'
SELF_PGID=$$
"$1" 30 & sent=$!
( "$1" 31 ) & kid=$!
sleep 0.3
for w in 0 1 -5 "" "ok," "$$" "$SELF_PGID"; do safe_kill KILL "$w"; done
group_kill KILL 0; group_kill KILL 1; group_kill KILL "-$$"
group_kill KILL "$kid" # a pid that does NOT lead its own group: its group is ours and must survive
wait "$kid" 2> /dev/null; echo "kid-rc=$?"
sleep 0.3
if kill -0 "$sent" 2> /dev/null; then echo sentinel-alive; fi
kill "$sent" 2> /dev/null; wait "$sent" 2> /dev/null
echo done
EOS
  } > "$C/sg.sh"
  "$PERL" -MPOSIX -e 'POSIX::setsid() or die; alarm 20; exec @ARGV' -- "$BASH_BIN" "$C/sg.sh" "$C/bin/sleep" < /dev/null > "$out" 2>&1
  for i in sentinel-alive kid-rc=137 "done"; do grep -qx "$i" "$out" || fail "helper run lacks [$i]: $(tr '\n' ' ' < "$out" | cut -c1-120)"; done
}
t_hang_guard_ignores_foreign_processes() {
  # a decoy TERM-immune `sleep 6123` that this run did not start: the hang case must neither match nor kill it
  local dp line
  bash -c 'trap "" TERM; exec sleep 6123' & dp=$!
  echo "$dp" >> "$C/foreign.pids"; sleep 0.2
  line=$(nested hang_guard_kills_the_whole_group)
  case $line in ok*) ;; *) fail "the hang case does not pass beside a foreign decoy: $line" ;; esac
  kill -0 "$dp" 2> /dev/null || fail "the hang case killed a process it did not own"
  kill -KILL "$dp" 2> /dev/null; wait "$dp" 2> /dev/null
}
t_reap_kills_term_immune_helpers() {
  local p
  # carries $T in its command line but is in no pid file: only the pgrep half of reap_all can find it
  bash -c 'trap "" TERM; exec -a "$1/imm" "$2" 6127' x "$C" "$REALSLEEP" & p=$!
  sleep 0.3
  reap_all
  if kill -0 "$p" 2> /dev/null; then fail "a TERM-immune helper survived reap_all"; kill -KILL "$p"; fi
  wait "$p" 2> /dev/null
}
t_leak_check_sees_a_helper_without_the_root_in_its_command_line() {
  local p out
  sleep 6128 & p=$!
  echo "$p" >> "$FILES_LOG.pids"
  out=$(leak_check)
  case " $out " in *" $p "*) ;; *) fail "leak_check missed pid $p: [$out]" ;; esac
  kill -KILL "$p" 2> /dev/null; wait "$p" 2> /dev/null
}
t_a_finished_unreaped_helper_is_not_a_leak() {
  # a recorded helper that has exited but whose parent has not reaped it (a zombie) is not a process of this run that is
  # alive: in a container whose pid 1 is no init it stays a zombie for good, and every later case would FAIL on it
  local p zp="" i st
  bash -c '"$1/bin/sleep" 0.2 & exec "$2" 30' x "$C" "$REALSLEEP" & p=$!
  for i in $(seq 1 100); do # bounded poll (10 s) on the observable condition: the recorded pid is a zombie
    zp=$(tail -1 "$FILES_LOG.pids" 2> /dev/null); st=$(ps -o stat= -p "${zp:-0}" 2> /dev/null | cut -c1)
    [ "$st" != Z ] || break
    "$REALSLEEP" 0.1
  done
  [ "$st" = Z ] || fail "the probe made no zombie (state [$st])"
  case " $(leak_check) " in *" $zp "*) fail "a zombie was reported as alive: $zp" ;; esac
  kill -KILL "$p" 2> /dev/null; wait "$p" 2> /dev/null
}
t_a_recycled_pid_in_a_pid_file_is_not_a_leak() {
  # the pid file names a pid that now belongs to a stranger started AFTER the file's last write: not a process of this run
  local p
  "$REALSLEEP" 30 & p=$!
  echo "$p" >> "$C/files.pids"; touch -t 202001010000 "$C/files.pids"
  case " $(leak_check) " in *" $p "*) fail "a stranger holding a recycled pid was reported as a leak: $p" ;; esac
  kill -KILL "$p" 2> /dev/null; wait "$p" 2> /dev/null
}
t_timeout_kills_the_whole_group_of_the_shellcheck() {
  # a fake shellcheck that spawns a child and ignores TERM: after the timeout nothing of this case survives
  local t0=$SECONDS
  FAKE_SPAWN=6129 LINT_FILE_TIMEOUT=1 lc; expect rc 2 "$RC"
  # hang bound (the child sleeps 6129 s, the HARD guard is 40 s): 30 s leaves a loaded 2-CPU machine ample room
  [ $((SECONDS - t0)) -lt 30 ] || fail "took $((SECONDS - t0)) s"
  grep -q 'timeout: b.sh' "$C/err" || fail "no timeout line: $(head -3 "$C/err")"
  grep -q 'TOOL ERROR' "$C/err" && fail "surfaced as a tool error"
  sleep 0.3; pgrep -f "$C/sl 6129" > /dev/null && fail "a child of the timed-out shellcheck survived"
}
t_link_loop_is_exit_2_promptly() {
  ln -s loop2.sh "$R/loop1.sh"; ln -s loop1.sh "$R/loop2.sh"; commit_all
  LIM=$((HARD * 3 / 4)) lc; expect rc 2 "$RC" # hang bound: a loop that is not capped never returns, a loaded machine only returns late
  grep -q '^lint: tracked link loop[12].sh: too many levels of symbolic links' "$C/err" || fail "no loop message: $(head -2 "$C/err")"
}
t_links_resolve_physically_not_logically() {
  # d -> sub/realdir, so `d/..` is sub; a logical reading would say the root
  mkdir -p "$R/sub/realdir"; printf 'echo y\n' > "$R/sub/y.txt"; printf 'echo decoy\n' > "$R/y.txt"
  ln -s sub/realdir "$R/d"; ln -s d/../y.txt "$R/l.sh"; commit_all
  lc; expect rc 0 "$RC"
  grep -qx 'sub/y.txt' "$FILES_LOG" && ! grep -qx 'y.txt' "$FILES_LOG" || fail "linted [$(sorted_log)] instead of sub/y.txt"
}

# ---- fake cases: process control ----------------------------------------------------------
t_term_removes_the_temp_dir() {
  # TERM removes the temp dir (SIGKILL cannot be handled and is not tested)
  mkfifo "$C/fifo"
  bgrun TMPDIR="$C/tmp" FAKE_FIFO="$C/fifo" FAKE_HOLD_ON=b.sh
  read -r _ < "$C/fifo"; kill -TERM "$BGPID"; bgend
  expect rc_143 143 "$RC"; tmp_empty temp_dir_removed "$C/tmp"
}
t_signal_between_fork_and_assignment_leaves_no_shellcheck() {
  # the worker is signalled in the window after it forked the shellcheck and before it knows its pid ($sc is
  # still empty). Test-only seam LINT_PARALLEL_TEST_TERM_AFTER_FORK makes the worker TERM itself there, so the
  # window is hit every time. The fake shellcheck sleeps 30 s: it must not survive the run.
  # CI runs this under make: the seam refuses when MAKELEVEL is set, so the case must not inherit it.
  local nap=30.0733
  unset MAKELEVEL MAKEFLAGS
  FAKE_MARK="$C/mark" FAKE_NAP=$nap LINT_JOBS=1 LINT_PARALLEL_TEST_TERM_AFTER_FORK="$C/mark" lc; expect rc 2 "$RC"
  [ -e "$C/mark" ] || fail "the seam never forked"
  # the run has already exited; a killed child leaves the process table a moment later (longer under load), so wait
  # for that observable, bounded (20 s): a shellcheck still present when the bound ends is the leak under test
  local n=0
  while pgrep -f "$C/sl $nap" > /dev/null && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
  pgrep -f "$C/sl $nap" > /dev/null && fail "the shellcheck forked just before the signal survived"
  return 0
}
t_seam_is_refused_under_make() {
  MAKELEVEL=1 LINT_PARALLEL_TEST_TERM_AFTER_FORK="$C/mark" lc; expect rc 2 "$RC"
  grep -q 'LINT_PARALLEL_TEST_TERM_AFTER_FORK is test-only' "$C/err" || fail "no refusal message"
  [ ! -e "$FILES_LOG.argv" ] || [ ! -s "$FILES_LOG.argv" ] || fail "a shellcheck ran despite the refusal"
}
t_signals_kill_the_group_fast() {
  # 20 files at ~30 s each (150 s of work at 4 jobs): TERM, INT and HUP end the run with the exit code of the
  # signal well before the work would have, leave no fake shellcheck behind (the absence of the marker
  # process after one bounded settle sleep), keep an unrelated sibling sleep alive, remove the temp dir.
  # The signal is sent once the 4 workers are asleep (bounded poll), never after a fixed delay; the time bound
  # (12 s) is a hang bound far below the work (150 s) and below the 25 s guard of bgrun, not a speed claim.
  local i sig code t0 nap=30.0731
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do printf 'echo %s\n' "$i" > "$R/g$i.sh"; done; commit_all
  for sig in TERM:143 INT:130 HUP:129; do
    code=${sig#*:}; sig=${sig%:*}; mkdir "$C/tmp.$sig"
    unrelated_sleep
    bgrun TMPDIR="$C/tmp.$sig" FAKE_NAP=$nap LINT_JOBS=4
    wait_napping "$nap" 4; t0=$SECONDS; kill -"$sig" "$BGPID"; bgend
    expect "rc_$sig" "$code" "$RC"
    [ $((SECONDS - t0)) -lt 12 ] || fail "$sig: took $((SECONDS - t0)) s to exit"
    sleep 0.3
    pgrep -f "$C/sl $nap" > /dev/null && fail "$sig: a fake shellcheck survived"
    end_unrelated "$sig"; tmp_empty "temp_dir_removed_$sig" "$C/tmp.$sig"
  done
}
t_term_ignoring_shellcheck_is_killed_after_the_grace() {
  # a shellcheck that ignores TERM must not outlive the run: KILL after the grace
  # 8 files at ~30 s (60 s of work at 4 jobs); signalled once 4 workers are asleep; 12 s is a hang bound, below the work
  local i t0 nap=30.0733
  for i in 1 2 3 4 5 6 7 8; do printf 'echo %s\n' "$i" > "$R/g$i.sh"; done; commit_all
  bgrun FAKE_NAP=$nap FAKE_IGNORE_TERM=1 LINT_JOBS=4
  wait_napping "$nap" 4; t0=$SECONDS; kill -TERM "$BGPID"; bgend
  expect rc_143 143 "$RC"
  [ $((SECONDS - t0)) -lt 12 ] || fail "took $((SECONDS - t0)) s to exit"
  sleep 0.3
  pgrep -f "$C/sl $nap" > /dev/null && fail "a TERM-ignoring fake shellcheck survived the run (orphan)"
}
t_file_timeout_is_a_tool_error() {
  local t0=$SECONDS
  FAKE_HANG_ON=b.sh FAKE_HANG=3171 LINT_FILE_TIMEOUT=1 lc; expect rc 2 "$RC"
  [ $((SECONDS - t0)) -lt 30 ] || fail "took $((SECONDS - t0)) s for a 1 s timeout" # hang bound (the hang is 3171 s; HARD is 40 s)
  grep -q 'timeout: b.sh' "$C/err" || fail "message does not name the file: $(cat "$C/err")"
  grep -q 'TOOL ERROR' "$C/err" && fail "the timeout surfaced as a tool error: $(cat "$C/err")"
  grep -q 'findings in' "$C/err" && fail "a timeout was reported as findings"
  sleep 0.3; pgrep -f "$C/sl 3171" > /dev/null && fail "the hung shellcheck survived"
}
t_watchdog_kills_a_term_ignoring_file() {
  local t0=$SECONDS
  # hang bound: the file sleeps 60 s and ignores TERM, only the watchdog's KILL ends it; 30 s is below the sleep and
  # below the 40 s HARD guard, and a loaded machine has 29 s of room for a 1 s timeout plus a 1 s grace
  FAKE_HANG_ON=b.sh FAKE_HANG=60.0517 FAKE_IGNORE_TERM=1 LINT_FILE_TIMEOUT=1 lc; expect rc 2 "$RC"
  [ $((SECONDS - t0)) -lt 30 ] || fail "the file was not killed after the grace: $((SECONDS - t0)) s"
  grep -q 'timeout: b.sh' "$C/err" || fail "no timeout line: $(cat "$C/err")"
  sleep 0.3; pgrep -f "$C/sl 60.0517" > /dev/null && fail "a TERM-ignoring shellcheck survived its watchdog"
}
t_watchdog_outcome_is_deterministic_at_the_boundary() {
  # 8 runs at once, each file napping ~ the timeout: only `clean` or `timeout`, never exit 137, never a lost file.
  # Root cause of the old load flake: 20 runs x 4 jobs exhausted the container pid limit (`fork: Resource temporarily
  # unavailable`, a tool error that is the machine's); 8 runs stay far below it. The 120 s guard is ONLY a hang bound for
  # a ~2 s run: a run it kills (no r.$i) is a FAIL, never counted as an outcome.
  local i pids="" g bad=0 to=0 clean=0 guarded_n=0 ids="1 2 3 4 5 6 7 8" n=8
  for i in $ids; do
    ( cd "$R" && TMPDIR="$C/tmp" FAKE_NAP=1 LINT_FILE_TIMEOUT=1 LINT_JOBS=4 PATH="$C/bin:$ORIG_PATH" "$BASH_BIN" "$subject" > "$C/o.$i" 2> "$C/e.$i"; echo $? > "$C/r.$i" ) &
    pids="$pids $!"; printf x >> "$T/runs"
  done
  # shellcheck disable=SC2086
  ( trap 'kill $(jobs -p) 2>/dev/null; wait; exit 0' TERM; "$C/bin/sleep" 120 & wait $!; kill -KILL $pids 2>/dev/null ) &
  g=$!
  # shellcheck disable=SC2086
  wait $pids
  kill -TERM "$g" 2>/dev/null; wait "$g" 2>/dev/null
  for i in $ids; do
    case $(cat "$C/r.$i" 2> /dev/null) in
      0) clean=$((clean + 1)); grep -q 'timeout' "$C/e.$i" && bad=$((bad + 1)) ;;
      2) to=$((to + 1)); grep -q 'timeout: ' "$C/e.$i" || bad=$((bad + 1)); grep -q 'TOOL ERROR' "$C/e.$i" && bad=$((bad + 1)) ;;
      '') guarded_n=$((guarded_n + 1)) ;;
      *) bad=$((bad + 1)) ;;
    esac
  done
  expect bad_outcomes 0 "$bad"
  expect accounted_for "$n" $((clean + to + guarded_n))
  expect guarded 0 "$guarded_n" # a run the 120 s hang bound had to kill is a hang
  sleep 1.1 # the napping fakes the watchdog TERMed finish their own `sleep 1`
}
t_watchdog_claims_before_it_signals_and_is_reaped_without_term() {
  # the two competing paths, in the order that used to be able to lose, with no timing involved:
  # (1) a shellcheck that EXITS 0 THE MOMENT IT IS SIGNALLED: the watchdog must already own the verdict
  #     (claim before signal), so the file is `timeout`, never a clean pass over a killed run;
  # (2) a caller that IGNORES TERM and a file that finishes first: the watchdog and its sleep are reaped
  #     with KILL, so the run returns at once and nothing is left (no wait for the watchdog's own sleep)
  local tm=$((10000 + $$ % 50000)) t0=$SECONDS
  FAKE_NAP=30.0611 FAKE_EXIT_ON_TERM=1 LINT_FILE_TIMEOUT=1 LIM=$((HARD * 5 / 8)) lc; expect killed_run_rc 2 "$RC"
  grep -q 'timeout: ' "$C/err" || fail "no timeout line: $(cat "$C/err")"
  grep -q 'TOOL ERROR' "$C/err" && fail "the timeout surfaced as a tool error: $(cat "$C/err")"
  # hang bound: the nap is 30 s; a run that waited for it is stopped first by the 25 s guard above (HUNG), so this line is a second check
  [ $((SECONDS - t0)) -lt 25 ] || fail "took $((SECONDS - t0)) s for a 1 s timeout"
  # hang bound: the watchdog sleep is $tm s (10000+); a run that waits for it hits the 30 s guard
  guarded $((HARD * 3 / 4)) env PATH="$C/bin:$ORIG_PATH" LINT_FILE_TIMEOUT=$tm "$BASH_BIN" -c 'trap "" TERM; exec "$1" "$2"' x "$BASH_BIN" "$subject"
  expect term_ignored_rc 0 "$RC"
  if pgrep -f "$C/sl $tm" > /dev/null; then fail "a watchdog sleep outlived the run: $(pgrep -fl "$C/sl $tm" | cut -c1-90 | tr '\n' '|')"; fi
}
t_no_watchdog_sleep_is_left_after_a_normal_run() {
  local tm=$((10000 + $$ % 50000)) # a marker no other process of this machine sleeps for
  LIM=$((HARD * 3 / 4)) LINT_FILE_TIMEOUT=$tm lc; expect rc 0 "$RC" # hang bound: an unreaped watchdog sleeps $tm s (10000+)
  sleep 0.3
  if pgrep -f "$C/sl $tm" > /dev/null; then fail "a watchdog sleep outlived the run: $(pgrep -fl "$C/sl $tm" | cut -c1-90 | tr '\n' '|')"; fi
}

# ---- real shellcheck ---------------------------------------------------------------
t_real_lib_change_flips_verdict() {
  # a.sh uses an array that lib.sh defines: followed with -x, SC2128 fires in a.sh; a change of
  # only lib.sh flips the verdict on the next run (nothing is remembered)
  have_real || return 0
  rmfix; printf '%b' "$SRCSH" > "$R/a.sh"; printf '%b' "$LIBARR" > "$R/lib.sh"; commit_all
  lcr; expect rc_array 1 "$RC"; grep -q 'SC2128' "$C/out" || fail "SC2128 not reported: $(head -5 "$C/out")"
  ( cd "$R" && shellcheck -S warning a.sh lib.sh > /dev/null 2>&1 ); expect old_recipe_rc 1 "$?"
  printf '#!/bin/bash\nARR=1\necho "$ARR"\n' > "$R/lib.sh"
  lcr; expect rc_scalar 0 "$RC"; expect summary "shellcheck: 2 real file(s) linted for 2 tracked path(s); 0 symlink(s) resolve to a file already linted; severity=warning" "$(sumline)"
  printf '%b' "$LIBARR" > "$R/lib.sh"
  lcr; expect rc_array_again 1 "$RC"
}
# ---- the content-addressed cache ---------------------------------------------------------
cache_on() { export LINT_CACHE=${1:-on} LINT_CACHE_DIR="$C/cache"; }
cache_entry() { find "$C/cache" -type f -name "*-$1" 2> /dev/null | head -1; } # entry of the file whose path was made safe as $1
reset_log() { : > "$FILES_LOG"; }
t_cache_warm_run_runs_no_shellcheck_and_replays_the_verdict() {
  cache_on; printf 'echo DIRTY\n' > "$R/b.sh"; commit_all
  TMPDIR="$C/tmp" lc; expect rc_cold 1 "$RC"; expect cold_linted 4 "$(linted)"; cp "$C/out" "$C/out.cold"; cp "$C/err" "$C/err.cold"
  reset_log; TMPDIR="$C/tmp" lc; expect rc_warm 1 "$RC"; expect warm_linted 0 "$(linted)"
  cmp -s "$C/out" "$C/out.cold" || fail "warm stdout differs from cold: $(diff "$C/out.cold" "$C/out" | head -3)"
  grep -q 'cache on: 4 hit(s), 0 run' "$C/err" || fail "no hit line: $(cat "$C/err")"
  [ -n "$(cache_entry b.sh)" ] || fail "no entry stored for b.sh"
}
t_cache_a_changed_file_is_a_miss_whatever_the_cache_holds() {
  cache_on
  TMPDIR="$C/tmp" lc; expect rc_cold 0 "$RC"
  printf 'echo DIRTY\n' > "$R/a.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rc_after_edit 1 "$RC"; expect only_a_rerun "a.sh" "$(tr '\n' ' ' < "$FILES_LOG" | sed 's/ *$//')"
  grep -q 'a.sh' "$C/out" || fail "the finding of the edited file is missing: $(cat "$C/out")"
  printf 'echo clean again\n' > "$R/a.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rc_fixed 0 "$RC"
}
t_cache_key_parts_each_force_a_rerun() {
  cache_on
  TMPDIR="$C/tmp" lc; expect rc_cold 0 "$RC"
  reset_log; LINT_SEVERITY=error TMPDIR="$C/tmp" lc; expect linted_after_severity 4 "$(linted)"
  reset_log; SHELLCHECK_OPTS=-e2086 TMPDIR="$C/tmp" lc; expect linted_after_opts 4 "$(linted)"
  printf 'disable=SC2086\n' > "$R/.shellcheckrc"; reset_log; TMPDIR="$C/tmp" lc; expect linted_after_rc 4 "$(linted)"
  reset_log; FAKE_VER=2 TMPDIR="$C/tmp" lc; expect linted_after_version 4 "$(linted)"
  reset_log; TMPDIR="$C/tmp" FAKE_VER=2 lc; expect linted_same_inputs_again 0 "$(linted)"
}
t_cache_a_damaged_entry_is_a_miss() {
  cache_on; printf 'echo DIRTY\n' > "$R/b.sh"; printf 'echo DIRTY\n' > "$R/dup.sh"; commit_all
  TMPDIR="$C/tmp" lc; expect rc_cold 1 "$RC"; cp "$C/out" "$C/out.cold"
  eb=$(cache_entry b.sh); ea=$(cache_entry a.sh); ec=$(cache_entry sp_ace_c_d.sh); ed=$(cache_entry dup.sh)
  [ -n "$eb" ] && [ -n "$ea" ] && [ -n "$ec" ] || { fail "entries missing: [$eb] [$ea] [$ec]"; return; }
  head -c "$(( $(wc -c < "$eb") - 5 ))" "$eb" > "$eb.t" && mv "$eb.t" "$eb"   # truncated output: the size no longer matches
  sed 's/^rc 0$/rc 7/' "$ea" > "$ea.t" && mv "$ea.t" "$ea"                    # a verdict nothing can produce
  sed 's/finding/finDing/' "$ed" > "$ed.t" && mv "$ed.t" "$ed"                  # same size, other bytes: only the output hash sees it
  printf 'garbage\n' > "$ec"                                                   # not an entry at all
  reset_log; TMPDIR="$C/tmp" lc; expect rc_after_damage 1 "$RC"
  expect rerun_exactly_the_damaged "a.sh b.sh dup.sh sp ace/c d.sh " "$(sorted_log)"
  cmp -s "$C/out" "$C/out.cold" || fail "stdout after damage differs: $(diff "$C/out.cold" "$C/out" | head -3)"
  reset_log; TMPDIR="$C/tmp" lc; expect healed_linted 0 "$(linted)"
}
t_cache_a_file_that_sources_is_keyed_on_its_closure_not_the_whole_tree() {
  cache_on; rmfix; printf '# the source of truth\necho plain\n' > "$R/b.sh"; printf '%b' "$SRCSH" > "$R/a.sh"; printf 'ARR=1\n' > "$R/lib.sh"; commit_all
  TMPDIR="$C/tmp" lc; expect rc_cold 0 "$RC"
  printf 'ARR=2\n' > "$R/lib.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rerun_after_lib_change "a.sh lib.sh " "$(sorted_log)"   # b.sh names no source: its verdict cannot depend on lib.sh
  printf '# the source of truth\necho plain2\n' > "$R/b.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rerun_after_b_change "b.sh " "$(sorted_log)"   # a.sh's closure is lib.sh: an unrelated change is a hit
}
t_cache_a_sourcing_file_is_keyed_on_the_closure_of_what_it_can_source() {
  cache_on; rmfix; mkdir -p "$R/sub"
  printf '#!/bin/bash\n. ./lib.sh\necho "$ARR"\n' > "$R/a.sh"                              # literal path, itself sourcing a sibling of lib.sh
  printf '#!/bin/bash\n. "$(dirname "$0")/deep.sh"\nARR=1\n' > "$R/lib.sh"              # transitive, $(dirname "$0")-relative
  printf '#!/bin/bash\nD=1\n' > "$R/deep.sh"
  printf '#!/bin/bash\n. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/h.sh"\n' > "$R/sub/s.sh"   # directory-relative, another directory
  printf '#!/bin/bash\nH=1\n' > "$R/sub/h.sh"
  printf '#!/bin/bash\n# shellcheck source=sub/h2.sh\n. "$f"\n' > "$R/dir.sh"            # a directive covers a variable target
  printf '#!/bin/bash\nH=2\n' > "$R/sub/h2.sh"
  printf '#!/bin/bash\necho plain\n' > "$R/b.sh"
  commit_all
  TMPDIR="$C/tmp" lc; expect rc_cold 0 "$RC"; expect cold_linted 8 "$(linted)"
  printf '#!/bin/bash\nARR=2\n. "$(dirname "$0")/deep.sh"\n' > "$R/lib.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rerun_after_lib_change "a.sh lib.sh " "$(sorted_log)"            # its dependent and itself; sub/s.sh, dir.sh, b.sh are hits
  printf '#!/bin/bash\nD=2\n' > "$R/deep.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rerun_after_deep_change "a.sh deep.sh lib.sh " "$(sorted_log)"   # transitive: a.sh -> lib.sh -> deep.sh
  printf '#!/bin/bash\nH=3\n' > "$R/sub/h.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rerun_after_h_change "sub/h.sh sub/s.sh " "$(sorted_log)"
  printf '#!/bin/bash\nH=4\n' > "$R/sub/h2.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rerun_after_directive_target_change "dir.sh sub/h2.sh " "$(sorted_log)"
  printf '#!/bin/bash\necho plain2\n' > "$R/b.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect an_unrelated_file_reruns_only_itself "b.sh " "$(sorted_log)"
  printf '#!/bin/bash\n. ./later.sh\n' > "$R/a.sh"; reset_log; TMPDIR="$C/tmp" lc; expect rc_absent 0 "$RC"   # a target that is not there yet
  printf '#!/bin/bash\nL=1\n' > "$R/later.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect rerun_when_the_missing_target_appears "a.sh " "$(sorted_log)"   # later.sh is untracked: not linted, but in the digest
}
t_cache_an_unresolvable_source_falls_back_to_the_whole_tree_for_that_file_only() {
  cache_on; rmfix
  printf '#!/bin/bash\n. "$libdir/x.sh"\n' > "$R/dyn.sh"                                  # a variable target: cannot be resolved statically
  printf '#!/bin/bash\n. ./lib.sh\n' > "$R/a.sh"; printf '#!/bin/bash\nL=1\n' > "$R/lib.sh"
  printf '#!/bin/bash\necho plain\n' > "$R/b.sh"
  commit_all
  TMPDIR="$C/tmp" lc; expect rc_cold 0 "$RC"; expect cold_linted 4 "$(linted)"
  printf '#!/bin/bash\necho plain2\n' > "$R/b.sh"; reset_log; TMPDIR="$C/tmp" lc
  expect whole_tree_for_dyn_only "b.sh dyn.sh " "$(sorted_log)"                          # a.sh has a resolved closure: a hit
  printf 'text2\n' > "$R/readme.txt"; reset_log; TMPDIR="$C/tmp" lc
  expect any_file_in_the_tree_reruns_dyn "dyn.sh " "$(sorted_log)"
}
t_cache_a_source_target_with_a_shell_metacharacter_runs_nothing_and_takes_the_whole_tree_key() {
  cache_on; rmfix; PW="$C/pwned"; rm -f "$PW"
  printf '#!/bin/bash\n# shellcheck source=x'"'"';touch${IFS}%s;'"'"'\n. "$f"\n' "$PW" > "$R/dir.sh"     # a directive token that would break out of a quoted shell word
  printf '#!/bin/bash\n. "x'"'"'; touch %s; '"'"'"\n' "$PW" > "$R/word.sh"                                 # the same in a source word
  printf '#!/bin/bash\n. ./lib.sh\n' > "$R/a.sh"; printf '#!/bin/bash\nL=1\n' > "$R/lib.sh"
  commit_all
  TMPDIR="$C/tmp" lc; expect rc_cold 0 "$RC"; expect cold_linted 4 "$(linted)"
  [ ! -e "$PW" ] || fail "a file-derived name ran a command: $PW exists"
  printf 'text2\n' > "$R/readme.txt"; reset_log; TMPDIR="$C/tmp" lc
  expect whole_tree_for_the_metachar_file_only "dir.sh " "$(sorted_log)"      # word.sh's word ends at its first `;`: a plain absent target, a hit
  [ ! -e "$PW" ] || fail "a file-derived name ran a command on the warm run: $PW exists"
}
t_real_cache_serves_no_stale_verdict_when_only_the_sourced_lib_changes() {
  have_real || return 0
  cache_on; rmfix; printf '%b' "$SRCSH" > "$R/a.sh"; printf '%b' "$LIBARR" > "$R/lib.sh"; commit_all
  lcr; expect rc_array 1 "$RC"; grep -q 'SC2128' "$C/out" || fail "SC2128 not reported: $(head -5 "$C/out")"
  lcr; expect rc_array_warm 1 "$RC"; grep -q 'SC2128' "$C/out" || fail "warm run lost the finding"
  printf '#!/bin/bash\nARR=1\necho "$ARR"\n' > "$R/lib.sh"
  lcr; expect rc_scalar 0 "$RC"
  printf '%b' "$LIBARR" > "$R/lib.sh"
  lcr; expect rc_array_again 1 "$RC"
}
t_real_cache_equals_no_cache_on_findings_and_exit() {
  have_real || return 0
  rmfix
  printf '#!/bin/bash\necho $(ls)\n' > "$R/a.sh"; printf '#!/bin/bash\nf() { local d=$(date); echo "$d"; }\nf\n' > "$R/b.sh"
  printf '#!/bin/bash\nif true; then\n' > "$R/dup.sh"; printf '#!/bin/bash\necho ok\n' > "$R/sp ace/c d.sh"; commit_all
  LINT_CACHE=off lcr; expect rc_nocache 1 "$RC"; cp "$C/out" "$C/out.off"; cp "$C/err" "$C/err.off"; r0=$RC
  cache_on; lcr; expect rc_cold "$r0" "$RC"; cmp -s "$C/out" "$C/out.off" || fail "cold stdout differs from no-cache"
  lcr; expect rc_warm "$r0" "$RC"; cmp -s "$C/out" "$C/out.off" || fail "warm stdout differs from no-cache: $(diff "$C/out.off" "$C/out" | head -3)"
  grep -q SC2046 "$C/out" && grep -q SC2155 "$C/out" || fail "the fixture findings are missing: $(cat "$C/out")"
}
t_cache_readonly_serves_but_never_stores_and_off_touches_nothing() {
  cache_on
  cache_on readonly; TMPDIR="$C/tmp" lc; expect rc_ro 0 "$RC"; expect ro_linted 4 "$(linted)"
  expect ro_stored 0 "$(find "$C/cache" -type f 2> /dev/null | wc -l | tr -d ' ')"
  cache_on on; TMPDIR="$C/tmp" lc; reset_log
  cache_on readonly; TMPDIR="$C/tmp" lc; expect ro_serves_linted 0 "$(linted)"
  rm -rf "$C/cache"; cache_on off; TMPDIR="$C/tmp" lc; expect off_linted 4 "$(linted)"
  [ ! -e "$C/cache" ] || fail "LINT_CACHE=off created the cache directory"
  export LINT_CACHE=bogus; TMPDIR="$C/tmp" lc; expect rc_bad_mode 2 "$RC"
}
t_cache_verify_mode_runs_everything_and_calls_a_forged_entry_a_lie() {
  cache_on
  TMPDIR="$C/tmp" lc; expect rc_cold 0 "$RC"
  ea=$(cache_entry a.sh); [ -n "$ea" ] || { fail "no entry for a.sh"; return; }
  sed 's/^rc 0$/rc 1/' "$ea" > "$ea.t" && mv "$ea.t" "$ea"
  cache_on on; reset_log; TMPDIR="$C/tmp" lc; expect forged_entry_is_served_by_on 1 "$RC"   # the trust model: an entry that checks out is believed
  cache_on verify; reset_log; TMPDIR="$C/tmp" lc; expect rc_verify_lie 2 "$RC"; expect verify_linted_all 4 "$(linted)"
  grep -q 'LIE' "$C/err" || fail "no LIE line: $(cat "$C/err")"
  cache_on on; reset_log; TMPDIR="$C/tmp" lc; expect rc_after_repair 0 "$RC"; expect repaired_linted 0 "$(linted)"
}
t_cache_unusable_directory_runs_uncached_and_says_so() {
  export LINT_CACHE=on LINT_CACHE_DIR="$R/.cache-in-tree"; TMPDIR="$C/tmp" lc; expect rc_intree 0 "$RC"; expect intree_linted 4 "$(linted)"
  grep -q 'inside the work tree' "$C/err" || fail "no in-tree note: $(cat "$C/err")"
  [ -z "$(find "$R/.cache-in-tree" -type f 2> /dev/null)" ] || fail "an entry was written inside the work tree"
  mkdir -p "$C/real"; ln -s "$C/real" "$C/linkdir"; export LINT_CACHE_DIR="$C/linkdir"; reset_log; TMPDIR="$C/tmp" lc
  expect rc_symlink 0 "$RC"; expect symlink_linted 4 "$(linted)"; grep -q 'not usable' "$C/err" || fail "no symlink note: $(cat "$C/err")"
}

t_real_looser_than_the_old_recipe() {
  # a script sourcing a tracked NON-.sh file or an UNTRACKED file is followed and clean
  have_real || return 0
  rmfix; printf '#!/bin/bash\n. ./tracked.lib\n. ./untracked.lib\necho "$t1$t2"\n' > "$R/a.sh"
  printf 't1=1\n' > "$R/tracked.lib"; commit_all; printf 't2=2\n' > "$R/untracked.lib"
  lcr; expect rc_followed 0 "$RC"
  ( cd "$R" && shellcheck -S warning a.sh > /dev/null 2>&1 ); expect old_recipe_false_positive 1 "$?"
}
kw_setup() { # variant: the round-3/4 fixture. d1/x.sh and d2/x.sh are identical and source ./common.sh
  local v=$1 body
  rmfix; mkdir -p "$R/d1" "$R/d2"
  printf '#!/bin/bash\n. ./common.sh\necho "$ARR"\n' > "$R/d1/x.sh"; cp "$R/d1/x.sh" "$R/d2/x.sh"
  printf '#!/bin/bash\n# shellcheck disable=SC2034\nARR=1\n' > "$R/d1/lib.sh"
  printf '#!/bin/bash\n# shellcheck disable=SC2034\nARR=(1 2)\n' > "$R/d2/lib.sh"
  body="#!/bin/bash\n# shellcheck source-path=$SD\n. lib.sh\n"
  case $v in
    tracked) printf '%b' "$body" > "$R/common.sh"; commit_all ;;
    untracked) commit_all; printf '%b' "$body" > "$R/common.sh" ;;
    ignored) printf 'common.sh\n' > "$R/.gitignore"; printf '%b' "$body" > "$R/common.sh"; commit_all ;;
    binary) printf 'common.sh binary\n' > "$R/.gitattributes"; printf '%b' "$body" > "$R/common.sh"; commit_all ;;
    nul) { printf '%b' "$body"; printf '\0'; } > "$R/common.sh"; commit_all ;;
    symlink) mkdir "$R/real"; printf '%b' "$body" > "$R/real/common.txt"; ln -s real/common.txt "$R/common.sh"; commit_all ;;
  esac
}
t_real_directory_relative_source_path_variants() {
  # with no shared verdicts the copy in d2 follows ITS lib.sh whatever kind of file carries the keyword
  have_real || return 0
  local v
  for v in tracked untracked ignored binary nul symlink; do
    newcase "kw$v"; kw_setup "$v"
    lcr; expect "rc_$v" 1 "$RC"
    grep -q '^In d2/x.sh' "$C/out" || fail "$v: d2/x.sh finding lost: $(head -3 "$C/out")"
    grep -q '^In d1/x.sh' "$C/out" && fail "$v: d1/x.sh reported"
  done
}
t_real_link_in_another_directory_is_checked_as_its_real_path() {
  # PINNED DEFINITION (header): a symlinked script that sources directory-relatively is checked only against its
  # real directory's siblings. shellcheck resolves SCRIPTDIR from the path as given, so link/x.sh alone differs.
  have_real || return 0
  rmfix; mkdir -p "$R/real" "$R/link"
  printf '#!/bin/bash\n# shellcheck source-path=%s\n. ./lib.sh\necho "$v"\n' "$SD" > "$R/real/x.sh"
  printf '#!/bin/bash\n# shellcheck disable=SC2034\nv=1\n' > "$R/real/lib.sh"; printf '#!/bin/bash\n:\n' > "$R/link/lib.sh"
  ln -s ../real/x.sh "$R/link/x.sh"; commit_all
  ( cd "$R" && shellcheck -x -S warning -- link/x.sh > /dev/null 2>&1 ); expect link_path_alone_differs 1 "$?"
  lcr; expect rc_clean 0 "$RC"
  expect summary "shellcheck: 3 real file(s) linted for 4 tracked path(s); 1 symlink(s) resolve to a file already linted; severity=warning" "$(sumline)"
  printf 'for f in $(ls); do :; done\n' >> "$R/real/x.sh"
  lcr; expect rc_finding 1 "$RC"
  grep -q '^In real/x.sh' "$C/out" && grep -qx 'also reachable as: link/x.sh' "$C/out" || fail "finding not under real/x.sh with the link listed: $(head -4 "$C/out")"
}
rcf_supported() { # does the installed shellcheck take the abbreviated --rcf=?
  [ -z "${LINT_SELFTEST_FORCE_RCF:-}" ] || return 0
  local d="$C/probe"; mkdir -p "$d"; : > "$d/rc"; printf '#!/bin/bash\necho\n' > "$d/p.sh"
  shellcheck --rcf="$d/rc" -- "$d/p.sh" > /dev/null 2>&1
}
t_real_abbreviated_rcfile_option_is_honoured() {
  have_real || return 0
  if ! rcf_supported; then SKIP="this shellcheck does not accept --rcf="; return 0; fi # MUT:skip
  rmfix; mkdir -p "$R/d1" "$R/d2"
  printf '#!/bin/bash\n. lib.sh\necho "$ARR"\n' > "$R/d1/x.sh"; cp "$R/d1/x.sh" "$R/d2/x.sh"
  printf '#!/bin/bash\n# shellcheck disable=SC2034\nARR=1\n' > "$R/d1/lib.sh"; printf '#!/bin/bash\n# shellcheck disable=SC2034\nARR=(1 2)\n' > "$R/d2/lib.sh"
  commit_all
  printf 'source-path=%s\n' "$SD" > "$C/custom.rc"
  SHELLCHECK_OPTS="--rcf=$C/custom.rc" lcr; expect rc 1 "$RC"
  grep -q '^In d2/x.sh' "$C/out" || fail "d2/x.sh finding lost: $(head -3 "$C/out")"
  grep -q '^In d1/x.sh' "$C/out" && fail "d1/x.sh reported: the option was not applied"
}

# ---- the selftest's own skip logic -------------------------------------------------
nested() { # nested <case> <env...> : run this selftest on one case, print its first line (its exit status is left in $T/nested.rc)
  local c=$1; shift
  mkdir -p "$T/nt"
  # never a pipe into `head`: the nested run's closing summary would hit a closed pipe, and its EXIT trap would run on a dying shell
  env TMPDIR="$T/nt" LINT_PARALLEL_SUBJECT="$subject" LINT_SELFTEST_ONLY="$c" "$@" "$BASH_BIN" "$SELF" > "$T/nested.out" 2> /dev/null; echo $? > "$T/nested.rc" # MUT:nestedpipe
  head -1 "$T/nested.out"
}
t_nested_run_never_sends_a_signal_to_a_non_pid() {
  # A nested run whose stdout is read by `head -1` dies of SIGPIPE at its summary line and its EXIT trap then reaps with the
  # summary words still in its unflushed buffer: the refusal log (LINT_SELFTEST_KILLLOG) must stay empty.
  # The nested run prints its case line and then, some milliseconds later, its summary; whether a closed `head` is seen by the
  # summary write is a race (on Linux the summary often wins it: the mutant then survived). A pgrep that pauses first, which
  # the run calls between the two lines (leak_check), makes the order deterministic: `head` is long gone at the summary.
  local line n real
  real=$(command -v pgrep) || real=""
  mkdir -p "$T/nt.bin"
  if [ -n "$real" ]; then printf '#!/bin/sh\nsleep 1\nexec "%s" "$@"\n' "$real" > "$T/nt.bin/pgrep"; chmod +x "$T/nt.bin/pgrep"; fi
  : > "$T/nt.killlog"
  line=$(nested zero_tracked_sh_is_exit_2 LINT_SELFTEST_KILLLOG="$T/nt.killlog" PATH="$T/nt.bin:$PATH")
  case $line in ok*) ;; *) fail "the nested case did not pass: $line" ;; esac
  [ "$(cat "$T/nested.rc" 2> /dev/null)" = 0 ] || fail "the nested run did not exit 0: rc $(cat "$T/nested.rc" 2> /dev/null)"
  n=$(wc -c < "$T/nt.killlog" | tr -d ' ')
  [ "$n" = 0 ] || fail "words that are not pids reached a signal: $(tr '\n' ' ' < "$T/nt.killlog" | cut -c1-100)"
}
t_skip_logic_runs_the_case_when_the_probe_supports_it() {
  have_real || return 0
  local line
  line=$(nested real_abbreviated_rcfile_option_is_honoured LINT_SELFTEST_FORCE_RCF=1)
  case $line in SKIPPED*) fail "the probe was forced to report support and the case was still skipped: $line" ;; esac
  # nothing in the environment can force a skip: with the real probe, the case runs iff it is supported
  line=$(nested real_abbreviated_rcfile_option_is_honoured SKIP=1 SKIPPED=1 LINT_SKIP=1 LINT_SELFTEST_SKIP=1 CI=1)
  if rcf_supported; then case $line in SKIPPED*) fail "skipped though supported: $line" ;; esac
  else case $line in SKIPPED*) ;; *) fail "not skipped though unsupported: $line" ;; esac; fi
}
t_skips_are_counted_separately_from_ok() {
  # the installed shellcheck is hidden from PATH: the real cases skip, and the final line says "skipped", not "ok"
  local d="$C/nosc" tool out p
  mkdir -p "$d"
  for tool in cksum git awk grep tr mkdir cp rm cat head wc sort cmp find mktemp pgrep pkill sleep kill printf env uname date xargs mv chmod mkfifo dirname readlink cut ls getconf sed ln touch tail ps perl; do
    p=$(command -v "$tool") && ln -sf "$p" "$d/$tool"
  done
  mkdir -p "$T/nt"
  out=$(env TMPDIR="$T/nt" PATH="$d" LINT_PARALLEL_SUBJECT="$subject" LINT_SELFTEST_ONLY="real_lib_change_flips_verdict real_looser_than_the_old_recipe" "$BASH_BIN" "$SELF" 2> /dev/null)
  case $out in *"0 ok, 0 failed, 2 skipped"*) ;; *) fail "final line does not count skips apart: $(printf '%s' "$out" | tail -1)" ;; esac
  case $out in *"SKIPPED real_lib_change_flips_verdict: real shellcheck is not installed"*) ;; *) fail "no skip line with a reason: $out" ;; esac
}

CASES="cache_a_source_target_with_a_shell_metacharacter_runs_nothing_and_takes_the_whole_tree_key cache_a_sourcing_file_is_keyed_on_the_closure_of_what_it_can_source cache_an_unresolvable_source_falls_back_to_the_whole_tree_for_that_file_only cache_warm_run_runs_no_shellcheck_and_replays_the_verdict cache_a_changed_file_is_a_miss_whatever_the_cache_holds cache_key_parts_each_force_a_rerun cache_a_damaged_entry_is_a_miss cache_a_file_that_sources_is_keyed_on_its_closure_not_the_whole_tree real_cache_serves_no_stale_verdict_when_only_the_sourced_lib_changes real_cache_equals_no_cache_on_findings_and_exit cache_readonly_serves_but_never_stores_and_off_touches_nothing cache_verify_mode_runs_everything_and_calls_a_forged_entry_a_lie cache_unusable_directory_runs_uncached_and_says_so a_finished_unreaped_helper_is_not_a_leak a_recycled_pid_in_a_pid_file_is_not_a_leak cold_lints_each_real_file_once_and_remembers_nothing identical_real_files_get_two_invocations findings_printed_under_the_real_path one_file_per_call_with_x untracked_sh_is_not_linted zero_tracked_sh_is_exit_2 shellcheck_missing_is_exit_2 exit_2_is_tool_error_and_beats_findings output_is_identical_for_one_and_four_jobs odd_filenames unreadable_file_is_exit_2 symlink_to_tracked_script_is_one_invocation nine_links_and_two_real_identical_files_are_two_invocations symlink_chain relative_and_absolute_link_inside_the_repo link_target_outside_the_repo_is_exit_2 dangling_link_is_exit_2 link_to_a_directory_is_exit_2 link_to_an_untracked_in_repo_file_is_linted_with_a_note link_named_sh_whose_target_is_not links_in_any_creation_order_give_the_same_output link_target_with_newline_or_tab_is_exit_2 hang_guard_kills_the_whole_group signal_helpers_never_reach_the_callers_group hang_guard_ignores_foreign_processes reap_kills_term_immune_helpers leak_check_sees_a_helper_without_the_root_in_its_command_line timeout_kills_the_whole_group_of_the_shellcheck link_loop_is_exit_2_promptly links_resolve_physically_not_logically term_removes_the_temp_dir signal_between_fork_and_assignment_leaves_no_shellcheck seam_is_refused_under_make signals_kill_the_group_fast term_ignoring_shellcheck_is_killed_after_the_grace file_timeout_is_a_tool_error watchdog_kills_a_term_ignoring_file watchdog_outcome_is_deterministic_at_the_boundary watchdog_claims_before_it_signals_and_is_reaped_without_term no_watchdog_sleep_is_left_after_a_normal_run real_lib_change_flips_verdict real_looser_than_the_old_recipe real_directory_relative_source_path_variants real_link_in_another_directory_is_checked_as_its_real_path real_abbreviated_rcfile_option_is_honoured skip_logic_runs_the_case_when_the_probe_supports_it skips_are_counted_separately_from_ok nested_run_never_sends_a_signal_to_a_non_pid"

one_case() {
  local n=$1 want="" lk
  newcase "$n"; FAILS=""; INFO=""; SKIP=""
  "t_$n"
  lk=$(leak_check); [ -z "$lk" ] || { fail "processes of this run outlived the case:$lk"; reap_all; }
  [ -z "$INFO" ] || want=" ($INFO)"
  if [ -n "$SKIP" ] && [ -z "$FAILS" ]; then printf 'SKIPPED %s: %s\n' "$n" "$SKIP"
  elif [ -z "$FAILS" ]; then printf 'ok   %s%s\n' "$n" "$want"; else printf 'FAIL %s:%s\n' "$n" "$FAILS"; fi
}
run_cases() {
  local n ok=0 bad=0 skipped=0 line total=0 r0 r1
  : > "$T/runs"
  for n in $CASES; do
    if [ -n "${LINT_SELFTEST_ONLY:-}" ]; then case " $LINT_SELFTEST_ONLY " in *" $n "*) ;; *) continue ;; esac; fi
    total=$((total + 1))
    r0=$(wc -c < "$T/runs"); line=$(one_case "$n" 2>&1); r1=$(wc -c < "$T/runs")
    [ -z "${LINT_SELFTEST_RUNS:-}" ] || line="$line [runs $((r1 - r0))]"
    printf '%s\n' "$line"
    [ -z "${MUT_INNER:-}" ] || case $line in FAIL*) exit 1 ;; esac # default-run mutation: stop at the first case that kills it, do not run the whole suite
    case $line in ok*) ok=$((ok + 1)) ;; SKIPPED*) skipped=$((skipped + 1)) ;; *) bad=$((bad + 1)) ;; esac # MUT:skipcount
  done
  line=$(leak_check)
  if [ -n "$line" ]; then bad=$((bad + 1)); printf 'FAIL leftover_processes: still alive:%s\n' "$line"; reap_all; fi
  printf '%s ok, %s failed, %s skipped (%s runs of the subject)\n' "$ok" "$bad" "$skipped" "$(wc -c < "$T/runs" | tr -d ' ')"
  [ "$total" -gt 0 ] || { echo "no case ran" >&2; exit 2; }
  [ "$bad" -eq 0 ]
}

# ---- mutations --------------------------------------------------------------------
# (the KILL escalation in the script's on_sig is defence in depth since each worker KILLs its shellcheck's own group on
#  TERM: removing it changes nothing observable, so it has no mutation entry here)
# subject mutations: id @@ marker=replacement line ('##' separates several) @@ guarding cases
IFS= read -r -d '' MUTATIONS <<'XEOF' || true # (not $(cat <<..): bash 3.2 cannot parse the unbalanced ) of the case arms inside $( )
x-removed@@noxflag=X=@@one_file_per_call_with_x real_lib_change_flips_verdict
dashdash-removed@@dashdash=DD=@@one_file_per_call_with_x
realpath-resolution-removed@@realpath=  if false; then@@symlink_to_tracked_script_is_one_invocation nine_links_and_two_real_identical_files_are_two_invocations symlink_chain
sharing-reintroduced@@share=  h=$(cksum < "$rep" | tr -d ' '); if [[ "${SEEN:-}" == *"|$h|"* ]]; then L=$((L - 1)); continue; fi; SEEN="${SEEN:-}|$h|"; printf '%s\0%s\0' "$L" "$rep" >> "$T/lint.nul"@@identical_real_files_get_two_invocations cold_lints_each_real_file_once_and_remembers_nothing
out-of-repo-target-accepted@@outside=      *) rel=${REAL#"$root"/} ;;@@link_target_outside_the_repo_is_exit_2
dangling-accepted@@dangling=  [ -e "$p" ] || { REAL=$p; return 0; }@@dangling_link_is_exit_2
directory-target-accepted@@isdir=  :##notreg=  :@@link_to_a_directory_is_exit_2
also-reachable-dropped@@alsoprint=      :@@symlink_to_tracked_script_is_one_invocation symlink_chain
exit-ge2-mapped-to-findings@@rc1=    [1-9]*)@@exit_2_is_tool_error_and_beats_findings
exit-ge2-mapped-to-clean@@rc0=    0 | [2-9]* | 1[0-9][0-9])@@exit_2_is_tool_error_and_beats_findings
timeout-mapped-to-clean@@tomark=rc=0@@file_timeout_is_a_tool_error
timeout-marker-check-removed@@tomark=:@@file_timeout_is_a_tool_error watchdog_kills_a_term_ignoring_file
watchdog-kill-removed@@wdkill=  :@@watchdog_kills_a_term_ignoring_file
watchdog-kills-only-the-pid@@wdterm=  kill -TERM "$sc" 2>/dev/null##wdkill=  kill -KILL "$sc" 2>/dev/null@@timeout_kills_the_whole_group_of_the_shellcheck
readlink-trailing-newline-reverted@@rlnl=    t=$(readlink -- "$p") || { RERR="cannot read the link"; return 1; }##rlnl2=    :@@link_target_with_newline_or_tab_is_exit_2
real-path-newline-tab-check-removed@@nlcheck=    :@@link_target_with_newline_or_tab_is_exit_2
loop-cap-removed@@hopcap=    :@@link_loop_is_exit_2_promptly
physical-resolution-made-logical@@physical=    d=$(cd -- "$d" 2> /dev/null && pwd) || { RERR="x"; return 1; }@@links_resolve_physically_not_logically
watchdog-not-reaped@@wdreap=:@@no_watchdog_sleep_is_left_after_a_normal_run
watchdog-never-signals@@wdterm=  :##wdkill=  :@@timeout_kills_the_whole_group_of_the_shellcheck file_timeout_is_a_tool_error watchdog_kills_a_term_ignoring_file watchdog_claims_before_it_signals_and_is_reaped_without_term
signals-do-not-stop-the-workers@@termkill=    :##killesc=    :@@signals_kill_the_group_fast term_ignoring_shellcheck_is_killed_after_the_grace
claim-is-not-exclusive@@wonclaim=: > "$T/to.$1" 2>/dev/null && won=1@@file_timeout_is_a_tool_error watchdog_outcome_is_deterministic_at_the_boundary
watchdog-claims-after-it-signals@@wdclaim=  :##wdkill=  ( set -C; : > "$T/to.$1" ) 2>/dev/null || exit 0; kill -KILL -- "-$sc" 2>/dev/null@@watchdog_claims_before_it_signals_and_is_reaped_without_term watchdog_outcome_is_deterministic_at_the_boundary
watchdog-reaped-with-term-not-kill@@wdreap=  if [ "$won" = 1 ]; then kill -TERM "$wd" 2>/dev/null; fi@@watchdog_claims_before_it_signals_and_is_reaped_without_term
group-kill-replaced-by-killing-xargs-only@@termkill=    kill -TERM "$xpid" 2> /dev/null##killesc=    :@@signals_kill_the_group_fast term_ignoring_shellcheck_is_killed_after_the_grace
output-sort-removed@@sortmap=cp "$T/map" "$T/map.sorted"@@symlink_to_tracked_script_is_one_invocation links_in_any_creation_order_give_the_same_output
untracked-files-linted@@gitls=find . -name '*.sh' -not -path './.git/*' -print0 > "$T/files0"@@untracked_sh_is_not_linted
zero-files-guard-removed@@zeroguard=  :@@zero_tracked_sh_is_exit_2
shellcheck-missing-guard-removed@@missing=:@@shellcheck_missing_is_exit_2
job-groups-not-killed-on-abort@@jobgroups=  :@@signal_between_fork_and_assignment_leaves_no_shellcheck
seam-refusal-removed@@seamrefuse=:@@seam_is_refused_under_make
cache-hits-regardless-of-content@@nmhash=  NM=0-$NM##shachk=  :@@cache_a_changed_file_is_a_miss_whatever_the_cache_holds cache_warm_run_runs_no_shellcheck_and_replays_the_verdict
cache-key-ignores-the-tool-and-flags@@ctxb=  ctxb=x@@cache_key_parts_each_force_a_rerun
cache-closure-key-omits-the-sourced-files@@clos=  CK[$1]=$(printf '%s' "$ctxb" | sha_of)@@cache_a_sourcing_file_is_keyed_on_the_closure_of_what_it_can_source real_cache_serves_no_stale_verdict_when_only_the_sourced_lib_changes cache_a_file_that_sources_is_keyed_on_its_closure_not_the_whole_tree
cache-unresolvable-source-keyed-on-the-closure-anyway@@wild=  :@@cache_an_unresolvable_source_falls_back_to_the_whole_tree_for_that_file_only
cache-source-target-probed-through-a-shell@@sys=  else if (!(p in dirs) && system("test -f \047./" p "\047") == 0) rootwild = 1##vmeta=  else if (0) rootwild = 1##meta=  if (0) return@@cache_a_source_target_with_a_shell_metacharacter_runs_nothing_and_takes_the_whole_tree_key
cache-sourcing-file-keyed-on-itself-only@@isolated=  i=1; while [ "$i" -le "$L" ]; do SRC[i]=0; i=$((i + 1)); done@@cache_a_file_that_sources_is_keyed_on_its_closure_not_the_whole_tree real_cache_serves_no_stale_verdict_when_only_the_sourced_lib_changes
cache-context-not-checked-on-read@@ctxchk=  :@@cache_key_parts_each_force_a_rerun cache_a_file_that_sources_is_keyed_on_its_closure_not_the_whole_tree
cache-output-hash-not-checked@@outsha=  :@@cache_a_damaged_entry_is_a_miss
cache-readonly-stores@@storemode=if [ "$cmode" != off ]; then@@cache_readonly_serves_but_never_stores_and_off_touches_nothing
cache-verify-never-calls-a-lie@@liecmp=            if false; then lie=1; fi@@cache_verify_mode_runs_everything_and_calls_a_forged_entry_a_lie
cache-dir-inside-the-tree-accepted@@intree=    :@@cache_unusable_directory_runs_uncached_and_says_so
XEOF
# selftest mutations: applied to a copy of THIS file; the copy runs the guarding cases
IFS= read -r -d '' SMUTATIONS <<'XEOF' || true
hang-guard-kills-only-the-subject@@guardkill=  ( trap 'kill $(jobs -p) 2>/dev/null; wait; exit 0' TERM; "$C/bin/sleep" "$lim" & wait $!; : > "$C/hung"; kill -KILL "$pid" 2>/dev/null ) &@@hang_guard_kills_the_whole_group
unchecked-signal-reaches-the-callers-group@@safekill=  :@@signal_helpers_never_reach_the_callers_group
group-signalled-without-own-group-check@@groupif=  if [ -n "$own" ]; then@@signal_helpers_never_reach_the_callers_group
hang-case-uses-a-global-pattern@@hangpat=  if pgrep -f "sleep 6123" > /dev/null; then fail "orphan"; fi@@hang_guard_ignores_foreign_processes
reap-uses-term-instead-of-kill@@reapkill=  for p in $(pgrep -f "$T"); do kill -TERM "$p" 2> /dev/null; done@@reap_kills_term_immune_helpers
end-check-reduced-to-pgrep-of-the-root@@leakpids=    for f in "$T"/none/*.pids; do@@leak_check_sees_a_helper_without_the_root_in_its_command_line
skip-made-unconditional@@skip=  if true; then SKIP="forced"; return 0; fi@@skip_logic_runs_the_case_when_the_probe_supports_it
skip-counted-as-ok@@skipcount=    case $line in ok*|SKIPPED*) ok=$((ok + 1)) ;; *) bad=$((bad + 1)) ;; esac@@skips_are_counted_separately_from_ok
zombie-counted-as-alive@@zombie=  true@@a_finished_unreaped_helper_is_not_a_leak
recycled-pid-counted-as-alive@@recycled=  true@@a_recycled_pid_in_a_pid_file_is_not_a_leak
nested-run-piped-into-head@@nestedpipe=  env TMPDIR="$T/nt" LINT_PARALLEL_SUBJECT="$subject" LINT_SELFTEST_ONLY="$c" "$@" "$BASH_BIN" "$SELF" 2> /dev/null | head -1 > "$T/nested.out"; echo $? > "$T/nested.rc"@@nested_run_never_sends_a_signal_to_a_non_pid
shard-accounting-lines-dropped@@shlines=    :@@watchdog_kills_a_term_ignoring_file file_timeout_is_a_tool_error
shard-accounting-count-not-summed@@shsum=    :@@watchdog_kills_a_term_ignoring_file file_timeout_is_a_tool_error
shard-accounting-case-never-dealt@@shlist=    s=$((k % nsh)); k=$((k + 1)); [ "$k" -le 1 ] || lists[s]="${lists[s]} $n"@@watchdog_kills_a_term_ignoring_file file_timeout_is_a_tool_error no_watchdog_sleep_is_left_after_a_normal_run
XEOF
mutate_line() { # file id replacement
  local f=$1 id=$2 repl=$3
  REPL=$repl ID=$id awk '{ if (index($0, "# MUT:" ENVIRON["ID"]) && $0 ~ ("# MUT:" ENVIRON["ID"] "$")) print ENVIRON["REPL"]; else print }' "$f" > "$f.m" && mv "$f.m" "$f"
}
mutate_into() { # file spec: apply the '##'-separated marker=replacement pairs
  local rest=$2 pair mid repl
  while [ -n "$rest" ]; do
    case $rest in *'##'*) pair=${rest%%##*}; rest=${rest#*##} ;; *) pair=$rest; rest="" ;; esac
    mid=${pair%%=*}; repl=${pair#*=}
    mutate_line "$1" "$mid" "$repl"
  done
}
mutant_parses() { # does the mutant RUN through on a clean fixture without a shell syntax error?
  newcase mutctl; FAILS=""
  guarded 20 env LINT_FILE_TIMEOUT=1 PATH="$C/bin:$ORIG_PATH" "$BASH_BIN" "$1"
  ! grep -Eq 'syntax error|unexpected (token|EOF)' "$C/err"
}
run_mutations() {
  local mt0 line id spec cases d out red=0 green=0 base kind list surv=0 lk
  mkdir -p "$T/mut" "$T/nt"
  . "$(dirname "${BASH_SOURCE[0]}")/../mutant-shard.sh"
  for kind in subject self; do
    if [ "$kind" = subject ]; then list=$MUTATIONS; else list=$SMUTATIONS; fi
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      id=${line%%@@*}; line=${line#*@@}; spec=${line%%@@*}; cases=${line#*@@}
      mutant_shard_take "$id" || continue # MUTANT_SHARD=i/n (scripts/mutant-shard.sh)
      if [ -n "${LINT_MUT_ONLY:-}" ]; then case " $LINT_MUT_ONLY " in *" $id "*) ;; *) continue ;; esac; fi
      mt0=$SECONDS
      d="$T/mut/$id"; mkdir -p "$d"
      if [ "$kind" = subject ]; then
        cp "$subject" "$d/lint-parallel.sh"; mutate_into "$d/lint-parallel.sh" "$spec"
        if cmp -s "$subject" "$d/lint-parallel.sh"; then printf 'ERROR %-38s mutation did not change the script (marker missing?)\n' "$id"; green=$((green + 1)); continue; fi
        if ! mutant_parses "$d/lint-parallel.sh"; then printf 'ERROR %-38s mutant does not parse: %s\n' "$id" "$(grep -E 'syntax error|unexpected' "$C/err" | head -1)"; green=$((green + 1)); continue; fi
        out=$(TMPDIR="$T/nt" LINT_SELFTEST_HARD="${LINT_MUT_HARD:-12}" LINT_PARALLEL_SUBJECT="$d/lint-parallel.sh" LINT_SELFTEST_ONLY="$cases" "$BASH_BIN" "$SELF" 2>&1); base=$?
      else
        cp "$SELF" "$d/self.sh"; mutate_into "$d/self.sh" "$spec"
        if cmp -s "$SELF" "$d/self.sh"; then printf 'ERROR %-38s mutation did not change the selftest (marker missing?)\n' "$id"; green=$((green + 1)); continue; fi
        out=$(TMPDIR="$T/nt" LINT_PARALLEL_SUBJECT="$subject" LINT_SELFTEST_ONLY="$cases" LINT_SELFTEST_SHARDS=$(case $id in shard-*) echo 2 ;; *) echo 1 ;; esac) "$BASH_BIN" "$d/self.sh" 2>&1); base=$?
      fi
      lk=$(leak_check); if [ -n "$lk" ]; then surv=$((surv + 1)); printf 'SURVIVORS after %s:%s\n' "$id" "$lk"; reap_all; fi
      if [ "$base" -eq 1 ]; then printf 'RED   %-38s %s (%ss)\n' "$id" "$(printf '%s\n' "$out" | grep '^FAIL' | head -1 | cut -c1-110)" "$((SECONDS - mt0))"; red=$((red + 1))
      else printf 'GREEN %-38s the guarding case(s) [%s] still pass: that part is unguarded\n' "$id" "$cases"; green=$((green + 1)); fi
      if [ "$base" -eq 1 ]; then echo "MUTATION-RED: $id"; fi
    done <<MUTEOF
$list
MUTEOF
  done
  printf '%s RED, %s not RED, %s mutant(s) left processes behind\n' "$red" "$green" "$surv"
  [ "$green" -eq 0 ] && [ "$surv" -eq 0 ]
}

if [ "${1:-}" = "--mutations" ]; then
  run_mutations
  exit $?
fi
# default run: prove ONE mutation (the cheapest killer: zero-files-guard-removed, one case) and print its MUTATION-RED line; MUT_INNER stops the mutated run recursing and fails fast
if [ -z "${MUT_INNER:-}" ] && [ -z "${LINT_SELFTEST_ONLY:-}" ]; then
  mo=$(env -u MUTANT_SHARD MUT_INNER=1 LINT_MUT_ONLY=zero-files-guard-removed "$BASH_BIN" "$SELF" --mutations 2>&1 | grep '^MUTATION-RED: zero-files-guard-removed$' || true)
  [ -n "$mo" ] || { echo "FAIL: default-run mutation zero-files-guard-removed not caught"; exit 1; }
  printf '%s\n' "$mo"
fi
# ---- sharded full run ---------------------------------------------------------------
# A full run (no LINT_SELFTEST_ONLY) deals the cases to LINT_SELFTEST_SHARDS (default 4) child runs of THIS script, each
# on its own subset via LINT_SELFTEST_ONLY, and prints their lines back in CASES order, so the output is the same lines in
# the same order as the serial run, with the counts (ok / failed / skipped / runs of the subject) summed. What it changes
# is only the wall time: most of a case is bounded waiting (1 s watchdog timeouts, settle sleeps, bounded polls), and those
# overlap. Why no case is weakened: a child is a complete selftest run with its OWN $T, so every pgrep/leak_check/reap
# (all keyed on $T or on `$C/sl <marker>`, $C being under $T) sees only its own processes, and every case body, fixture,
# guard and hang bound is unchanged; the nested/mutation runs always set LINT_SELFTEST_ONLY and so never shard.
# LINT_SELFTEST_SHARDS=1 gives the serial run back. The slow cases are dealt first so the shards finish together.
SLOW_CASES="watchdog_claims_before_it_signals_and_is_reaped_without_term signals_kill_the_group_fast watchdog_outcome_is_deterministic_at_the_boundary hang_guard_ignores_foreign_processes watchdog_kills_a_term_ignoring_file file_timeout_is_a_tool_error timeout_kills_the_whole_group_of_the_shellcheck hang_guard_kills_the_whole_group term_ignoring_shellcheck_is_killed_after_the_grace real_directory_relative_source_path_variants term_removes_the_temp_dir"
SHARD_PIDS=""
run_sharded() {
  local nsh=$1 i n k=0 dealt=" " pid sel="" nsel=0 nok nskip chk rc=0 ok=0 bad=0 skipped=0 runs=0 sum line f
  local -a lists=()
  for ((i = 0; i < nsh; i++)); do lists[i]=""; done
  for n in $CASES; do # the selected cases, in CASES order (LINT_SELFTEST_ONLY narrows them: the sharding mutants run on two)
    if [ -n "${LINT_SELFTEST_ONLY:-}" ]; then case " $LINT_SELFTEST_ONLY " in *" $n "*) ;; *) continue ;; esac; fi
    sel="$sel $n"; nsel=$((nsel + 1))
  done
  for n in $SLOW_CASES $sel; do
    case " $sel " in *" $n "*) ;; *) continue ;; esac
    case $dealt in *" $n "*) continue ;; esac
    dealt="$dealt$n "
    s=$((k % nsh)); lists[s]="${lists[s]} $n"; k=$((k + 1)) # MUT:shlist
  done
  mkdir -p "$T/shard"
  for ((i = 0; i < nsh; i++)); do
    LINT_SELFTEST_SHARDS=1 LINT_SELFTEST_ONLY="${lists[i]}" "$BASH_BIN" "$SELF" > "$T/shard/$i.out" 2> "$T/shard/$i.err" &
    SHARD_PIDS="$SHARD_PIDS $!"
  done
  for pid in $SHARD_PIDS; do wait "$pid" || rc=1; done
  SHARD_PIDS=""
  : > "$T/shard/lines"
  for ((i = 0; i < nsh; i++)); do
    sum=$(tail -1 "$T/shard/$i.out")
    case $sum in
      *" ok, "*" failed, "*" skipped ("*" runs of the subject)") ;;
      *) printf 'FAIL shard_%s: no summary line: %s\n' "$i" "$(tail -3 "$T/shard/$i.err" | tr '\n' ' ' | cut -c1-160)"; bad=$((bad + 1)); continue ;;
    esac
    ok=$((ok + $(printf '%s' "$sum" | awk '{print $1}'))) # MUT:shsum
    bad=$((bad + $(printf '%s' "$sum" | awk '{print $3}')))
    skipped=$((skipped + $(printf '%s' "$sum" | awk '{print $5}')))
    runs=$((runs + $(printf '%s' "$sum" | sed 's/.*(\([0-9]*\) runs.*/\1/')))
    sed '$d' "$T/shard/$i.out" >> "$T/shard/lines" # MUT:shlines
  done
  # The parent's own accounting, so a lost, doubled or uncounted case is a FAIL line and never a quiet pass: every selected
  # case must have produced exactly ONE line, and the summed ok / skipped counts must equal the ok / SKIPPED lines read back.
  chk=$(awk -v cases="$sel" 'BEGIN { m = split(cases, c, " "); for (i = 1; i <= m; i++) want[c[i]] = 1 }
    { name = $2; sub(/:$/, "", name); if (($1 == "ok" || $1 == "SKIPPED" || $1 == "FAIL") && (name in want)) seen[name]++ }
    END { for (i = 1; i <= m; i++) if (seen[c[i]] != 1) printf " %s:%d", c[i], seen[c[i]] + 0 }' "$T/shard/lines")
  [ -z "$chk" ] || { printf 'FAIL shard_accounting: cases without exactly one line (case:lines):%s\n' "$chk"; bad=$((bad + 1)); }
  nok=$(grep -c '^ok ' "$T/shard/lines"); nskip=$(grep -c '^SKIPPED ' "$T/shard/lines")
  { [ "$nok" = "$ok" ] && [ "$nskip" = "$skipped" ]; } || { printf 'FAIL shard_accounting: summed counts (ok %s, skipped %s) differ from the lines read back (ok %s, skipped %s)\n' "$ok" "$skipped" "$nok" "$nskip"; bad=$((bad + 1)); }
  awk -v cases="$CASES" 'BEGIN { m = split(cases, c, " ") }
    { name = $2; sub(/:$/, "", name); if ($1 == "ok" || $1 == "SKIPPED" || $1 == "FAIL") { if (!(name in L)) L[name] = $0; else L[name] = L[name] "\n" $0 } else extra = extra $0 "\n" }
    END { for (i = 1; i <= m; i++) if (c[i] in L) { print L[c[i]]; delete L[c[i]] } for (n in L) print L[n]; printf "%s", extra }' "$T/shard/lines"
  printf '%s ok, %s failed, %s skipped (%s runs of the subject)\n' "$ok" "$bad" "$skipped" "$runs"
  [ "$bad" -eq 0 ] && [ "$rc" -eq 0 ]
}
# default 4 for a full run, 1 for a run narrowed by LINT_SELFTEST_ONLY unless LINT_SELFTEST_SHARDS asks (the sharding mutants)
if [ "${LINT_SELFTEST_SHARDS:-$([ -z "${LINT_SELFTEST_ONLY:-}" ] && echo 4 || echo 1)}" -gt 1 ]; then
  run_sharded "${LINT_SELFTEST_SHARDS:-4}"
  exit $?
fi
run_cases
