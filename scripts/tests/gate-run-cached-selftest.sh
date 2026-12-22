#!/usr/bin/env bash
# gate-run-cached-selftest.sh -- proves scripts/gate-run-cached.sh is an honest cache.
#
# Hermetic: every case builds its own temp git repo and cache dir under one temp
# root; the real repo's cache is never touched. One pass/fail line per case, then
# "N ok, M failed". Exit 0 all ok, 1 any failure, 2 no case ran.
#
# Usage: gate-run-cached-selftest.sh [--mutations]
#   (no flag)    run the cases against the subject.
#   --mutations  prove the cases are not vacuous: apply ONE mutation at a time to a
#                scratch COPY of the subject (the lines carrying a `# MUT:<id>`
#                marker), run the cases that guard it, and require RED. A mutation
#                that stays GREEN means that part of the key or the cache is
#                unguarded. Prints one RED/GREEN line each, with the first failed
#                assertion as the reason; exit 1 on any GREEN. A case is judged by an
#                explicit `__VERDICT__` line, never by the position of an output line.
# Env:   GATE_CACHE_SUBJECT  script under test (default ../gate-run-cached.sh)
#        GATE_SELFTEST_ONLY  space-separated case names to run (used by --mutations)
#
# Known weakness, asserted on purpose (case undeclared_input_lie): in plain mode a
# gate that reads a file no --inputs names still HITs after that file changes. Only
# GATE_CACHE=verify catches it. Also asserted: a git-IGNORED file under an input dir
# is not an input (a change to it still HITs).
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
subject=${GATE_CACHE_SUBJECT:-$here/../gate-run-cached.sh}
SELF="$here/${BASH_SOURCE[0]##*/}"
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset GATE_CACHE GATE_CACHE_DIR GATE_CACHE_LOG GATE_CACHE_EPOCH XDG_CACHE_HOME \
  GATE_CACHE_TEST_FORMAT GATE_CACHE_TEST_BASHV GATE_CACHE_TEST_UNAME GATE_CACHE_TEST_TODAY GC_FOO

# canonical base: macOS TMPDIR ends with `/`, and "$TMPDIR/x" then holds `//` (refused by the wrapper's GATE_CACHE_DIR check)
tbase=$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P) || tbase=/tmp
T=$(mktemp -d "$tbase/gate-cache-selftest.XXXXXX") || exit 2
PROBE_D=""
cleanup() { case $T in */gate-cache-selftest.*) rm -rf -- "$T" ;; esac; case $PROBE_D in */.evidence/grc-tmpdir-probe.*) rm -rf -- "$PROBE_D" ;; esac; }
trap cleanup EXIT
mkdir -p "$T/home"; export HOME="$T/home"   # the suite never reaches the real ~/.cache

BASH_BIN=$BASH
ORIG_PATH=$PATH
if command -v shasum >/dev/null 2>&1; then SHASUM=(shasum -a 256); else SHASUM=(sha256sum); fi
NLC=$'\n'
TAB=$'\t'
HIT_RE='^gate-cache: HIT n1: cached PASS — proven at [0-9a-f]{40} [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z, [0-9]+s saved \(key [0-9a-f]{12}\)$'

# ---- fixtures ---------------------------------------------------------------------
newcase() { # name -> C R CACHE CNT, a committed repo with inputs under src/
  C="$T/$1"; R="$C/repo"; CACHE="$C/cache"; CNT="$C/count"
  mkdir -p "$R/src/deep" "$R/docs" "$C/bin"
  : > "$CNT"
  export COUNT_FILE="$CNT" LIE_FILE="$C/lie" VER_FILE="$C/ver"
  printf good > "$C/lie"; printf '1.0\n' > "$C/ver"
  export GATE_CACHE_DIR="$CACHE"
  export XDG_CACHE_HOME="$C/xdg"
  unset GATE_CACHE GATE_CACHE_LOG GATE_CACHE_EPOCH GCWD SUBJ CARGS NAME \
    GATE_CACHE_TEST_FORMAT GATE_CACHE_TEST_BASHV GATE_CACHE_TEST_UNAME GATE_CACHE_TEST_TODAY GC_FOO
  LOGN=0
  # The gate programs live OUTSIDE the work tree and are found through PATH: an absolute word that exists is
  # refused by the subject (header: THE COMMAND LINE), so no case names them by path.
  PATH="$C/bin:$ORIG_PATH"; export PATH
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\necho out-line\necho err-line >&2\n' > "$C/bin/count.sh"
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\nexit "$1"\n' > "$C/bin/fail.sh"
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\n[ "$(cat "$LIE_FILE")" = good ]\n' > "$C/bin/lie.sh"
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\nsleep 0.4\n' > "$C/bin/slow.sh"
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\necho "7 ok, 0 failed"\necho "gate-count: 7"\n' > "$C/bin/counted.sh"
  export CV_FILE="$C/cv"
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\necho "gate-count: $(cat "$CV_FILE")"\n' > "$C/bin/flip.sh"
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\necho "no number here"\n' > "$C/bin/nocount.sh"
  printf '#!/bin/sh\ncat "$VER_FILE"\n' > "$C/bin/ver"
  printf '#!/bin/sh\nprintf "o1\\nno-nl"\nprintf "e1\\000e2\\n" >&2\nexit "${CHATTY_RC:-0}"\n' > "$C/bin/chatty.sh"
  # seen.sh keeps what its stdin held, ttygate.sh reads the controlling terminal (a gate that job control would stop)
  export SEEN_FILE="$C/seen" HADTTY="$C/hadtty"
  printf '#!/bin/sh\ncat > "$SEEN_FILE"\necho x >> "$COUNT_FILE"\n' > "$C/bin/seen.sh"
  printf '#!/bin/bash\necho x >> "$COUNT_FILE"\nif { : </dev/tty; } 2>/dev/null; then echo tty > "$HADTTY"; read -r -t 1 _ </dev/tty; fi\nexit 0\n' > "$C/bin/ttygate.sh"
  chmod +x "$C"/bin/*
  if [ ! -d "$T/tmpl/repo" ]; then # built once, copied per case
    mkdir -p "$T/tmpl/repo/src/deep" "$T/tmpl/repo/docs"; local TR="$T/tmpl/repo"
    printf 'alpha\n' > "$TR/src/a.txt"; printf 'alpha\n' > "$TR/src/b.txt"
    printf 'x\n' > "$TR/src/tool.sh"; printf 'doc\n' > "$TR/docs/other.txt"
    printf 'noise\n' > "$TR/src/junk.log"
    printf '.cache/\n*.log\n' > "$TR/.gitignore"
    ( cd "$TR" && git init -q . 2>/dev/null && git add -A && git commit -qm init )
  fi
  rm -rf -- "$R"; cp -R "$T/tmpl/repo" "$R"
}
RT=${GATE_SELFTEST_READ_T:-30} # seconds a case waits on a handshake read; a mutant run injects a short one, so a handshake that never comes is seen in seconds
capped() { perl -e 'alarm shift; exec @ARGV' "$@"; } # every run that could hang is under a hard cap (stdin is /dev/null: the cases run as background jobs)
g() { ( cd "${GCWD:-$R}" && capped "${GCAP:-60}" "$BASH_BIN" "${SUBJ:-$subject}" "$@" ) </dev/null >"$C/stdout" 2>"$C/stderr"; RC=$?; }
gin() { local in=$1; shift; ( cd "${GCWD:-$R}" && capped "${GCAP:-60}" "$BASH_BIN" "${SUBJ:-$subject}" "$@" ) <<< "$in" >"$C/stdout" 2>"$C/stderr"; RC=$?; } # the same as g, with a stdin text
gd() { g --name "${NAME:-n1}" --inputs src "$@" -- count.sh ${CARGS:-}; }
cnt() { local n=0 l; while IFS= read -r l; do n=$((n + 1)); done < "$CNT"; echo "$n"; }   # no process per call
outc() { # OUTC = outcomes logged since the last call
  local f=$CACHE/hits.log n=0 l o
  if [ ! -f "$f" ]; then OUTC=""; return; fi
  OUTC=""
  while IFS= read -r l; do
    n=$((n + 1)); [ "$n" -gt "$LOGN" ] || continue
    o=${l%%$'\t'*}; o=${o#gate-cache: }; OUTC="${OUTC:+$OUTC }$o"
  done < "$f"
  LOGN=$n
}
entries() { find "$CACHE" -maxdepth 1 -type f -name '[0-9a-f]*' 2>/dev/null | wc -l | tr -d ' '; }
entry_file() { find "$CACHE" -maxdepth 1 -type f -name '[0-9a-f]*' 2>/dev/null | head -1; }
dotfiles() { find "$CACHE" -maxdepth 1 -name '.*' ! -name . 2>/dev/null | wc -l | tr -d ' '; }
FAILS="" INFO=""
fail() { FAILS="$FAILS; $*"; }
eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]"; }
has() { case $2 in *"$3"*) ;; *) fail "$1: [$2] lacks [$3]" ;; esac; }
# run gd, expect: rc, executed? (count delta), outcomes
expect_miss() { local c; c=$(cnt); gd ${1+"$@"}; eq "$LBL rc" "$RC" 0; eq "$LBL executed" "$(cnt)" $((c + 1)); outc; eq "$LBL log" "$OUTC" "MISS STORE"; }
expect_hit() { local c; c=$(cnt); gd ${1+"$@"}; eq "$LBL rc" "$RC" 0; eq "$LBL not executed" "$(cnt)" "$c"; outc; eq "$LBL log" "$OUTC" "HIT"; }
prime() { LBL=prime; expect_miss; }

# ---- cases ------------------------------------------------------------------------
t_miss_then_hit() {
  gd; eq rc1 "$RC" 0; eq count1 "$(cnt)" 1; outc; eq log1 "$OUTC" "MISS STORE"
  eq stdout1 "$(<"$C/stdout")" "out-line"; eq stderr1 "$(<"$C/stderr")" "err-line"
  gd; eq rc2 "$RC" 0; eq count2 "$(cnt)" 1; outc; eq log2 "$OUTC" "HIT"
  local line; line=$(<"$C/stdout")
  [[ $line =~ $HIT_RE ]] || fail "hit line format: [$line]"
  eq "hit stdout lines" "$(wc -l < "$C/stdout" | tr -d ' ')" 1
  eq "hit stderr" "$(<"$C/stderr")" ""
}
# the case count a real run printed (`gate-count: N`, scripts/run-once.sh --quiet --count) is stored with the PASS and handed back on a HIT
t_count_replayed() {
  g --name cn --inputs src -- counted.sh; eq rc1 "$RC" 0; eq ran1 "$(cnt)" 1
  eq "stored count" "$(grep '^count=' "$(entry_file)")" "count=7"
  outc
  g --name cn --inputs src -- counted.sh; eq rc2 "$RC" 0; eq "not run again" "$(cnt)" 1; outc; eq log2 "$OUTC" "HIT"
  eq "hit lines" "$(wc -l < "$C/stdout" | tr -d ' ')" 2
  has "hit line 1" "$(sed -n 1p "$C/stdout")" "gate-cache: HIT cn: cached PASS"
  eq "hit line 2" "$(sed -n 2p "$C/stdout")" "gate-cache: COUNT 7"
}
# an entry written before counts existed (v1, no count line) is a MISS: the gate runs for real and stores a v2
t_v1_entry_miss() {
  g --name cn --inputs src -- counted.sh; local f; f=$(entry_file)
  sed -e 's/^gate-cache-entry v2/gate-cache-entry v1/' -e '/^count=/d' "$f" > "$f.new"; mv "$f.new" "$f"
  g --name cn --inputs src -- counted.sh; eq rc "$RC" 0; eq "ran for real" "$(cnt)" 2; outc; eq log "$OUTC" "MISS STORE MISS STORE"
  eq "rewritten as v2 with its count" "$(sed -n '1p;/^count=/p' "$f" | tr '\n' ' ')" "gate-cache-entry v2 count=7 "
  g --name cn --inputs src -- counted.sh; eq "then a HIT" "$(cnt)" 2; eq "with its count" "$(sed -n 2p "$C/stdout")" "gate-cache: COUNT 7"
}
# VERIFY compares the re-run's count with the stored one: a count that depends on an input the key does not cover (a locale, a tool, root) is
# not served for ever; the entry is deleted and the run fails once, loudly
t_count_verify_equal() {
  echo 7 > "$CV_FILE"; g --name cv --inputs src -- flip.sh; eq rc1 "$RC" 0; outc
  GATE_CACHE=verify g --name cv --inputs src -- flip.sh; eq "equal counts: rc" "$RC" 0; eq "re-ran" "$(cnt)" 2; outc; eq log "$OUTC" "VERIFY"
  eq "entry kept" "$(entries)" 1; has "the re-run's stdout is passed on" "$(<"$C/stdout")" "gate-count: 7"
}
t_count_verify_lie() {
  echo 7 > "$CV_FILE"; g --name cv --inputs src -- flip.sh; outc
  echo 9 > "$CV_FILE"
  GATE_CACHE=verify g --name cv --inputs src -- flip.sh; eq "differing count: rc" "$RC" 118; eq "re-ran" "$(cnt)" 2
  has "msg" "$(<"$C/stderr")" "cv: COUNT LIE: the count depends on an undeclared input (stored 7, re-run 9)"
  outc; has "log" "$OUTC" "LIE"
  # the re-run really executed the suite: its result REPLACES the lying entry in the same run, and the run is marked so the workflow saves the repair
  eq "entry replaced, not just deleted" "$(entries)" 1; eq "with the re-run's count" "$(grep '^count=' "$(entry_file)")" "count=9"
  [ -e "${CACHE%/}.lie" ] || fail "no lie marker beside the cache dir"
  g --name cv --inputs src -- flip.sh; eq "next run rc" "$RC" 0; eq "next run is a HIT, nothing runs" "$(cnt)" 2
  eq "with the new count" "$(sed -n 2p "$C/stdout")" "gate-cache: COUNT 9"
}
# a COUNTED gate (`--count` in its command) is cached only with a count: none printed = not stored; an entry with an empty count = a MISS
t_count_lie_readonly_no_marker() { # readonly never writes: no marker, no entry change
  echo 7 > "$CV_FILE"; g --name cv --inputs src -- flip.sh; echo 9 > "$CV_FILE"
  GATE_CACHE="readonly" g --name cv --inputs src -- flip.sh; eq "readonly serves the hit" "$(sed -n 2p "$C/stdout")" "gate-cache: COUNT 7"
  [ ! -e "${CACHE%/}.lie" ] || fail "readonly wrote a lie marker"
  eq "entry untouched" "$(grep '^count=' "$(entry_file)")" "count=7"
}
t_count_counted_empty() {
  g --name nc --inputs src -- nocount.sh --count; eq rc "$RC" 0; eq "not cached" "$(entries)" 0
  has "msg" "$(<"$C/stderr")" "nc: not cached — a counted gate printed no gate-count line"
  echo 7 > "$CV_FILE"; g --name cc --inputs src -- flip.sh --count; eq "stored" "$(entries)" 1
  local f; f=$(entry_file); sed 's/^count=.*/count=/' "$f" > "$f.new"; mv "$f.new" "$f"; outc
  g --name cc --inputs src -- flip.sh --count; eq "empty count: runs again" "$(cnt)" 3; outc; eq "log" "$OUTC" "MISS STORE"
  eq "restored with its count" "$(grep '^count=' "$(entry_file)")" "count=7"
  g --name cc --inputs src -- flip.sh --count; eq "then a HIT" "$(cnt)" 3
}
t_edit_one_byte() { prime; printf 'alphb\n' > "$R/src/a.txt"; ( cd "$R" && git add src/a.txt ); LBL=edited; expect_miss; }
t_new_untracked_file() { prime; printf 'new\n' > "$R/src/deep/new.txt"; LBL=new-file; expect_miss; LBL=again; expect_hit; }
t_delete_input() { prime; rm "$R/src/b.txt"; LBL=deleted; expect_miss; }
t_exec_bit() { prime; chmod +x "$R/src/a.txt"; LBL="chmod"; expect_miss; chmod -x "$R/src/a.txt"; LBL=back; expect_hit; }
t_unstaged_edit() { prime; printf 'alphc\n' > "$R/src/a.txt"; LBL=unstaged; expect_miss; }
t_change_outside_inputs() { prime; printf 'changed\n' > "$R/docs/other.txt"; LBL=outside; expect_hit; }
t_ignored_file_change() { prime; printf 'noise2\n' > "$R/src/junk.log"; LBL=ignored; expect_hit; }
t_different_name() { prime; NAME=other; LBL=name; expect_miss; }
t_different_argv() { prime; CARGS=extra; LBL=argv; expect_miss; }
t_tool_change() {
  LBL=t1; expect_miss --tool "$C/bin/ver"; LBL=t1b; expect_hit --tool "$C/bin/ver"
  printf '2.0\n' > "$VER_FILE"; LBL=t2; expect_miss --tool "$C/bin/ver"
  # a tool that cannot report its version refuses (exit 2, nothing run)
  local c; c=$(cnt); gd --tool "exit 9"; eq "bad tool rc" "$RC" 117; eq "bad tool ran" "$(cnt)" "$c"
  has "bad tool msg" "$(<"$C/stderr")" "--tool failed: exit 9"
}
t_epoch() { prime; GATE_CACHE_EPOCH=2; export GATE_CACHE_EPOCH; LBL=epoch2; expect_miss; unset GATE_CACHE_EPOCH; LBL=epoch1; expect_hit; }
t_self_change() {
  cp "$subject" "$C/s1.sh"; cp "$subject" "$C/s2.sh"; printf '# changed\n' >> "$C/s2.sh"
  SUBJ="$C/s1.sh"; LBL=copy; expect_miss
  SUBJ="$subject"; LBL=same-bytes-other-path; expect_hit
  SUBJ="$C/s2.sh"; LBL=modified; expect_miss
}
t_failing_not_cached() {
  local n c
  for n in 1 7; do
    c=$(cnt); g --name "f$n" --inputs src -- fail.sh "$n"; eq "rc $n" "$RC" "$n"
    eq "ran $n" "$(cnt)" $((c + 1)); outc; eq "log $n" "$OUTC" "MISS"
    g --name "f$n" --inputs src -- fail.sh "$n"; eq "rc again $n" "$RC" "$n"
    eq "ran again $n" "$(cnt)" $((c + 2)); outc; eq "log again $n" "$OUTC" "MISS"
  done
  eq "entries" "$(entries)" 0
  [ ! -e "${CACHE%/}.lie" ] || fail "an ordinary failing suite left a lie marker (the workflow would save the cache)"
}
# shellcheck disable=SC2120
gl() { g --name lie --inputs src "$@" -- lie.sh; }
t_undeclared_input_lie() {
  gl; eq first "$RC" 0; outc; eq log1 "$OUTC" "MISS STORE"
  printf 'bad' > "$LIE_FILE"
  gl; eq "KNOWN WEAKNESS: plain mode HITs over an undeclared input" "$RC" 0; eq "weak not run" "$(cnt)" 1
  outc; eq "weak log" "$OUTC" "HIT"
  GATE_CACHE=verify gl; eq "verify rc" "$RC" 118; eq "verify ran" "$(cnt)" 2
  has "verify msg" "$(<"$C/stderr")" "lie: CACHE LIE — cached PASS for key "
  has "verify msg2" "$(<"$C/stderr")" " but the command fails now; an input is undeclared"
  outc; eq "verify log" "$OUTC" "LIE"; eq "entry deleted" "$(entries)" 0
  [ -e "${CACHE%/}.lie" ] || fail "a PASS lie leaves no marker: the workflow would not save the bundle without the entry"
  gl; eq "after lie rc" "$RC" 1; eq "after lie ran" "$(cnt)" 3; outc; eq "after lie log" "$OUTC" "MISS"
}
t_verify_confirms() {
  prime; GATE_CACHE=verify gd; eq rc "$RC" 0; eq "re-ran on hit" "$(cnt)" 2; outc; eq log "$OUTC" "VERIFY"
  eq "entry kept" "$(entries)" 1; LBL=plain; expect_hit
}
t_no_cache() {
  prime; local c; c=$(cnt); gd --no-cache; eq rc "$RC" 0; eq ran "$(cnt)" $((c + 1)); outc; eq log "$OUTC" "BYPASS STORE"
  rm -rf -- "$CACHE"; LOGN=0; gd --no-cache; outc; eq "fresh log" "$OUTC" "BYPASS STORE"
  LBL=after-bypass; expect_hit
}
t_off_env() {
  GATE_CACHE=off gd; outc; eq log1 "$OUTC" "BYPASS STORE"
  GATE_CACHE=off gd; eq ran "$(cnt)" 2; outc; eq log2 "$OUTC" "BYPASS STORE"
  LBL=plain; expect_hit
}
t_readonly() {
  GATE_CACHE="readonly" gd; eq rc "$RC" 0; outc; eq log "$OUTC" "MISS"; eq "nothing written" "$(entries)" 0
  prime; c=$(cnt); GATE_CACHE="readonly" gd; eq "ro hit ran" "$(cnt)" "$c"; outc; eq "ro hit" "$OUTC" "HIT"
  printf 'alphd\n' > "$R/src/a.txt"; GATE_CACHE="readonly" gd; outc; eq "ro miss" "$OUTC" "MISS"
  eq "ro miss wrote nothing" "$(entries)" 1
}
t_inherited_ent() { # an `ent` in the CALLER's environment is not ours: cleanup must never remove the file it names
  printf 'victim\n' > "$C/victim"
  ent="$C/victim" GATE_CACHE="readonly" gd; eq rc "$RC" 0; outc; eq "the run was a plain readonly miss" "$OUTC" "MISS"
  [ -f "$C/victim" ] && eq "the file an inherited ent names survives" "$(<"$C/victim")" "victim" || fail "the file an inherited ent names was deleted"
}
t_zero_match() {
  g --name z --inputs nonexistent -- count.sh; eq rc1 "$RC" 117; eq ran1 "$(cnt)" 0
  has msg "$(<"$C/stderr")" "inputs matched nothing: refusing to cache over nothing"
  g --name z --inputs src --inputs nope -- count.sh; eq rc2 "$RC" 117; eq ran2 "$(cnt)" 0
  g --name z --inputs src/junk.log -- count.sh; eq "ignored-only rc" "$RC" 117; eq ran3 "$(cnt)" 0
  eq "entries" "$(entries)" 0
  # the set as a whole: every tracked file listed by the pathspec is gone from the tree
  rm -f "$R"/src/a.txt "$R"/src/b.txt "$R"/src/tool.sh
  g --name z --inputs src -- count.sh; eq "all-deleted rc" "$RC" 117; eq ran4 "$(cnt)" 0
  has "all-deleted msg" "$(<"$C/stderr")" "no matched file exists in the tree"
}
t_typo_pathspec() { # a pathspec that matches nothing is a refusal even with other inputs and implicit inputs
  printf '#!/bin/sh\necho x >> "$COUNT_FILE"\n' > "$R/src/c2.sh"
  local c; c=$(cnt)
  g --name ty --inputs srcc -- sh src/c2.sh; eq "typo + implicit input rc" "$RC" 117; eq ran1 "$(cnt)" "$c"
  has "msg names the pathspec" "$(<"$C/stderr")" "pathspec 'srcc'"
  g --name ty --inputs src --inputs srcc -- sh src/c2.sh; eq "typo second rc" "$RC" 117; eq ran2 "$(cnt)" "$c"
  g --name ty --inputs srcc --inputs src -- sh src/c2.sh; eq "typo first rc" "$RC" 117; eq ran3 "$(cnt)" "$c"
  eq "nothing cached" "$(entries)" 0
  # controls: the right spelling runs; an exclusion need not match anything
  g --name ty --inputs src -- sh src/c2.sh; eq "control rc" "$RC" 0; eq "control ran" "$(cnt)" $((c + 1))
  g --name ty2 --inputs src --inputs ':(exclude)src/nothing-here' -- sh src/c2.sh; eq "exclusion control rc" "$RC" 0
  g --name ty3 --inputs src --inputs ':!src/deep' -- sh src/c2.sh; eq "short exclusion control rc" "$RC" 0
}
t_usage() {
  g --name x -- count.sh; eq no-inputs "$RC" 117
  g --inputs src -- count.sh; eq no-name "$RC" 117
  g --name x --inputs src; eq no-dashdash "$RC" 117
  g --name x --inputs src --; eq no-command "$RC" 117
  g --name x --inputs src --bogus -- count.sh; eq bogus-flag "$RC" 117
  g --name 'a b' --inputs src -- count.sh; eq bad-name "$RC" 117
  g --name x --inputs src --env 'A-B' -- count.sh; eq bad-env-name "$RC" 117
  GATE_CACHE=bogus gd; eq bad-mode "$RC" 117; has bad-mode-msg "$(<"$C/stderr")" "GATE_CACHE must be on|off|readonly|verify"
  eq "nothing ran" "$(cnt)" 0
}
# one corruption per line of the entry: each must be a MISS (which rewrites a good entry)
corrupt_each() { # sed-expression;L:label ...
  prime; local f e c t; f=$(entry_file)
  for e in "$@"; do
    sed "${e%;L:*}" "$f" > "$f.new"; mv "$f.new" "$f"; LBL="corrupt-${e##*;L:}"; expect_miss
  done
  LBL=healed; expect_hit
  t=$(dotfiles); eq "no temp files" "$t" 0; c=$(entries); eq "one entry" "$c" 1
}
t_corrupt_entry() { corrupt_each 's/^name=.*/name=zzz/;L:name' 's/^rc=0/rc=1/;L:rc' 's/^key=..../key=dead/;L:key' '$s/.*/--- ends/;L:end' 's/^timestamp=.*/timestamp=yesterday/;L:ts'; }
t_corrupt_entry_b() { corrupt_each 's/^gate-cache-entry v2/gate-cache-entry v9/;L:hdr' 's/^count=.*/count=abc/;L:count' 's/^commit=.*/commit=zzz/;L:commit' 's/^duration=.*/duration=abc/;L:dur' 's/^output_sha256=.*/output_sha256=xyz/;L:sha' 's/^--- last 20 lines/--- last 21 lines/;L:l20'; }
t_corrupt_entry_c() { # a too-long entry, a truncated one, an empty one
  prime; local f n; f=$(entry_file)
  { head -n 11 "$f"; n=0; while [ "$n" -lt 60 ]; do echo '| pad'; n=$((n + 1)); done; tail -n 1 "$f"; } > "$f.new"; mv "$f.new" "$f"; LBL=toomany; expect_miss
  head -c 60 "$f" > "$f.new"; mv "$f.new" "$f"; LBL=truncated; expect_miss
  : > "$f"; LBL=empty; expect_miss
  LBL=healed; expect_hit
}
t_concurrent() {
  local p1 p2 round i pids
  ( cd "$R" && "$BASH_BIN" "$subject" --name c --inputs src -- slow.sh >"$C/o1" 2>&1 ) & p1=$!
  ( cd "$R" && "$BASH_BIN" "$subject" --name c --inputs src -- slow.sh >"$C/o2" 2>&1 ) & p2=$!
  wait "$p1"; eq rc1 "$?" 0; wait "$p2"; eq rc2 "$?" 0
  [ "$(cnt)" -le 2 ] && [ "$(cnt)" -ge 1 ] || fail "ran $(cnt) times, want 1 or 2"
  g --name c --inputs src -- slow.sh; eq "valid entry hits" "$RC" 0; outc; has "then hit" "$OUTC" "HIT"
  eq "one entry" "$(entries)" 1
  for round in 1 2; do
    printf 'r%s\n' "$round" > "$R/src/a.txt"; pids=""
    for i in 1 2 3 4; do
      ( cd "$R" && "$BASH_BIN" "$subject" --name q --inputs src -- count.sh >/dev/null 2>&1 ) & pids="$pids $!"
    done
    for i in $pids; do wait "$i" || fail "round $round: a racer failed"; done
  done
  g --name q --inputs src -- count.sh; eq "stress hit rc" "$RC" 0; outc; has "stress then hit" "$OUTC" "HIT"
  eq "no temp files left" "$(dotfiles)" 0
}
t_subdir_default_dir() {
  unset GATE_CACHE_DIR; GCWD="$R/src/deep"
  local want; want=$(cd "$R" && pwd -P)
  g --name sd --inputs src -- sh -c pwd; eq rc "$RC" 0; eq "runs from the repo root" "$(<"$C/stdout")" "$want"
  g --name sd --inputs src -- sh -c pwd; has "hit from subdir" "$(<"$C/stdout")" "sd: cached PASS"
  [ ! -e "$R/.cache" ] || fail "cache written inside the work tree"
  [ ! -e "$R/src/deep/.cache" ] || fail "cache written under the subdirectory"
  local d; d=$(find "$C/xdg/gate-run-cached" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)
  [ -f "$d/hits.log" ] || fail "default cache dir not under XDG_CACHE_HOME/gate-run-cached/<name>-<hash>"
  case ${d##*/} in repo-????????????????) ;; *) fail "default dir name [${d##*/}] is not <top-level name>-<16 hex>" ;; esac
}
t_outside_git() {
  mkdir -p "$C/nogit"; GCWD="$C/nogit"; export GIT_CEILING_DIRECTORIES="$T"
  g --name o --inputs src -- count.sh; unset GIT_CEILING_DIRECTORIES
  eq rc "$RC" 117; has msg "$(<"$C/stderr")" "not inside a git work tree"; eq ran "$(cnt)" 0
}
t_symlink_input() {
  mkdir -p "$R/shared"; printf 't1\n' > "$R/shared/target.txt"; printf 't2\n' > "$R/shared/other.txt"
  ln -s ../shared/target.txt "$R/src/link"
  LBL="link"; expect_miss; LBL=link-hit; expect_hit
  printf 't1-edited\n' > "$R/shared/target.txt"; LBL=target-edited; expect_miss
  printf 't1-edited\n' > "$R/shared/other.txt"; ln -sfn ../shared/other.txt "$R/src/link"; LBL=retargeted; expect_miss
  ln -sfn ../shared/missing.txt "$R/src/link"; LBL=dangling
  local c; c=$(cnt); gd; eq "dangling rc (fail closed)" "$RC" 117; eq "dangling ran" "$(cnt)" "$c"
  has "dangling names the path" "$(<"$C/stderr")" "src/link"
}
t_odd_paths() {
  mkdir -p "$R/-lead"; printf 's\n' > "$R/src/with space.txt"; printf 'd\n' > "$R/src/-dash.txt"; printf 'l\n' > "$R/-lead/x.txt"
  local c
  odd() { c=$(cnt); g --name odd --inputs src --inputs -lead -- count.sh; eq "$LBL rc" "$RC" 0; }
  LBL=first; odd; eq "$LBL ran" "$(cnt)" $((c + 1))
  LBL=hit; odd; eq "$LBL ran" "$(cnt)" "$c"
  printf 's2\n' > "$R/src/with space.txt"; LBL=space; odd; eq "$LBL ran" "$(cnt)" $((c + 1))
  printf 'd2\n' > "$R/src/-dash.txt"; LBL=dash; odd; eq "$LBL ran" "$(cnt)" $((c + 1))
  printf 'l2\n' > "$R/-lead/x.txt"; LBL=lead; odd; eq "$LBL ran" "$(cnt)" $((c + 1))
}
# counting wrappers: every external process the subject starts appends a line
mkwrappers() { # dir log tool...
  local d=$1 log=$2 t real; shift 2
  mkdir -p "$d"
  for t in "$@"; do
    real=$(command -v "$t") || continue
    case $real in /*) ;; *) continue ;; esac
    printf '#!/bin/sh\necho %s >> "${FORKLOG:-%s}"\nexec "%s" "$@"\n' "$t" "$log" "$real" > "$d/$t"
    chmod +x "$d/$t"
  done
}
# `cat` is not counted: the entry's output digest reads the capture with it (a constant number, header COST).
SUBJECT_TOOLS="git xargs sort stat shasum sha256sum awk uname date head tail tr sed grep mkdir mktemp mkfifo mv rm bash wc cut dirname basename perl env readlink kill"
fork_run() { # dir-of-repo cache [argv words...] -> prints the process count for one run
  local repo=$1 cache=$2 wl; shift 2
  wl=$(mktemp "$C/forks.XXXXXX")   # a fresh log per run
  ( cd "$repo" && FORKLOG="$wl" GATE_CACHE_DIR="$cache" PATH="$C/wrap:$PATH" "$BASH_BIN" "$subject" --name fk --inputs src -- sh -c : _ "$@" ) >/dev/null 2>&1
  wc -l < "$wl" | tr -d ' '
}
t_fork_count() {
  mkwrappers "$C/wrap" "$C/forks.log" $SUBJECT_TOOLS
  local i m20 h20 m200 h200 w0 w1 w200 words=() big="$C/big"
  for i in $(seq 1 20); do printf 'f%s\n' "$i" > "$R/src/deep/f$i.txt"; done
  ( cd "$R" && git add -A )
  m20=$(fork_run "$R" "$C/c20"); h20=$(fork_run "$R" "$C/c20")
  mkdir -p "$big/src"; ( cd "$big" && git init -q . 2>/dev/null )
  for i in $(seq 1 200); do printf 'f%s\n' "$i" > "$big/src/f$i.txt"; words+=("src/f$i.txt"); done
  ( cd "$big" && git add -A && git commit -qm big )
  m200=$(fork_run "$big" "$C/c200"); h200=$(fork_run "$big" "$C/c200")
  INFO="processes: 20 files miss=$m20 hit=$h20; 200 files miss=$m200 hit=$h200"
  eq "miss count independent of file count" "$m200" "$m20"
  eq "hit count independent of file count" "$h200" "$h20"
  [ "$m200" -le 60 ] || fail "miss started $m200 processes (> 60)"
  [ "$h200" -le 40 ] || fail "hit started $h200 processes (> 40)"
  [ "$h200" -gt 0 ] || fail "counting wrappers saw nothing: the probe is vacuous"
  # argv path words (accepted: covered files) are checked with builtins: 0, 1 and 200 words cost the same
  w0=$h200; w1=$(fork_run "$big" "$C/c200" src/f1.txt); w1=$(fork_run "$big" "$C/c200" src/f1.txt); w200=$(fork_run "$big" "$C/c200" ${words[@]+"${words[@]}"}); w200=$(fork_run "$big" "$C/c200" ${words[@]+"${words[@]}"})
  INFO="$INFO; hit with 0 / 1 / 200 argv path words: $w0 / $w1 / $w200"
  eq "1 argv path word costs no process" "$w1" "$w0"
  eq "200 argv path words cost the same processes as 1" "$w200" "$w1"
}
t_sha256sum_fallback() {
  prime; local c d="$C/nosha" real
  mkwrappers "$d" "$C/unused.log" git xargs sort stat awk uname date head tail tr sed cat grep mkdir mktemp mkfifo tee mv rm bash wc cut perl
  real=$(command -v shasum)
  printf '#!/bin/sh\nexec "%s" -a 256 "$@"\n' "$real" > "$d/sha256sum"; chmod +x "$d/sha256sum"
  c=$(cnt); ( cd "$R" && PATH="$d:$C/bin" "$BASH_BIN" "$subject" --name n1 --inputs src -- count.sh ) >"$C/stdout" 2>"$C/stderr"; RC=$?
  eq "sha256sum rc" "$RC" 0; eq "same key, so a HIT" "$(cnt)" "$c"; has "sha256sum hit" "$(<"$C/stdout")" "n1: cached PASS"
  rm -f "$d/sha256sum"; mkwrappers "$d" "$C/unused.log" shasum   # the other hasher alone (the only one on macOS): the same key
  ( cd "$R" && PATH="$d:$C/bin" "$BASH_BIN" "$subject" --name n1 --inputs src -- count.sh ) >"$C/stdout" 2>"$C/stderr"; RC=$?
  eq "shasum rc" "$RC" 0; eq "shasum: same key, so a HIT" "$(cnt)" "$c"; has "shasum hit" "$(<"$C/stdout")" "n1: cached PASS"
  rm -f "$d/shasum"
  ( cd "$R" && PATH="$d:$C/bin" "$BASH_BIN" "$subject" --name n1 --inputs src -- count.sh ) >"$C/stdout" 2>"$C/stderr"; RC=$?
  eq "no hasher rc" "$RC" 117; has "no hasher msg" "$(<"$C/stderr")" "neither sha256sum nor shasum"
}
t_explain() {
  prime; local c k; c=$(cnt)
  rm -rf -- "$C/cache2"; GATE_CACHE_DIR="$C/cache2" gd --explain; eq rc "$RC" 119; eq "ran nothing" "$(cnt)" "$c"
  [ ! -e "$C/cache2" ] || fail "--explain created the cache dir"
  k=$(sed -n 's/^key //p' "$C/stdout" | head -1)
  [[ $k =~ ^[0-9a-f]{64}$ ]] || fail "no key line: [$k]"
  has file-a "$(<"$C/stdout")" "  src/a.txt"; has file-b "$(<"$C/stdout")" "  src/b.txt"
  [[ $(grep -c '^[0-9a-f]\{64\}  src/' "$C/stdout") -eq 3 ]] || fail "explain lacks per-file hashes"
  gd; has hit "$(<"$C/stdout")" "(key ${k:0:12})"
}
t_passthrough() {
  chatty.sh >"$C/d_out" 2>"$C/d_err"
  g --name p --inputs src -- chatty.sh; eq rc "$RC" 0
  cmp -s "$C/d_out" "$C/stdout" || fail "stdout differs from a direct run"
  cmp -s "$C/d_err" "$C/stderr" || fail "stderr differs from a direct run"
  CHATTY_RC=5 chatty.sh >"$C/d_out" 2>"$C/d_err"
  CHATTY_RC=5 g --name p5 --inputs src -- chatty.sh; eq "rc 5" "$RC" 5
  cmp -s "$C/d_out" "$C/stdout" || fail "stdout differs (rc 5)"
  cmp -s "$C/d_err" "$C/stderr" || fail "stderr differs (rc 5)"
  eq entries "$(entries)" 1
}
t_signal_not_cached() {
  local i
  for i in 1 2; do
    g --name sig --inputs src -- sh -c 'echo x >> "$COUNT_FILE"; kill -TERM $$'
    [ "$RC" -gt 128 ] || fail "signal run $i exit $RC, want > 128"
  done
  eq ran "$(cnt)" 2; eq entries "$(entries)" 0; outc; eq log "$OUTC" "MISS MISS"
}
t_inputs_change_during_run() {
  g --name mod --inputs src -- sh -c 'echo x >> "$COUNT_FILE"; echo more >> src/a.txt'
  eq rc "$RC" 0; has msg "$(<"$C/stderr")" "inputs changed while the command ran"
  eq entries "$(entries)" 0; outc; eq log "$OUTC" "MISS"
}
t_cache_dir_not_an_input() { # an in-tree (ignored) cache dir is not an input, and the tree stays clean
  mkdir -p "$C/plain"; ( cd "$C/plain" && git init -q . 2>/dev/null && printf '.cache/\n' > .gitignore && printf 'a\n' > f.txt && git add f.txt .gitignore && git commit -qm i )
  GATE_CACHE_DIR=".cache/gates"; export GATE_CACHE_DIR; GCWD="$C/plain"
  g --name cd --inputs . -- sh -c 'echo x >> "$COUNT_FILE"'; eq rc1 "$RC" 0
  g --name cd --inputs . -- sh -c 'echo x >> "$COUNT_FILE"'; has hit "$(<"$C/stdout")" "cd: cached PASS"; eq ran "$(cnt)" 1
  [ -f "$C/plain/.cache/gates/hits.log" ] || fail "the log does not live with the in-tree cache"
  eq "git sees a clean tree" "$(cd "$C/plain" && git status --porcelain)" ""
}

# ---- finding 1, 7: fail closed on what cannot be hashed --------------------------
t_symlink_dir() { # a symlink to a DIRECTORY is refused (it used to be keyed by its target path only)
  mkdir -p "$C/ext/d"; printf 'ok' > "$C/ext/d/verdict"; ln -s "$C/ext/d" "$R/src/dirlink"
  local c; c=$(cnt); gd; eq "dirlink rc" "$RC" 117; eq "dirlink ran" "$(cnt)" "$c"
  has "msg names the path" "$(<"$C/stderr")" "src/dirlink"; eq entries "$(entries)" 0
  printf 'bad' > "$C/ext/d/verdict"; gd; eq "still refused after the target changed" "$RC" 117; eq "ran after" "$(cnt)" "$c"
  rm "$R/src/dirlink"; ln -s "$C/ext/d/verdict" "$R/src/dirlink"; LBL=filelink-control; expect_miss
}
t_nested_repo() { # an untracked nested repository (a directory entry in the listing) is refused
  mkdir -p "$R/src/nested"; ( cd "$R/src/nested" && git init -q . 2>/dev/null && printf 'x\n' > f && git add f && git commit -qm n )
  local c; c=$(cnt); gd; eq rc "$RC" 117; eq ran "$(cnt)" "$c"; has msg "$(<"$C/stderr")" "src/nested"
}
t_unreadable() { # an unreadable file used to stay in the meta and vanish from the content
  if [ "$(id -u)" = 0 ]; then INFO="skipped: root reads everything"; return; fi
  prime; chmod 000 "$R/src/b.txt"
  # a file system that does not enforce mode bits (a host directory bind-mounted into a container) leaves the file readable: nothing is unreadable there
  if ( : < "$R/src/b.txt" ) 2>/dev/null; then chmod 644 "$R/src/b.txt"; INFO="skipped: this file system does not enforce chmod 000 here"; return; fi # MUT:permprobe
  local c; c=$(cnt); gd; eq rc "$RC" 117; eq ran "$(cnt)" "$c"; has msg "$(<"$C/stderr")" "src/b.txt"
  chmod 644 "$R/src/b.txt"; LBL=readable-again; expect_hit
}

# ---- finding 2: submodules are refused --------------------------------------------
# the case does not depend on WHERE the scratch lives: with TMPDIR inside the checkout it gives the same verdict (it failed on a bind-mounted tree because mode bits
# were not enforced there, never because of the location; this keeps both facts pinned)
t_unreadable_intree() {
  # inside the checkout but invisible to `git status` and to run-once's tree identity: .evidence/ is the tooling's own (ignored/dropped) directory
  local top d out rc made=0; top=$(cd "$here/../.." && pwd)
  [ -d "$top/.evidence" ] || made=1
  d="$top/.evidence/grc-tmpdir-probe.$$"; PROBE_D=$d
  mkdir -p "$d"
  out=$(TMPDIR="$d" GATE_SELFTEST_ONLY=unreadable capped 100 "$BASH_BIN" "$SELF" 2>&1 </dev/null); rc=$?
  rm -rf -- "$d"; PROBE_D=""; [ "$made" = 0 ] || rmdir "$top/.evidence" 2>/dev/null || :
  eq "in-tree TMPDIR: the unreadable case passes (rc)" "$rc" 0
}
t_submodule() {
  local c; c=$(cnt)
  ( cd "$R" && git update-index --add --cacheinfo "160000,1111111111111111111111111111111111111111,src/vendor" && git commit -qm sub )
  gd; eq "gitlink, directory absent: rc" "$RC" 117; eq "ran" "$(cnt)" "$c"
  has msg "$(<"$C/stderr")" "src/vendor"; has msg2 "$(<"$C/stderr")" "submodule"
  mkdir -p "$R/src/vendor"; printf 'x' > "$R/src/vendor/f"; gd; eq "gitlink, directory present: rc" "$RC" 117
  ( cd "$R" && git update-index --cacheinfo "160000,2222222222222222222222222222222222222222,src/vendor" )
  gd; eq "after a bump: rc" "$RC" 117; eq "ran after" "$(cnt)" "$c"
  g --name n1 --inputs 'src/*.txt' -- count.sh; eq "pathspec that does not match it: rc" "$RC" 0
}

# ---- finding 3: where the cache lives -----------------------------------------------
forge() { # dir name key -> a well-formed rc=0 entry
  mkdir -p "$1"; chmod 700 "$1"
  printf 'gate-cache-entry v2\nname=%s\nkey=%s\nrc=0\ncommit=nocommit\ntimestamp=2026-01-01T00:00:00Z\nduration=5\noutput_sha256=%064d\ncount=\n--- last 20 lines\n--- end\n' "$2" "$3" 0 > "$1/$3"
}
forged_key() { # name -> the key of `fail.sh 1` over src (a gate that always fails), via --explain
  GATE_CACHE_DIR="$C/keydir" g --name "$1" --inputs src --explain -- fail.sh 1
  sed -n 's/^key //p' "$C/stdout" | head -1
}
t_cache_default_outside() {
  unset GATE_CACHE_DIR
  g --name d --inputs src -- sh -c 'echo x >> "$COUNT_FILE"'; eq rc "$RC" 0
  [ ! -e "$R/.cache" ] || fail "cache written inside the work tree"
  eq "tree is clean even with ignored files shown" "$(cd "$R" && git status --porcelain --ignored | grep -v 'src/junk.log')" ""
  local d; d=$(find "$C/xdg/gate-run-cached" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)
  [ -f "$d/hits.log" ] || fail "default cache dir not under XDG_CACHE_HOME/gate-run-cached/<name>-<hash>"
  { [ -n "$d" ] && [ -n "$(find "$d" -maxdepth 0 -perm 700)" ]; } || fail "cache dir is not 0700"
  # no XDG_CACHE_HOME: $HOME/.cache
  ( cd "$R" && env -u XDG_CACHE_HOME -u GATE_CACHE_DIR HOME="$C/home" "$BASH_BIN" "$subject" --name d --inputs src -- sh -c 'echo x >> "$COUNT_FILE"' ) >/dev/null 2>&1
  [ -n "$(find "$C/home/.cache/gate-run-cached" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)" ] || fail "no \$HOME/.cache fallback"
  # the repository path is its identity: a copy gets its own directory and inherits nothing
  cp -R "$R" "$C/clone"; g_clone() { ( cd "$C/clone" && "$BASH_BIN" "$subject" --name d --inputs src -- sh -c 'echo x >> "$COUNT_FILE"' ) >"$C/stdout" 2>"$C/stderr"; RC=$?; }
  g_clone; eq "clone rc" "$RC" 0; case $(<"$C/stdout") in *cached*) fail "a clone replayed the original's entry" ;; esac
  eq "two directories" "$(find "$C/xdg/gate-run-cached" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')" 2
  # neither HOME nor XDG_CACHE_HOME: refuse
  ( cd "$R" && env -u XDG_CACHE_HOME -u GATE_CACHE_DIR -u HOME "$BASH_BIN" "$subject" --name d --inputs src -- sh -c : ) >"$C/stdout" 2>"$C/stderr"; eq "no home rc" "$?" 116
}
t_cache_intree_refused() {
  local k c; printf '*.log\n' > "$R/.gitignore"          # .cache is NOT ignored here
  k=$(forged_key f)
  forge "$C/trusted" f "$k"; GATE_CACHE_DIR="$C/trusted" g --name f --inputs src -- fail.sh 1
  has "control: the forged entry is accepted in a trusted place" "$(<"$C/stdout")" "f: cached PASS"
  forge "$R/.cache/gates" f "$k"; GATE_CACHE_DIR=".cache/gates"; export GATE_CACHE_DIR
  c=$(cnt); g --name f --inputs src -- fail.sh 1
  eq "in-tree unignored: refused" "$RC" 116; eq "not read, not run" "$(cnt)" "$c"; has msg "$(<"$C/stderr")" "not ignored"
  g --name f --inputs src --explain -- fail.sh 1; eq "explain refuses too" "$RC" 116
  # ignored but TRACKED (a committed entry replayed from a clone): refused
  printf '.cache/\n*.log\n' > "$R/.gitignore"; ( cd "$R" && git add -f .cache/gates && git add .gitignore && git commit -qm forged )
  g --name f --inputs src -- fail.sh 1
  eq "committed entry: refused" "$RC" 116; eq "still not run" "$(cnt)" "$c"; has msg2 "$(<"$C/stderr")" "tracks"
  # the log inside the work tree must be ignored too
  unset GATE_CACHE_DIR; GATE_CACHE_LOG="visible-hits.txt" gd; eq "in-tree unignored log: refused" "$RC" 116
  GATE_CACHE_LOG="ok-hits.log" gd; eq "in-tree ignored log: fine" "$RC" 0
}
t_cache_intree_ignored_ok() {
  GATE_CACHE_DIR=".cache/gates"; export GATE_CACHE_DIR; CACHE="$R/.cache/gates"
  LBL=intree; expect_miss; LBL=intree-hit; expect_hit
  [ -f "$R/.cache/gates/hits.log" ] || fail "log not with the cache"
  eq "tree clean" "$(cd "$R" && git status --porcelain)" ""
}
t_cache_symlink_refused() {
  local k c; k=$(forged_key f); forge "$C/real" f "$k"; ln -s "$C/real" "$C/linkcache"
  c=$(cnt); GATE_CACHE_DIR="$C/linkcache" g --name f --inputs src -- fail.sh 1
  eq "symlinked dir: refused" "$RC" 116; eq "forged entry behind it never read" "$(cnt)" "$c"; has msg "$(<"$C/stderr")" "symlink"
  # a symlinked COMPONENT of the default directory
  unset GATE_CACHE_DIR; gd; eq "default dir created" "$RC" 0
  mv "$C/xdg/gate-run-cached" "$C/xdg-real"; ln -s "$C/xdg-real" "$C/xdg/gate-run-cached"; c=$(cnt)
  gd; eq "symlinked parent: refused" "$RC" 116; eq "not run" "$(cnt)" "$c"
}
t_cache_perm_refused() {
  local m c
  prime; c=$(cnt)
  for m in 770 707 777 775 757; do
    chmod "$m" "$CACHE"; gd; eq "mode $m rc" "$RC" 116; eq "mode $m ran" "$(cnt)" "$c"
  done
  chmod 755 "$CACHE"; LBL=mode755; expect_hit
  chmod 700 "$CACHE"; LBL=mode700; expect_hit
  # a group-writable PARENT below the cache root
  unset GATE_CACHE_DIR; gd; eq "default rc" "$RC" 0; chmod 775 "$C/xdg/gate-run-cached"; c=$(cnt)
  gd; eq "writable parent rc" "$RC" 116; eq "writable parent ran" "$(cnt)" "$c"; has msg "$(<"$C/stderr")" "writable by group or others"
  chmod 700 "$C/xdg/gate-run-cached"; gd; has "parent fixed: hit" "$(<"$C/stdout")" "cached PASS"
}

# ---- finding 5: environment and the clock ---------------------------------------------
t_env_declared() {
  LBL=plain; expect_miss
  GC_FOO=zzz; export GC_FOO; LBL=undeclared-change-still-hits; expect_hit
  GC_FOO=a; LBL=a; expect_miss --env GC_FOO; LBL="a-again"; expect_hit --env GC_FOO
  GC_FOO=b; LBL=b; expect_miss --env GC_FOO
  GC_FOO=""; LBL=empty; expect_miss --env GC_FOO
  unset GC_FOO; LBL="unset-var"; expect_miss --env GC_FOO; LBL=unset-again; expect_hit --env GC_FOO
  GC_FOO=topsecretvalue; export GC_FOO; g --name n1 --inputs src --env GC_FOO --explain -- count.sh
  case $(<"$C/stdout")$(<"$C/stderr") in *topsecretvalue*) fail "the value was printed" ;; esac
  has "explain names it" "$(<"$C/stdout")" "env GC_FOO set"
}
t_volatile_daily() {
  GATE_CACHE_TEST_TODAY=day1; export GATE_CACHE_TEST_TODAY
  LBL=day1; expect_miss --volatile-daily; LBL=day1-again; expect_hit --volatile-daily
  GATE_CACHE_TEST_TODAY=day2; LBL=day2; expect_miss --volatile-daily
  LBL=plain; expect_miss; GATE_CACHE_TEST_TODAY=day3; LBL=plain-ignores-the-date; expect_hit
  unset GATE_CACHE_TEST_TODAY
  # the REAL date is in the key too: a fake `date` on PATH (no system clock change)
  mkdir -p "$C/fakedate"
  printf '#!/bin/sh\ncase "$*" in *+%%Y-%%m-%%d) echo "$FAKE_DAY"; exit 0 ;; esac\nexec "$REAL_DATE" "$@"\n' > "$C/fakedate/date"; chmod +x "$C/fakedate/date"
  export REAL_DATE; REAL_DATE=$(command -v date)
  FAKE_DAY=2000-01-01 PATH="$C/fakedate:$PATH" expect_miss --volatile-daily
  FAKE_DAY=2000-01-01 PATH="$C/fakedate:$PATH" LBL=same-day expect_hit --volatile-daily
  FAKE_DAY=2000-01-02 PATH="$C/fakedate:$PATH" LBL=next-day expect_miss --volatile-daily
}

# ---- finding 8: every key section moves the key (test seams only ADD) ---------------------
seam_case() { # VAR value: set -> a new key; the same value -> a hit; unset -> the ORIGINAL entry (a seam cannot forge it)
  # and a run under a seam never looks like a normal one: log line, HIT line and --explain all say so
  prime; export "$1=$2"; LBL="$1 set"; expect_miss
  has "$1 log line says so" "$(tail -n 1 "$CACHE/hits.log")" "${TAB}test-seams=$1"
  case $(head -n 1 "$CACHE/hits.log") in *test-seams*) fail "$1: the normal run's log line carries the seam field" ;; esac
  LBL="$1 same"; expect_hit
  has "$1 HIT line says so" "$(<"$C/stdout")" " [TEST SEAM: $1]"
  gd --explain; has "$1 explain says so" "$(<"$C/stdout")" "test-seams $1"
  unset "$1"; LBL="$1 unset"; expect_hit
  case $(<"$C/stdout") in *"TEST SEAM"*) fail "$1: a normal HIT line carries the seam marker" ;; esac
  gd --explain; case $(<"$C/stdout") in *test-seams*) fail "$1: a normal --explain carries the seam line" ;; esac
}
t_seam_format() { seam_case GATE_CACHE_TEST_FORMAT x; }
t_seam_bashv() { seam_case GATE_CACHE_TEST_BASHV x; }
t_seam_uname() { seam_case GATE_CACHE_TEST_UNAME x; }
t_atomic_publish() { # an entry replaces the old file by rename: a reader of the old inode never sees a half-written one
  prime; local f; f=$(entry_file)
  ln "$f" "$C/held"; printf 'garbage\n' >> "$f"; cp "$C/held" "$C/garbage-copy"
  LBL=healed; expect_miss
  cmp -s "$C/held" "$C/garbage-copy" || fail "the old entry was rewritten in place instead of replaced by rename"
  LBL=hit; expect_hit
}

# ---- finding 6, 9: exit codes, announcement format ----------------------------------------
t_exit_codes() {
  local n
  for n in 2 3; do g --name "e$n" --inputs src -- fail.sh "$n"; eq "gate exit $n passed through" "$RC" "$n"; done
  g --name e0 --inputs src -- count.sh; eq "gate 0" "$RC" 0
  g --name x --inputs nope -- count.sh; eq "refusal" "$RC" 117; has "refusal prefix" "$(<"$C/stderr")" "gate-run-cached: "
  gd --explain; eq "explain" "$RC" 119
  GATE_CACHE_DIR="a/../b" gd; eq "a location refusal is 116" "$RC" 116; has "location refusal prefix" "$(<"$C/stderr")" "gate-run-cached: "
  [ "$RC" -ne 117 ] || fail "a location refusal collapsed into the any-other-refusal code"
  g --help; eq "help" "$RC" 119
  for n in 116 117 118 119; do has "help documents $n" "$(<"$C/stdout")$(<"$C/stderr")" "$n"; done
  [ "$RC" -ne 0 ] || fail "--help exits 0"
}
t_log_format() {
  local l n=0 re; re=$'^gate-cache: (HIT|MISS|STORE|BYPASS)\t[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\tn1\t[0-9a-f]{64}\t[0-9]+$'
  gd; gd; grep -q '^gate-cache: HIT ' "$C/stdout" || fail "HIT not announced with the fixed prefix on stdout"
  gd --no-cache
  while IFS= read -r l; do n=$((n + 1)); [[ $l =~ $re ]] || fail "log line $n off format: [$l]"; done < "$CACHE/hits.log"
  eq "log lines" "$n" 5
  eq "outcomes" "$(awk -F'\t' '{printf "%s ", $1}' "$CACHE/hits.log")" "gate-cache: MISS gate-cache: STORE gate-cache: HIT gate-cache: BYPASS gate-cache: STORE "
  rm -rf "$CACHE"; gd; ! grep -q 'gate-cache:' "$C/stdout" || fail "a MISS announced itself on stdout (the gate's output must pass through untouched)"
}

# ---- review round 2: argv words, cache location, counts, seams ---------------------------
# aw: a gate that names its extra argv words (the words are what is under test); AC = executions so far
aw() { AC=$(cnt); g --name aw --inputs src -- sh -c 'echo x >> "$COUNT_FILE"' _ "$@"; }
REFUSED_TAIL="add --inputs <path> so the file is keyed, or pass the argument through sh -c '...' together with explicit --inputs for what the gate reads"
# refused WORD REASON-FRAGMENT: rc 117, nothing ran, the message names the word, the reason and both ways out
refused() {
  local w=$1 why=$2 c; c=$(cnt)
  aw "$w"; eq "[$w] rc" "$RC" 117; eq "[$w] ran" "$(cnt)" "$c"
  has "[$w] names the word" "$(<"$C/stderr")" "argv word '${w//$NLC/\\n}'"; has "[$w] reason" "$(<"$C/stderr")" "$why"
  has "[$w] ways out" "$(<"$C/stderr")" "$REFUSED_TAIL"; eq "[$w] nothing stored" "$(entries)" 0
}
# accepted WORD: runs, is stored, and an edit of the word's file is a MISS
t_argv_covered() { # a word that is exactly a hashed file is accepted and keyed (the key holds the file, not the word's spelling)
  aw src/a.txt; eq "miss rc" "$RC" 0; eq "miss ran" "$(cnt)" $((AC + 1)); outc; eq "miss log" "$OUTC" "MISS STORE"
  aw src/a.txt; eq "hit ran" "$(cnt)" "$AC"; outc; eq "hit log" "$OUTC" "HIT"
  printf 'edited\n' > "$R/src/a.txt"; aw src/a.txt; eq "edit rc" "$RC" 0; eq "edit re-ran" "$(cnt)" $((AC + 1)); outc; eq "edit log" "$OUTC" "MISS STORE"
}
t_argv_normalised() { # a textual normalisation only: ./ and // are accepted when the result is exactly a hashed file
  local w
  for w in ./src/a.txt src//a.txt .//src///a.txt ././src/./a.txt; do
    aw "$w"; case $w in ././src/./a.txt) eq "[$w] has a '.' component in the middle: not normalised, refused" "$RC" 117 ;; *) eq "[$w] rc" "$RC" 0 ;; esac
  done
  aw ./src/a.txt; eq "hit through ./" "$(cnt)" "$AC"
}
t_argv_subdir() { # the command runs from the repo root, so a word is tested there whatever directory the wrapper was called from
  mkdir -p "$R/scripts"; printf 'echo x >> "$COUNT_FILE"\n' > "$R/scripts/x.sh"; printf 'only-here\n' > "$R/src/deep/only-here.txt"
  GCWD="$R/src/deep"
  AC=$(cnt); g --name sd --inputs src -- sh scripts/x.sh; eq "root file, not under --inputs: refused" "$RC" 117; eq "ran" "$(cnt)" "$AC"
  has "msg names it" "$(<"$C/stderr")" "argv word 'scripts/x.sh'"
  g --name sd --inputs src --inputs scripts -- sh scripts/x.sh; eq "root file, covered: accepted" "$RC" 0; eq "ran once" "$(cnt)" $((AC + 1))
  g --name sd --inputs src -- sh -c : _ src/a.txt; eq "covered file named from a subdirectory: accepted" "$RC" 0
  g --name sd --inputs src -- sh -c : _ only-here.txt; eq "a file that exists only relative to the caller's directory is not a path where the gate runs" "$RC" 0
}
t_argv_excluded() { # the third review's B1: an exclusion drops the script from the list, so the word is refused (never a HIT)
  mkdir -p "$R/scripts"; printf 'echo x >> "$COUNT_FILE"\n' > "$R/scripts/x.sh"
  ax() { AC=$(cnt); g --name ex --inputs src --inputs ':!scripts' -- sh scripts/x.sh; }
  ax; eq "first rc" "$RC" 117; eq "first ran" "$(cnt)" "$AC"; has "names it" "$(<"$C/stderr")" "argv word 'scripts/x.sh'"
  g --name ex --inputs src --inputs scripts --inputs ':!scripts/x.sh' -- sh scripts/x.sh; eq "the pathspec's own exclusion: refused too" "$RC" 117
  printf 'echo x >> "$COUNT_FILE"; exit 1\n' > "$R/scripts/x.sh"
  ax; eq "edited script: refused, never a HIT" "$RC" 117; eq "edited ran" "$(cnt)" "$AC"; eq "nothing stored" "$(entries)" 0
  g --name ex --inputs src --inputs scripts -- sh scripts/x.sh; eq "control: declared with --inputs, the edit is what a direct run sees" "$RC" 1
}
t_argv_dirs() { # a directory is never accepted, covered or not, nor is the root
  refused src "is a directory"; refused src/ "is a directory"; refused docs "is a directory"; refused . "is a directory"
  refused ./ "is a directory"; refused src/deep "is a directory"
  g --name aw --inputs . -- sh -c : _ .; eq "even when --inputs . covers everything" "$RC" 117; has "msg" "$(<"$C/stderr")" "is a directory"
}
t_argv_dash() { # the fourth review: `-` is never taken as OLDPWD or an option; a `-` directory is refused, `-/f` follows the rule
  mkdir -p "$R/-" "$R/scripts"; printf 'ok\n' > "$R/-/f"; printf 'grep -rq ok "$1" && echo PASS\n' > "$R/scripts/chk.sh"
  printf 'grep -rq ok -- "$1" && echo PASS\n' > "$R/scripts/chk2.sh"   # the same, safe for a file whose name starts with '-'
  ( cd "$R" && git add -- -/f scripts/chk.sh scripts/chk2.sh && git commit -qm dash )
  g --name dash --inputs scripts -- bash scripts/chk.sh -; eq "the reproducer, first run: refused" "$RC" 117
  has "names the word" "$(<"$C/stderr")" "argv word '-' is a directory"; eq "no entry" "$(entries)" 0; eq "the gate did not run" "$(<"$C/stdout")" ""
  printf 'BAD\n' > "$R/-/f"
  g --name dash --inputs scripts -- bash scripts/chk.sh -; eq "after the file changed: refused, never a HIT" "$RC" 117; eq "no output at all" "$(<"$C/stdout")" ""
  printf 'ok\n' > "$R/-/f"
  g --name dash --inputs scripts -- bash scripts/chk2.sh -/f; eq "-/f is a file --inputs scripts does not list: refused" "$RC" 117
  g --name dash --inputs scripts --inputs -/f -- bash scripts/chk2.sh -/f; eq "-/f declared: accepted" "$RC" 0; eq "ran" "$(<"$C/stdout")" "PASS"
  g --name dash --inputs scripts --inputs -/f -- bash scripts/chk2.sh -/f; has "same inputs: a HIT" "$(<"$C/stdout")" "dash: cached PASS"
  printf 'BAD\n' > "$R/-/f"
  g --name dash --inputs scripts --inputs -/f -- bash scripts/chk2.sh -/f; eq "keyed: a change to -/f is a MISS, and the gate fails like a direct run" "$RC" 1
}
t_argv_symlinks() { # any symlink word is refused: to a tracked file, an in-tree dir, outside, dangling, a loop; nothing is followed, nothing hangs
  mkdir -p "$C/ext/d" "$R/dir"; printf 'o\n' > "$C/ext/f"; printf 'x\n' > "$R/dir/f"
  ln -s a.txt "$R/src/lnk-file"; ln -s dir "$R/lnk-dir"; ln -s "$C/ext/f" "$R/lnk-out"; ln -s "$C/ext/d" "$R/lnk-outdir"; ln -s nowhere "$R/lnk-dangling"; ln -s lnk-loop "$R/lnk-loop"
  local w   # g runs under a hard cap: a word that was followed into the loop would end as a cap kill (rc 142), not a refusal
  for w in src/lnk-file lnk-dir lnk-out lnk-outdir lnk-dangling lnk-loop; do refused "$w" "is a symlink"; done
}
t_argv_outside() { # a file outside the tree, an absolute path (in or out), a '..' word: refused, each with its own reason
  mkdir -p "$C/ext"; printf 'o\n' > "$C/ext/f"; ln -s "$R/src" "$C/ext/link-to-src"
  refused "$C/ext/f" "is an absolute path"
  refused "$R/src/a.txt" "is an absolute path"
  refused "$C/ext/link-to-src" "is a symlink"
  refused "$C/ext/link-to-src/a.txt" "is an absolute path"
  refused ../repo/src/a.txt "has a '..' component"; refused src/../src/a.txt "has a '..' component"; refused .. "has a '..' component"; refused src/.. "has a '..' component"
  refused /dev/null "is an absolute path"
  # the third review's reproducer 2: an outside symlink to an in-tree directory, read by the gate
  g --name b2 --inputs src -- sh -c 'echo x >> "$COUNT_FILE"; ! grep -rq BAD "$1"/' _ "$C/ext/link-to-src"; eq "outside symlink to src: rc" "$RC" 117
  printf 'BAD\n' > "$R/src/a.txt"
  g --name b2 --inputs src -- sh -c 'echo x >> "$COUNT_FILE"; ! grep -rq BAD "$1"/' _ "$C/ext/link-to-src"; eq "src changed: still refused, never a HIT" "$RC" 117
}
t_argv_ignored() { # a file or directory git ignores is not in the list: refused
  printf 'build/\n' >> "$R/.gitignore"; mkdir -p "$R/build"; printf 'o\n' > "$R/build/out"
  refused src/junk.log "is not one of the files --inputs keys"
  refused build "is a directory"; refused build/out "is not one of the files --inputs keys"
  refused docs/other.txt "is not one of the files --inputs keys"
  mkfifo "$R/fifo"; refused fifo "is not one of the files --inputs keys"
}
t_argv_newline() { # the third review's reproducer 3: a word with a newline that names an existing file is refused, never matched by accident
  printf 'a\n' > "$R/a"; printf 'b\n' > "$R/b"; printf 'x\n' > "$R/a${NLC}b"; printf 'a?b\n' >> "$R/.gitignore"
  ( cd "$R" && git add a b .gitignore && git commit -qm ab )
  g --name nl --inputs a --inputs b -- sh -c ':' _ "a${NLC}b"
  eq "rc" "$RC" 117; has "msg" "$(<"$C/stderr")" "whose name contains a newline"; has "ways out" "$(<"$C/stderr")" "$REFUSED_TAIL"
  ln -s a "$R/l${NLC}k"; g --name nl --inputs a --inputs b -- sh -c ':' _ "l${NLC}k"; eq "a symlink with a newline: rc" "$RC" 117; has "msg2" "$(<"$C/stderr")" "whose name contains a newline"
}
t_argv_nothing() { # a word that names nothing is not a path: ignored (a multi-line sh -c script, --opt=value, an unknown file)
  g --name nl --inputs src -- sh -c $'echo x >> "$COUNT_FILE"\n:'; eq "multi-line script rc" "$RC" 0; eq "ran" "$(cnt)" 1
  aw --config=src/a.txt; eq "--opt=path is not looked into" "$RC" 0
  aw does-not-exist; eq "unknown file" "$RC" 0; aw ''; eq "empty word" "$RC" 0
  aw -n; eq "an option-looking word" "$RC" 0
}
t_argv_created() { # a word that names nothing BEFORE the gate and something it does not cover AFTER: the first run is accepted, not stored; the next is refused
  AC=$(cnt)
  g --name cr --inputs src -- sh -c 'echo x >> "$COUNT_FILE"; echo made > made.txt' _ made.txt
  eq "first run accepted (the word named nothing), rc" "$RC" 0; eq "ran" "$(cnt)" $((AC + 1))
  has "says why it did not store" "$(<"$C/stderr")" "not cached"; has "names the word" "$(<"$C/stderr")" "argv word 'made.txt'"; eq "nothing stored" "$(entries)" 0
  outc; eq "log" "$OUTC" "MISS"
  g --name cr --inputs src -- sh -c 'echo x >> "$COUNT_FILE"; echo made > made.txt' _ made.txt
  eq "second run: the word exists now and is not covered: refused" "$RC" 117; eq "not run" "$(cnt)" $((AC + 1))
  case $(<"$C/stdout") in *HIT*) fail "a HIT" ;; esac
}
t_newline_path() { # a path with a newline in it is refused by name, not by an accident of line counts
  printf 'x\n' > "$R/src/a${NLC}b"
  local c; c=$(cnt); gd; eq rc "$RC" 117; eq ran "$(cnt)" "$c"; has msg "$(<"$C/stderr")" "a path containing a newline"
}
t_count_layer() { # the count of hash/stat lines is its own layer: a tool that drops a line is caught only there
  local d t real tpl c
  printf 'zz\n' > "$R/src/zz"
  IFS= read -r -d '' tpl <<'EOS'
#!/bin/sh
case " $* " in *" -- "*) "REAL" "$@" | sed '$d' ;; *) exec "REAL" "$@" ;; esac
EOS
  d="$C/dropsha"; mkdir -p "$d"
  for t in shasum sha256sum; do real=$(command -v "$t") || continue; printf '%s' "${tpl//REAL/$real}" > "$d/$t"; chmod +x "$d/$t"; done
  # the gate names no file outside the tree, so only the input files are hashed
  c=$(cnt); ( cd "$R" && PATH="$d:$PATH" "$BASH_BIN" "$subject" --name cl --inputs src -- sh -c 'echo x >> "$COUNT_FILE"' ) >"$C/stdout" 2>"$C/stderr"; RC=$?
  eq "hash tool drops a line: rc" "$RC" 117; eq "hash: ran" "$(cnt)" "$c"; has "hash: msg" "$(<"$C/stderr")" "could not hash every input"
  eq "hash: nothing cached" "$(entries)" 0
  IFS= read -r -d '' tpl <<'EOS'
#!/bin/sh
case "$*" in *'|'*) "REAL" "$@" | sed '$d' ;; *) exec "REAL" "$@" ;; esac
EOS
  d="$C/dropstat"; mkdir -p "$d"; real=$(command -v stat); printf '%s' "${tpl//REAL/$real}" > "$d/stat"; chmod +x "$d/stat"
  ( cd "$R" && PATH="$d:$PATH" "$BASH_BIN" "$subject" --name cl --inputs src -- sh -c 'echo x >> "$COUNT_FILE"' ) >"$C/stdout" 2>"$C/stderr"; RC=$?
  eq "stat tool drops a line: rc" "$RC" 117; eq "stat: ran" "$(cnt)" "$c"; has "stat: msg" "$(<"$C/stderr")" "could not stat every input"
  eq "stat: nothing cached" "$(entries)" 0
  # control: the same input set with the real tools runs and is cached
  g --name cl --inputs src -- sh -c 'echo x >> "$COUNT_FILE"'; eq "control rc" "$RC" 0; eq "control entries" "$(entries)" 1
}
t_cache_dir_deep_symlink() { # a symlink ANYWHERE above a not-yet-created tail is judged before anything is created
  local d c snap0 snap1
  snap() { ( cd "$R" && find . -path ./.git -prune -o -print | LC_ALL=C sort ); }
  mkdir -p "$C/s" "$C/outside"; ln -s "$R" "$C/s/lnk"; ln -s "$C/outside" "$R/lnkout"
  snap0=$(snap)
  for d in "$C/s/lnk/c" "$C/s/lnk/newd/c" "$C/s/lnk/newd" "$C/s/lnk/n1/n2/n3/c"; do
    c=$(cnt); GATE_CACHE_DIR="$d" gd
    eq "[$d] rc" "$RC" 116; eq "[$d] ran" "$(cnt)" "$c"; has "[$d] msg" "$(<"$C/stderr")" "through a symlink"
    snap1=$(snap); eq "[$d] work tree untouched" "$snap1" "$snap0"
  done
  # the default location behind a symlinked XDG_CACHE_HOME
  unset GATE_CACHE_DIR; c=$(cnt); XDG_CACHE_HOME="$C/s/lnk/xdgnew" gd
  eq "xdg rc" "$RC" 116; eq "xdg ran" "$(cnt)" "$c"; snap1=$(snap); eq "xdg: work tree untouched" "$snap1" "$snap0"
  # an in-tree path that leaves the tree through a symlink
  GATE_CACHE_DIR="lnkout/new/c" gd; eq "leaving rc" "$RC" 116; [ ! -e "$C/outside/new" ] || fail "a refused run created a directory outside, through the in-tree symlink"
  # control: a plain new directory is created
  GATE_CACHE_DIR="$C/s/plain/new/c" gd; eq "control rc" "$RC" 0; [ -d "$C/s/plain/new/c" ] || fail "control: directory not created"
}
t_cache_dir_spelling() {
  local d c; c=$(cnt)
  for d in "$C/x/../cache" "$C/./cache" "$C//cache" "$C/cache/." "$C/cache/.."; do
    GATE_CACHE_DIR="$d" gd; eq "[$d] rc" "$RC" 116; has "[$d] msg" "$(<"$C/stderr")" "'.', '..' or '//'"
  done
  d="$C/ca${NLC}che"; GATE_CACHE_DIR="$d" gd; eq "newline rc" "$RC" 116; has "newline msg" "$(<"$C/stderr")" "must not contain a newline"
  eq "ran" "$(cnt)" "$c"; [ ! -e "$d" ] && [ ! -e "$C/cache" ] || fail "a refused spelling created a directory"
  GATE_CACHE_DIR="$C/cache2" gd; eq "control rc" "$RC" 0
}
t_cache_create_recheck() { # the directory is verified AGAIN after it is created (a creator that yields a writable dir)
  local d="$C/mk" real c; mkdir -p "$d"; real=$(command -v mkdir)
  printf '#!/bin/sh\n"%s" "$@" || exit $?\nfor a; do last=$a; done\nchmod 777 "$last"\n' "$real" > "$d/mkdir"; chmod +x "$d/mkdir"
  rm -rf -- "$CACHE"; c=$(cnt)
  ( cd "$R" && PATH="$d:$PATH" "$BASH_BIN" "$subject" --name n1 --inputs src -- count.sh ) >"$C/stdout" 2>"$C/stderr"; RC=$?
  eq "gate still ran, rc" "$RC" 0; eq "ran" "$(cnt)" $((c + 1)); has "msg" "$(<"$C/stderr")" "is not usable"; has "msg2" "$(<"$C/stderr")" "running uncached"
  eq "nothing stored in the unverified directory" "$(entries)" 0
  [ ! -f "$CACHE/hits.log" ] || fail "a log was written into the unverified directory"
}
t_cache_intree_negation() { # an ignore rule that un-ignores the entries must not pass the in-tree guard
  GATE_CACHE_DIR="ng"; export GATE_CACHE_DIR
  printf '*.log\nng/*\n!ng/[0-9a-f]*\n' > "$R/.gitignore"
  local c; c=$(cnt); gd
  eq "negation: refused" "$RC" 116; eq "negation: not run" "$(cnt)" "$c"; has "negation msg" "$(<"$C/stderr")" "not ignored by git"
  [ ! -e "$R/ng" ] || fail "a refused run created the cache directory in the work tree"
  printf 'ng/[0-9a-f]*\nng/.entry.*\nng/.run.*\n' > "$R/.gitignore"
  gd; eq "log not ignored: refused" "$RC" 116; has "log msg" "$(<"$C/stderr")" "hits.log"
  printf '*.log\nng/\n' > "$R/.gitignore"; CACHE="$R/ng"; LOGN=0
  LBL=control; expect_miss; LBL=control-hit; expect_hit
  eq "control: nothing visible to git" "$(cd "$R" && git status --porcelain -- ng)" ""
}
# ---- the output relay (header: OUTPUT RELAY) ------------------------------------------
# Handshakes are FIFOs the test holds open read-write (so neither side blocks on open) and blocking `read -t`s:
# no case waits for a time or measures one. The `-t` of a read is a guard against a hang, never a margin.
mkfifos() { local f; for f in "$@"; do mkfifo "$C/$f" || fail "mkfifo $f"; done; }
fifo_write() { local fd=$1 f=$2; eval "exec $fd<>\"\$C/$f\""; }   # open FIFO $f read-write on descriptor $fd
t_relay_reopen() { # the fourth review: a gate that reopens /dev/stderr or /dev/stdout by path must lose nothing (a FILE would be truncated)
  g --name ro --inputs src -- sh -c 'echo line1 >&2; echo IMPORTANT-ERROR > /dev/stderr; echo line3 >&2'
  eq "stderr rc" "$RC" 0; eq "stderr stream" "$(<"$C/stderr")" "line1${NLC}IMPORTANT-ERROR${NLC}line3"; eq "stdout empty" "$(<"$C/stdout")" ""
  g --name ro2 --inputs src -- sh -c 'echo line1; echo IMPORTANT-ERROR > /dev/stdout; echo line3'
  eq "stdout rc" "$RC" 0; eq "stdout stream" "$(<"$C/stdout")" "line1${NLC}IMPORTANT-ERROR${NLC}line3"; eq "stderr empty" "$(<"$C/stderr")" ""
  g --name ro3 --inputs src -- sh -c 'echo o1; echo e1 >&2; echo IMPORTANT > /dev/stdout; echo e2 > /dev/stderr; echo o3; echo e3 >&2'
  eq "both: stdout" "$(<"$C/stdout")" "o1${NLC}IMPORTANT${NLC}o3"; eq "both: stderr" "$(<"$C/stderr")" "e1${NLC}e2${NLC}e3"
  outc; eq "all stored" "$OUTC" "MISS STORE MISS STORE MISS STORE"
}
t_relay_reopen_file() { # the gate-writes-files-not-pipes guard: where /dev/stderr reopens by path (Linux) a FILE as the gate's stderr is truncated, so a gate that writes files loses line1
  local probe="$C/reopen_probe"
  sh -c 'echo a >&2; echo b > /dev/stderr' 2>"$probe"
  if [ "$(tr -d '\n' < "$probe")" = "ab" ]; then INFO="skipped: this platform's /dev/stderr does not reopen a file (no truncation, as on macOS), so a gate writing files is indistinguishable from one writing pipes"; return; fi
  g --name rof --inputs src -- sh -c 'echo line1 >&2; echo IMPORTANT-ERROR > /dev/stderr; echo line3 >&2'
  eq "stderr rc" "$RC" 0; eq "stderr stream" "$(<"$C/stderr")" "line1${NLC}IMPORTANT-ERROR${NLC}line3"
}
exact_gate() { # name: a gate with NUL bytes, 5 MB, no trailing newline; $C/d_out and $C/d_err hold what a direct run writes
  printf '#!/bin/sh\nhead -c 5000000 /dev/zero | tr "\\000" "a"\nhead -c 100 /dev/zero\nprintf "tail-no-newline"\nprintf "e1\\000\\001\\377bin" >&2\nhead -c 70000 /dev/zero >&2\nprintf "e-tail" >&2\n' > "$C/bin/$1"
  chmod +x "$C/bin/$1"; "$1" >"$C/d_out" 2>"$C/d_err"
}
t_relay_exact() { # 5 MB burst, NUL bytes, no trailing newline on either stream: byte for byte equal to a direct run
  exact_gate burst.sh
  g --name rx --inputs src -- burst.sh; eq rc "$RC" 0
  eq "stdout size" "$(wc -c < "$C/stdout" | tr -d ' ')" 5000115
  cmp -s "$C/d_out" "$C/stdout" || fail "stdout differs from a direct run ($(wc -c < "$C/stdout" | tr -d ' ') vs $(wc -c < "$C/d_out" | tr -d ' ') bytes)"
  cmp -s "$C/d_err" "$C/stderr" || fail "stderr differs from a direct run ($(wc -c < "$C/stderr" | tr -d ' ') vs $(wc -c < "$C/d_err" | tr -d ' ') bytes)"
  local want; want=$(cat "$C/d_out" "$C/d_err" | "${SHASUM[@]}"); want=${want%% *}
  grep -q "^output_sha256=$want\$" "$(entry_file)" || fail "the stored output digest is not that of the bytes the gate wrote (the capture lost or changed some)"
}
t_relay_tail() { # the last byte is not a newline, on either stream, and the marker is still found; so is empty output
  g --name rt --inputs src -- sh -c 'printf out-no-nl; printf err-no-nl >&2'
  eq rc "$RC" 0; eq "stdout" "$(od -An -c "$C/stdout" | tr -d ' \n')" 'out-no-nl'; eq "stderr" "$(od -An -c "$C/stderr" | tr -d ' \n')" 'err-no-nl'
  eq "stdout size" "$(wc -c < "$C/stdout" | tr -d ' ')" 9; eq "stderr size" "$(wc -c < "$C/stderr" | tr -d ' ')" 9
  g --name rt2 --inputs src -- sh -c 'printf "a\n\n" ; printf "\n" >&2'
  eq "trailing blank lines are kept: stdout" "$(wc -c < "$C/stdout" | tr -d ' ')" 3; eq "stderr" "$(wc -c < "$C/stderr" | tr -d ' ')" 1
  g --name rt3 --inputs src -- sh -c ':'; eq "no output: rc" "$RC" 0; eq "stdout bytes" "$(wc -c < "$C/stdout" | tr -d ' ')" 0; eq "stderr bytes" "$(wc -c < "$C/stderr" | tr -d ' ')" 0
}
t_relay_nul() { # NUL and high bytes pass through unchanged
  g --name rn --inputs src -- sh -c 'printf "a\000b\000\000\377\n"; printf "\000" >&2'
  eq rc "$RC" 0; eq "stdout bytes" "$(od -An -tx1 "$C/stdout" | tr -d ' \n')" "6100620000ff0a"; eq "stderr bytes" "$(od -An -tx1 "$C/stderr" | tr -d ' \n')" "00"
}
t_relay_similar() { # output that RESEMBLES the marker (same control byte and text, another random part, or cut short) is output, not the end
  mkfifos go.fifo sout.fifo; fifo_write 5 go.fifo; fifo_write 6 sout.fifo
  printf '#!/bin/sh\nprintf "A\\n\\037gate-cache-end:"\nread _ < "%s"\nprintf "zzz\\n\\037gate-cache-end:fixed\\nB\\n"\nprintf "\\037gate-cache-end:"\n' "$C/go.fifo" > "$C/bin/sim.sh"
  chmod +x "$C/bin/sim.sh"
  ( cd "$R" && capped $((RT * 2 / 3)) "$BASH_BIN" "$subject" --name sm --inputs src -- sim.sh ) </dev/null >"$C/sout.fifo" 2>"$C/stderr" & local wp=$!
  local l1="" l2="" l3="" l4=""
  # the first line proves the relay has read the first chunk, which ends in a PREFIX of the marker (held back, not yet output)
  IFS= read -r -t "$RT" -u 6 l1; eq "first line" "$l1" "A"
  echo go >&5   # release the gate: the next chunk shows the held bytes are not the marker
  IFS= read -r -t "$RT" -u 6 l2; IFS= read -r -t "$RT" -u 6 l3; IFS= read -r -t "$RT" -u 6 l4
  eq "held bytes were released" "$l2" $'\037gate-cache-end:zzz'; eq "a line with the wrong random part" "$l3" $'\037gate-cache-end:fixed'; eq "line after it" "$l4" "B"
  wait "$wp"; eq "rc" "$?" 0
  outc; eq "stored" "$OUTC" "MISS STORE"   # the cut-short marker at the very end is checked through the digest
  local want; want=$(printf 'A\n\037gate-cache-end:zzz\n\037gate-cache-end:fixed\nB\n\037gate-cache-end:' | "${SHASUM[@]}"); want=${want%% *}
  grep -q "^output_sha256=$want\$" "$(entry_file)" || fail "the captured output is not the gate's bytes (a marker-like tail was lost)"
  exec 5>&- 6>&-
}
t_relay_straggler() { # the wrapper returns when the GATE exits: a straggler still holding the pipes is not waited for (proved by a handshake, not a time)
  mkfifos rel.fifo done.fifo; fifo_write 5 rel.fifo; fifo_write 6 done.fifo
  # the gate leaves a straggler behind, blocked on rel.fifo while it holds the gate's stdout and stderr; its last act is to write done.fifo
  printf '#!/bin/sh\n( trap "" PIPE; read _ < "%s"; echo released > "%s"; echo done > "%s" ) &\nprintf hi\nprintf err >&2\n' "$C/rel.fifo" "$C/released" "$C/done.fifo" > "$C/bin/strag.sh"; chmod +x "$C/bin/strag.sh"
  GCAP=15 g --name st --inputs src -- strag.sh   # under a hard cap: rc 142 would mean the wrapper waited for the straggler
  eq "rc (142 = the wrapper waited for the straggler and was killed by the cap)" "$RC" 0
  [ ! -e "$C/released" ] || fail "the straggler had already been released when the wrapper returned: the case proves nothing"
  eq stdout "$(<"$C/stdout")" hi; eq stderr "$(<"$C/stderr")" err
  outc; eq "stored" "$OUTC" "MISS STORE"
  echo go >&5; local d=""; IFS= read -r -t "$RT" -u 6 d; eq "the straggler ran to its end after the wrapper had gone" "$d" "done"
  eq "the wrapper's output files are unchanged by the straggler's end" "$(<"$C/stdout")$(<"$C/stderr")" "hierr"
  # (a late WRITE by the straggler to the orphaned pipes is deliberately not part of this case: on macOS, with the
  #  straggler also holding the test's fifo descriptors, such a write was read back from an unrelated fifo; not root-caused)
  exec 5>&- 6>&-
}
t_relay_term() { # a TERM to the wrapper kills the gate (the review found it orphaned and running) and stores nothing
  mkfifos started.fifo; fifo_write 5 started.fifo
  printf '#!/bin/sh\necho $$ > "%s"\nexec cat "%s"\n' "$C/started.fifo" "$C/never.fifo" > "$C/bin/hang.sh"; mkfifo "$C/never.fifo"; chmod +x "$C/bin/hang.sh"
  ( cd "$R" && exec perl -e 'alarm shift; exec @ARGV' 120 "$BASH_BIN" "$subject" --name tm --inputs src -- hang.sh ) </dev/null >"$C/stdout" 2>"$C/stderr" & local wp=$! gp=""
  IFS= read -r -t "$RT" -u 5 gp   # the gate says it is running: its pid
  [ -n "$gp" ] || { fail "the gate never started"; kill "$wp" 2>/dev/null; return; }
  kill -TERM "$wp"; wait "$wp"; eq "the wrapper's exit code after TERM" "$?" 143
  if kill -0 "$gp" 2>/dev/null; then fail "the gate (pid $gp) is still running after the wrapper was terminated"; kill -KILL "$gp" 2>/dev/null; fi
  eq "nothing stored" "$(entries)" 0; outc; eq "no STORE, one INTERRUPTED" "$OUTC" "INTERRUPTED"
  eq "run directory removed" "$(dotfiles)" 0
  exec 5>&-
}
# ---- signals: every path that runs a gate (header: SIGNALS) -------------------------
# The suite's cases are background jobs, which start with SIGINT and SIGQUIT IGNORED; an ignored INT would make every INT case a
# no-op. So the wrapper is started through perl, which (1) puts it in its OWN process group, so that `kill -s INT -- -PID` plays the
# terminal's Ctrl-C (the whole foreground group), (2) sets INT and QUIT back to the default and (3) sets a hard cap (a cap, never
# a margin: nothing here is asserted on time; a wrapper that kept waiting ends as rc 142).
sigstart() { # the wrapper command (an `env` prefix is allowed), then the gate: starts in the background, pid in WP; SIGFD=1 holds descriptor 61 open
  ( cd "$R" || exit 1
    if [ -n "${SIGFD:-}" ]; then exec 61>"$C/f61"; fi
    exec perl -e 'setpgrp(0, 0); $SIG{INT} = $SIG{QUIT} = "DEFAULT"; alarm shift; exec { $ARGV[0] } @ARGV' "${SIGCAP:-12}" "$@" ) </dev/null >"$C/stdout" 2>"$C/stderr" &
  WP=$!
}
# rec.sh records the signal it got in $C/got, then exits (with $C/pass it exits at once); it tells its pid through started.fifo and then
# blocks on a read of a FIFO nobody writes. outer.sh runs rec.sh as a FOREGROUND child, and records an INT it got in $C/gate-got.
sigscripts() {
  mkfifos started.fifo never.fifo; fifo_write 5 started.fifo
  cat > "$C/bin/rec.sh" <<EOF
#!/usr/bin/env bash
[ ! -e "$C/pass" ] || exit 0
# the record is written atomically (a reader never sees an empty file); \$C/slow makes the trap take ~0.5 s (a bounded read, no external tool), \$C/deaf makes the gate ignore both signals
trap '[ ! -e "$C/slow" ] || read -t 1 -u 3 x; echo INT > "$C/got.tmp" && mv "$C/got.tmp" "$C/got"; exit 0' INT
trap '[ ! -e "$C/slow" ] || read -t 1 -u 3 x; echo TERM > "$C/got.tmp" && mv "$C/got.tmp" "$C/got"; exit 0' TERM
[ ! -e "$C/deaf" ] || trap '' INT TERM
exec 3<>"$C/never.fifo"
echo \$\$ > "$C/started.fifo"
while :; do read -r -t 1 -u 3 x; done   # a bounded read, not one blocking read: a signal that lands after the pid marker but before bash blocks in read(2) is only noted, and a single blocking read would never run its trap
EOF
  cat > "$C/bin/outer.sh" <<EOF
#!/usr/bin/env bash
trap 'echo INT >> "$C/gate-got"' INT
echo \$\$ > "$C/gate.pid"
rec.sh
EOF
  chmod +x "$C/bin/rec.sh" "$C/bin/outer.sh"
}
sig_run() { # path signal want: send ONE signal to the wrapper only; the gate must get WANT, the wrapper must exit, log INTERRUPTED once, store nothing
  local path=$1 sig=$2 want=$3 gp="" rc wrc=143 before got="" a
  a=("$BASH_BIN" "$subject" --name "sf-$path" --inputs src)
  case $path in
    readonly) a=(env GATE_CACHE=readonly ${a[@]+"${a[@]}"}) ;;
    verify)
      a=(env GATE_CACHE=verify ${a[@]+"${a[@]}"})
      if [ "$(entries)" = 0 ]; then   # a stored pass first, so that the next run is a HIT whose verify run is the gate
        : > "$C/pass"; ( cd "$R" && capped 60 "$BASH_BIN" "$subject" --name sf-verify --inputs src -- rec.sh ) </dev/null >/dev/null 2>&1; rm -f "$C/pass"
        outc; eq "verify: the priming run stored a pass" "$OUTC" "MISS STORE"
      fi ;;
    noperl) a=(env PATH="$C/noperl" ${a[@]+"${a[@]}"}) ;;
  esac
  [ "$sig" != INT ] || wrc=130
  before=$(entries); rm -f "$C/got"
  sigstart ${a[@]+"${a[@]}"} -- rec.sh
  IFS= read -r -t "$RT" -u 5 gp   # the gate says it is running: its pid
  if [ -z "$gp" ]; then fail "$path/$sig: the gate never started"; kill -KILL "$WP" 2>/dev/null; wait "$WP" 2>/dev/null; return 1; fi
  kill -s "$sig" "$WP"; wait "$WP"; rc=$?
  if kill -0 "$gp" 2>/dev/null; then fail "$path/$sig: the gate (pid $gp) is still running after the wrapper exited"; kill -KILL "$gp" 2>/dev/null; fi
  eq "$path/$sig: the wrapper's rc (142 = it kept waiting for the gate until the cap)" "$rc" "$wrc"
  [ ! -f "$C/got" ] || got=$(<"$C/got")
  eq "$path/$sig: the signal the gate received" "$got" "$want"
  outc; eq "$path/$sig: the log" "$OUTC" "INTERRUPTED"
  eq "$path/$sig: nothing new stored" "$(entries)" "$before"
  eq "$path/$sig: no run directory left" "$(dotfiles)" 0
  [ -z "$FAILS" ]
}
t_signal_relay() { sigscripts; sig_run relay INT INT && sig_run relay TERM TERM; }   # INT is forwarded as INT, TERM as TERM
t_signal_readonly() { sigscripts; sig_run readonly INT INT && sig_run readonly TERM TERM; }
t_signal_verify() { sigscripts; sig_run verify INT INT && sig_run verify TERM TERM; }
t_signal_fallback() { sigscripts; SIGFD=1; sig_run fallback INT INT && sig_run fallback TERM TERM; }   # descriptor 61 held: the uncached fallback
t_signal_noperl() { # no perl: the gate keeps INT ignored, so an INT to the wrapper is forwarded as TERM (the header says so)
  sigscripts; limited_path "$C/noperl" perl; ln -s "$C/bin/rec.sh" "$C/noperl/"
  sig_run noperl INT TERM && sig_run noperl TERM TERM
}
t_signal_grace() { # no perl AND no sleep on PATH (limited_path leaves sleep out on purpose): the 2 s grace between TERM and KILL still holds
  local a t0 t1 lo
  sigscripts; limited_path "$C/noperl" perl; ln -s "$C/bin/rec.sh" "$C/noperl/"
  [ -z "$(PATH="$C/noperl" "$BASH_BIN" -c 'command -v sleep')" ] || fail "the trimmed PATH has a sleep: this case would prove nothing"
  : > "$C/slow"; sig_run noperl TERM TERM   # a gate whose TERM trap takes ~1 s still gets to write its record
  rm -f "$C/slow"; : > "$C/deaf"
  t0=${EPOCHREALTIME:-}; [ -n "$t0" ] || t0=$SECONDS
  sig_run noperl TERM ""   # a gate that ignores TERM is KILLed, and the wrapper still exits
  t1=${EPOCHREALTIME:-}; [ -n "$t1" ] || t1=$SECONDS
  if [ -n "${EPOCHREALTIME:-}" ]; then a=$(( (${t1/./} - ${t0/./}) / 1000 )); lo=1500; else a=$(( (t1 - t0) * 1000 )); lo=1000; fi
  # PROPERTY: the grace was honoured (the wrapper waited before it KILLed), not skipped. A LOWER bound only: a loaded machine makes it slower, never
  # faster. That the KILL then came is sig_run's: the wrapper exited with the TERM rc and the gate is gone.
  if [ "$a" -ge "$lo" ]; then :; else fail "a gate that ignores TERM was waited for ${a} ms, want at least $lo (the grace is 2 s, then KILL)"; fi
  [ -z "$FAILS" ]
}
t_signal_badsleep() { # a `sleep` that exists but fails at once (busybox without fractions): the grace is on elapsed time, not on a count of sleeps
  local t0 t1 a
  sigscripts; limited_path "$C/noperl" perl; ln -s "$C/bin/rec.sh" "$C/noperl/"
  printf '#!/bin/sh\nexit 1\n' > "$C/noperl/sleep"; chmod +x "$C/noperl/sleep"
  : > "$C/deaf"
  t0=$SECONDS
  sig_run noperl TERM ""
  t1=$SECONDS; a=$(( (t1 - t0) * 1000 ))
  # lower bound only (the grace is on elapsed time and was honoured even with a failing sleep); no upper bound on speed
  if [ "$a" -ge 1000 ]; then :; else fail "a gate that ignores TERM was waited for about ${a} ms (whole seconds), want at least 1000: the grace must not depend on sleep"; fi
  # whole-second reads: a diff of 1 can be a few ms across a boundary, so 1000 alone can pass a gate that did not wait; the real grace is over 2 s, so a diff of at least 2 is sound and a count-based grace (0 s) can never reach it
  if [ "$a" -ge 2000 ]; then :; else fail "a gate that ignores TERM was waited for about ${a} ms (whole seconds), want at least 2000 (the grace is 2 s): a failing sleep must not cut it short"; fi
  [ -z "$FAILS" ]
}
t_relay_int() { # a terminal's Ctrl-C goes to the whole foreground group: the gate AND a child it started both receive INT (they would not if the gate kept the INT ignored of a background job)
  local gp cp="" rc got="" ggot="" p
  sigscripts; rm -f "$C/got" "$C/gate-got"
  sigstart "$BASH_BIN" "$subject" --name ri --inputs src -- outer.sh
  IFS= read -r -t "$RT" -u 5 cp   # the CHILD's pid: it starts after the gate wrote its own
  gp=""; [ ! -f "$C/gate.pid" ] || gp=$(<"$C/gate.pid")
  { [ -n "$cp" ] && [ -n "$gp" ]; } || { fail "the gate or its child never started"; kill -KILL "$WP" 2>/dev/null; wait "$WP" 2>/dev/null; return; }
  kill -s INT -- "-$WP"; wait "$WP"; rc=$?
  for p in $gp $cp; do if kill -0 "$p" 2>/dev/null; then fail "pid $p is still running after the wrapper exited"; kill -KILL "$p" 2>/dev/null; fi; done
  eq "the wrapper's rc (142 = it kept waiting until the cap)" "$rc" 130
  [ ! -f "$C/got" ] || got=$(<"$C/got"); [ ! -f "$C/gate-got" ] || ggot=$(<"$C/gate-got")
  eq "the child got INT" "$got" INT
  case $ggot in *INT*) ;; *) fail "the gate got no INT: [$ggot]" ;; esac
  outc; eq "the log" "$OUTC" "INTERRUPTED"
  eq "nothing stored" "$(entries)" 0; eq "run directory removed" "$(dotfiles)" 0
  [ -n "$FAILS" ] || INFO="measured: wrapper rc $rc, gate saw INT, child saw INT, log $OUTC, entries $(entries)"
}
t_signal_ignored() { # a gate that ignores INT and TERM: the wrapper still exits within its grace, KILLing the gate
  local sig wrc gp="" rc
  mkfifos started.fifo never.fifo; fifo_write 5 started.fifo
  cat > "$C/bin/stubborn.sh" <<EOF
#!/usr/bin/env bash
trap '' INT TERM
exec 3<>"$C/never.fifo"
echo \$\$ > "$C/started.fifo"
read -r -u 3 x
EOF
  chmod +x "$C/bin/stubborn.sh"
  SIGCAP=10   # the grace is 2 s (+1 s after KILL): a wrapper that waits for the gate ends only at this cap, rc 142
  for sig in INT TERM; do
    wrc=143; [ "$sig" != INT ] || wrc=130
    gp=""
    sigstart "$BASH_BIN" "$subject" --name "ig-$sig" --inputs src -- stubborn.sh
    IFS= read -r -t "$RT" -u 5 gp
    if [ -z "$gp" ]; then fail "$sig: the gate never started"; kill -KILL "$WP" 2>/dev/null; wait "$WP" 2>/dev/null; break; fi
    kill -s "$sig" "$WP"; wait "$WP"; rc=$?
    if kill -0 "$gp" 2>/dev/null; then fail "$sig: the gate (pid $gp) is still running after the wrapper exited"; kill -KILL "$gp" 2>/dev/null; fi
    eq "$sig: the wrapper's rc (142 = it waited for a gate that ignores the signal)" "$rc" "$wrc"
    outc; eq "$sig: the log" "$OUTC" "INTERRUPTED"
    eq "$sig: nothing stored" "$(entries)" 0; eq "$sig: run directory removed" "$(dotfiles)" 0
    [ -z "$FAILS" ] || break
  done
  exec 5>&-
}
marker_problems() { # subject-text table-text -> PROBLEMS: a `# MUT:<id>` marker without a table row, or a row naming a marker the subject lacks
  local l rest pair m re='# MUT:([A-Za-z0-9_]+)( |$)' marks=" " rows=" " spec
  PROBLEMS=""
  while IFS= read -r l; do
    while [[ $l =~ $re ]]; do marks="$marks${BASH_REMATCH[1]} "; l=${l#*"${BASH_REMATCH[0]}"}; done
  done <<< "$1"
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    spec=${l#*@@}; spec=${spec%%@@*}; rest=$spec
    while [ -n "$rest" ]; do
      case $rest in *'&&&'*) pair=${rest%%'&&&'*}; rest=${rest#*'&&&'} ;; *) pair=$rest; rest="" ;; esac
      rows="$rows${pair%%=*} "
    done
  done <<< "$2"
  for m in $marks; do case $rows in *" $m "*) ;; *) PROBLEMS="$PROBLEMS marker-without-row:$m" ;; esac; done
  for m in $rows; do case $marks in *" $m "*) ;; *) PROBLEMS="$PROBLEMS row-without-marker:$m" ;; esac; done
}
t_markers() { # a `# MUT:` marker nobody mutates (or a row whose marker is gone) is dead weight that looks like coverage
  local text; text=$(<"$subject")
  marker_problems "$text" "$MUTATIONS"; eq "the subject's markers and the mutation table agree" "$PROBLEMS" ""
  # the self-check's own negative controls (mutating the suite itself would be recursion): it must see both kinds of mismatch
  marker_problems "$text${NLC}x=1 # MUT:orphanprobe" "$MUTATIONS"; has "a marker with no row is reported" "$PROBLEMS" "marker-without-row:orphanprobe"
  marker_problems "$text" "$MUTATIONS${NLC}ghost@@ghostprobe=:@@markers"; has "a row with no marker is reported" "$PROBLEMS" "row-without-marker:ghostprobe"
}
t_relay_closed_stdout() { # the wrapper's stdout is a closed pipe (`| head -1`): the gate still completes, but the pass is NOT stored
  ( cd "$R" && capped 60 "$BASH_BIN" "$subject" --name cp --inputs src -- sh -c 'echo x >> "$COUNT_FILE"; i=0; while [ $i -lt 30000 ]; do echo "line $i"; i=$((i + 1)); done' ) </dev/null 2>"$C/stderr" | head -1 > "$C/first"
  eq "the consumer saw the first line" "$(<"$C/first")" "line 0"
  eq "the gate ran to its end" "$(cnt)" 1
  has "says why it is not stored" "$(<"$C/stderr")" "not cached"; has "names the reason" "$(<"$C/stderr")" "could not be relayed in full"
  eq "nothing stored" "$(entries)" 0; outc; eq "log" "$OUTC" "MISS"
  # control: a consumer that reads everything is stored
  ( cd "$R" && capped 60 "$BASH_BIN" "$subject" --name cp --inputs src -- sh -c 'i=0; while [ $i -lt 30000 ]; do echo "line $i"; i=$((i + 1)); done' ) </dev/null 2>"$C/stderr" | tail -1 > "$C/last"
  eq "control: last line" "$(<"$C/last")" "line 29999"; outc; eq "control: stored" "$OUTC" "MISS STORE"
}
t_stdin_passthrough() { # the fifth review's blocker: stdin is not in the key, so with the cache active the gate sees /dev/null, miss and hit alike
  # its reproducer: a gate that fails on `bad` input. Both runs see empty stdin, so both pass and the second is a HIT
  gin good --name s --inputs src -- sh -c '! grep -q bad'; eq "good then: rc" "$RC" 0
  gin bad --name s --inputs src -- sh -c '! grep -q bad'; eq "bad then: rc" "$RC" 0; has "bad then: a HIT" "$(<"$C/stdout")" "gate-cache: HIT s:"
  gin bad --name s1 --inputs src -- sh -c '! grep -q bad'; eq "bad first (a miss): rc" "$RC" 0
  # what the gate really read, in each mode that is cache-active
  gin bad --name s2 --inputs src -- seen.sh; eq "on, miss: rc" "$RC" 0; eq "on, miss: the gate saw empty stdin" "$(<"$SEEN_FILE")" ""
  GATE_CACHE="readonly" gin bad --name s3 --inputs src -- seen.sh; eq "readonly, miss: rc" "$RC" 0; eq "readonly, miss: the gate saw empty stdin" "$(<"$SEEN_FILE")" ""
  gin first --name s4 --inputs src -- seen.sh; outc
  printf junk > "$SEEN_FILE"; GATE_CACHE=verify gin bad --name s4 --inputs src -- seen.sh; outc
  eq "verify: the confirming run was logged" "$OUTC" "VERIFY"; eq "verify: the confirming run saw empty stdin" "$(<"$SEEN_FILE")" ""
}
t_stdin_off() { # off and --no-cache STORE a pass, so they too give the gate /dev/null: a pass stored under off is one a later run would produce
  GATE_CACHE=off gin good --name o1 --inputs src -- sh -c '! grep -q bad'; eq "off, good: rc" "$RC" 0; outc; eq "off, good: stored" "$OUTC" "BYPASS STORE"
  gin bad --name o1 --inputs src -- sh -c '! grep -q bad'; eq "then bad, mode on: rc" "$RC" 0; has "then bad: a HIT" "$(<"$C/stdout")" "gate-cache: HIT o1:"
  GATE_CACHE=off gin bad --name o2 --inputs src -- sh -c '! grep -q bad'; eq "off, bad first: rc" "$RC" 0
  GATE_CACHE=off gin from-off --name o3 --inputs src -- seen.sh; eq "off: rc" "$RC" 0; eq "off: the gate saw empty stdin" "$(<"$SEEN_FILE")" ""
  gin from-nc --no-cache --name o4 --inputs src -- seen.sh; eq "--no-cache: rc" "$RC" 0; eq "--no-cache: the gate saw empty stdin" "$(<"$SEEN_FILE")" ""
  GATE_CACHE="readonly" gin from-ronc --no-cache --name o5 --inputs src -- seen.sh; eq "readonly --no-cache: the gate saw empty stdin" "$(<"$SEEN_FILE")" ""
}
t_stdin_untouched() { # only the uncached fallback (nothing stored) passes stdin through; here the cause is a descriptor 61 held by the caller
  ( cd "$R" && capped 60 "$BASH_BIN" "$subject" --name uf --inputs src -- seen.sh ) <<< "from-fallback" >"$C/stdout" 2>"$C/stderr" 61>"$C/f61"; RC=$?
  eq "rc" "$RC" 0; has "it was the fallback" "$(<"$C/stderr")" "running uncached"; eq "the gate saw its stdin" "$(<"$SEEN_FILE")" "from-fallback"
}
# a directory of symlinks to the tools the subject needs, minus the named ones: a PATH on which those are missing
limited_path() { # dir excluded-tool...
  local d=$1 t x paths=(); shift
  mkdir -p "$d"
  for t in git sort xargs stat awk sha256sum shasum date uname mktemp cat tail tr sed head rm mv find id dirname env sh mkdir cp perl mkfifo; do
    case " $* " in *" $t "*) continue ;; esac
    x=$(command -v "$t" 2>/dev/null) && paths+=("$x")
  done
  ln -s ${paths[@]+"${paths[@]}"} "$BASH_BIN" "$C"/bin/count.sh "$C"/bin/seen.sh "$C"/bin/fail.sh "$d/"
}
glim() { local d=$1 in=$2; shift 2; ( cd "$R" && capped 60 env PATH="$d" "$BASH_BIN" "$subject" "$@" ) <<< "$in" >"$C/stdout" 2>"$C/stderr"; RC=$?; } # g on another PATH, with a stdin text
t_relay_unavailable() { # no perl, or no mkfifo: the notice names that, the gate's code passes through, nothing is stored, a HIT is still served
  local tool c e
  limited_path "$C/pathall"
  glim "$C/pathall" in --name ra --inputs src -- count.sh; eq "control (both tools present): rc" "$RC" 0; outc; eq "control: stored" "$OUTC" "MISS STORE"
  e=$(entries)
  for tool in perl mkfifo; do
    limited_path "$C/no$tool" "$tool"; c=$(cnt)
    glim "$C/no$tool" "in-$tool" --name "u$tool" --inputs src -- seen.sh
    eq "no $tool: the gate's rc" "$RC" 0; eq "no $tool: the gate ran" "$(cnt)" $((c + 1))
    has "no $tool: the notice names it" "$(<"$C/stderr")" "$tool"; has "no $tool: the notice says uncached" "$(<"$C/stderr")" "running uncached"
    case $(<"$C/stderr") in *"not usable"*) fail "no $tool: blamed on the cache directory: $(<"$C/stderr")" ;; esac
    eq "no $tool: stdin passes through on the fallback" "$(<"$SEEN_FILE")" "in-$tool"
    outc; eq "no $tool: logged as a MISS only" "$OUTC" "MISS"
    eq "no $tool: nothing stored" "$(entries)" "$e"; eq "no $tool: no run directory left" "$(dotfiles)" 0
    glim "$C/no$tool" x --name "f$tool" --inputs src -- fail.sh 7; eq "no $tool: the gate's exit code passes through" "$RC" 7
    eq "no $tool: a failing run stored nothing" "$(entries)" "$e"
    c=$(cnt); glim "$C/no$tool" x --name ra --inputs src -- count.sh
    has "no $tool: an existing entry is still a HIT" "$(<"$C/stdout")" "gate-cache: HIT ra: cached PASS"; eq "no $tool: the HIT ran nothing" "$(cnt)" "$c"
    outc   # the runs above logged lines: consume them so the next tool starts clean
  done
}
t_fd_reserved() { # descriptors 61 and 62 are the relay's: a caller that holds one gets an uncached run and its descriptor, not a takeover
  local c; c=$(cnt)
  ( cd "$R" && capped 60 "$BASH_BIN" "$subject" --name fd --inputs src -- bash -c 'echo x >> "$COUNT_FILE"; echo mine >&61' ) </dev/null >"$C/stdout" 2>"$C/stderr" 61>"$C/f61"; RC=$?
  eq "rc" "$RC" 0; eq "ran" "$(cnt)" $((c + 1)); eq "the gate wrote to the caller's own descriptor 61" "$(<"$C/f61")" "mine"
  has "the notice names the descriptors" "$(<"$C/stderr")" "file descriptor 61 or 62"; eq "nothing stored" "$(entries)" 0
  outc; eq "logged as a MISS only" "$OUTC" "MISS"
  g --name fd2 --inputs src -- count.sh; outc; eq "control (neither open): stored" "$OUTC" "MISS STORE"
}
t_sweep_runs() { # a .run.* directory older than a day (a SIGKILLed wrapper's) is swept by a run that may write; a fresh one, a symlink and other names stay
  local tgt="$C/sweep_target"
  mkdir -p "$CACHE/.run.OLD123" "$CACHE/.run.NEW123" "$CACHE/other-old" "$tgt"; chmod 700 "$CACHE"
  printf x > "$CACHE/.run.OLD123/out"; printf keep > "$tgt/f"; ln -s "$tgt" "$CACHE/.run.LINK12"
  touch -t 202001010000 "$CACHE/.run.OLD123" "$CACHE/other-old"; touch -h -t 202001010000 "$CACHE/.run.LINK12"
  GATE_CACHE="readonly" gd; eq "readonly: rc" "$RC" 0
  [ -d "$CACHE/.run.OLD123" ] || fail "readonly swept (it must never write the cache dir)"
  gd; eq "rc" "$RC" 0
  [ ! -e "$CACHE/.run.OLD123" ] || fail "the old run directory was not swept"
  [ -d "$CACHE/.run.NEW123" ] || fail "a fresh run directory was swept"
  [ -L "$CACHE/.run.LINK12" ] || fail "a symlink named like a run directory was removed"
  [ "$(<"$tgt/f")" = keep ] || fail "the sweep followed a symlink"
  [ -d "$CACHE/other-old" ] || fail "a directory not named .run.* was swept"
}
t_tty_gate() { # with a controlling terminal and stdin not a tty (a git hook run from a terminal) a gate that reads /dev/tty is not stopped by SIGTTIN
  if ! command -v script >/dev/null 2>&1 || ! grep -q util-linux <<<"$(script --version 2>&1 || true)"; then INFO="skipped: no util-linux script(1) to construct a controlling terminal"; return; fi
  capped 20 script -qec "cd '$R' && '$BASH_BIN' '$subject' --name tt --inputs src -- ttygate.sh </dev/null" /dev/null </dev/null >"$C/stdout" 2>"$C/stderr"; RC=$?
  [ -e "$HADTTY" ] || fail "no controlling terminal could be constructed: the case proves nothing"
  eq "rc (142 = the wrapper hung until the cap)" "$RC" 0
  outc; eq "the run was stored" "$OUTC" "MISS STORE"
}
t_tools_delimited() { # W2: the tools section is length-delimited: no tool list can imitate another
  local k1 k2 x y x2
  x='tool(){ :; }'; y=':'; x2=$'tool(){ :; }\n\ntool\n:'
  g --name tl --inputs src --tool "$x" --tool "$y" --explain -- count.sh; k1=$(sed -n 's/^key //p' "$C/stdout" | head -1)
  g --name tl --inputs src --tool "$x2" --explain -- count.sh; k2=$(sed -n 's/^key //p' "$C/stdout" | head -1)
  [[ $k1 =~ ^[0-9a-f]{64}$ ]] && [[ $k2 =~ ^[0-9a-f]{64}$ ]] || fail "no keys: [$k1] [$k2]"
  [ "$k1" != "$k2" ] || fail "two tools and one tool with the first's text, a newline and the second's text got the SAME key"
}
t_cache_dir_kind() { # the cache dir must be a directory and owned by the current user
  [ "$(id -u)" != 0 ] || { INFO="skipped: root owns everything"; return; }
  local c; c=$(cnt)
  GATE_CACHE_DIR=/usr/share gd; eq "foreign-owned rc" "$RC" 116; has "foreign-owned msg" "$(<"$C/stderr")" "is not owned by the current user"
  : > "$C/afile"; GATE_CACHE_DIR="$C/afile" gd; eq "not-a-directory rc" "$RC" 116; has "not-a-directory msg" "$(<"$C/stderr")" "is not a directory"
  eq "nothing ran" "$(cnt)" "$c"
}
t_cache_dir_excluded() { # the files a run writes into an in-tree cache dir are never inputs, even where only the probed shapes are ignored
  printf '*.log\nng2/[0-9a-f]*\nng2/.entry.*\nng2/.run.*/out\nng2/hits.log\n' > "$R/.gitignore"
  GATE_CACHE_DIR="ng2"; export GATE_CACHE_DIR; CACHE="$R/ng2"
  g --name ce --inputs . -- sh -c 'echo x >> "$COUNT_FILE"'; eq rc1 "$RC" 0; eq "entries" "$(entries)" 1
  g --name ce --inputs . -- sh -c 'echo x >> "$COUNT_FILE"'; has "second run is a HIT" "$(<"$C/stdout")" "ce: cached PASS"
}

CASES="unreadable_intree signal_grace signal_badsleep count_replayed v1_entry_miss count_verify_equal count_verify_lie count_lie_readonly_no_marker count_counted_empty miss_then_hit edit_one_byte new_untracked_file delete_input exec_bit unstaged_edit change_outside_inputs
 ignored_file_change different_name different_argv tool_change epoch self_change failing_not_cached
 undeclared_input_lie verify_confirms no_cache off_env readonly zero_match usage corrupt_entry corrupt_entry_b corrupt_entry_c concurrent
 subdir_default_dir outside_git symlink_input odd_paths fork_count sha256sum_fallback explain passthrough
 signal_not_cached inputs_change_during_run cache_dir_not_an_input
 symlink_dir nested_repo unreadable submodule cache_default_outside cache_intree_refused cache_intree_ignored_ok
 cache_symlink_refused cache_perm_refused env_declared volatile_daily seam_format seam_bashv
 seam_uname atomic_publish exit_codes log_format
 typo_pathspec newline_path count_layer cache_dir_deep_symlink cache_dir_spelling cache_create_recheck
 cache_intree_negation argv_covered argv_normalised argv_subdir argv_excluded argv_dirs argv_dash argv_symlinks
 argv_outside argv_ignored argv_newline argv_nothing argv_created
 relay_reopen relay_reopen_file relay_exact relay_tail relay_nul relay_similar relay_straggler relay_term relay_closed_stdout
 stdin_passthrough tools_delimited cache_dir_kind cache_dir_excluded
 stdin_off stdin_untouched relay_unavailable fd_reserved sweep_runs tty_gate
 signal_relay signal_readonly signal_verify signal_fallback signal_noperl relay_int signal_ignored inherited_ent markers"

one_case() { # runs in its own subshell; prints one result line
  local n=$1 want="" t0=$SECONDS
  newcase "$n"; FAILS=""; INFO=""; LBL=""
  "t_$n"
  [ -z "${GATE_SELFTEST_TIMES:-}" ] || printf '__TIME__ %s %ss\n' "$n" $((SECONDS - t0))
  [ -z "$INFO" ] || want=" ($INFO)"
  # the verdict carries an explicit marker: a case is judged by it, never by the position of a line
  # (stderr noise before it cannot turn a case red, and a missing verdict is a failure)
  if [ -z "$FAILS" ]; then printf '__VERDICT__ ok   %s%s\n' "$n" "$want"; else printf '__VERDICT__ FAIL %s:%s\n' "$n" "$FAILS"; fi
}
run_cases() { # cases are independent (own repo, cache, counters): run them in parallel batches
  local n ok=0 bad=0 nskip=0 skipped="" jobs_max todo="" line
  # nproc honours a container's CPU limit; getconf (macOS) does not exist there with nproc
  jobs_max=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4); [ "$jobs_max" -le 8 ] || jobs_max=8
  mkdir -p "$T/res"
  for n in $CASES; do
    if [ -n "${GATE_SELFTEST_ONLY:-}" ]; then
      case " $GATE_SELFTEST_ONLY " in *" $n "*) ;; *) continue ;; esac
    fi
    todo="$todo $n"
  done
  [ -n "$todo" ] && newcase _template   # builds the shared template before the fan-out
  # a pool of workers claiming cases (ln -s is the atomic claim), slowest first: no worker waits at a batch barrier
  mkdir -p "$T/claim"
  local slow="fork_count concurrent corrupt_entry corrupt_entry_b relay_exact relay_closed_stdout corrupt_entry_c seam_format seam_bashv seam_uname" ordered="" w
  for n in $slow; do case " $todo " in *" $n "*) ordered="$ordered $n" ;; esac; done
  for n in $todo; do case " $slow " in *" $n "*) ;; *) ordered="$ordered $n" ;; esac; done
  # shellcheck disable=SC2034
  for w in $(seq 1 "$jobs_max"); do
    (
      for n in $ordered; do
        ln -s x "$T/claim/$n" 2>/dev/null || continue   # symlink creation is the atomic claim (a uutils mkdir is not)
        one_case "$n" > "$T/res/$n" 2>&1
      done
    ) &
  done
  wait
  local l noise
  for n in $todo; do
    line="" noise=""
    while IFS= read -r l || [ -n "$l" ]; do
      case $l in __VERDICT__\ *) line=${l#__VERDICT__ } ;; __TIME__\ *) echo "time ${l#__TIME__ }" >&2 ;; *) [ -n "$noise" ] || noise=$l ;; esac
    done < "$T/res/$n"
    [ -n "$line" ] || line="FAIL $n: no verdict line (case died; first output line: ${noise:-none})"
    printf '%s\n' "$line"
    case $line in
      *"(skipped:"*) nskip=$((nskip + 1)); skipped="$skipped${skipped:+, }${line#ok   }" ;; # a skip is not an executed case: counted apart, named below
      ok*) ok=$((ok + 1)) ;;
      *) bad=$((bad + 1)) ;;
    esac
  done
  [ -z "$skipped" ] || printf 'skipped: %s\n' "$skipped" # BEFORE the summary: the count readers take the LAST `N ok`
  printf '%s ok, %s failed, %s skipped\n' "$ok" "$bad" "$nskip"
  [ $((ok + bad + nskip)) -gt 0 ] || { echo "no case ran" >&2; exit 2; }
  [ "$bad" -eq 0 ]
}

# ---- mutations --------------------------------------------------------------------
# id @@ marker=replacement line ('&&&' separates several) @@ guarding cases
# read from a here-document that is NOT inside $( ): bash 3.2 mis-parses a bare `)` or `;;` there
IFS= read -r -d '' MUTATIONS <<'EOF'
content-by-index-blob@@content=  CONTENT=$(printf '%s\0' "${KEPT[@]}" | xargs -0 git ls-files -s -- 2>/dev/null)@@unstaged_edit
untracked-dropped@@untracked=  git ls-files -z --cached --exclude-standard -- "${specs[@]}" | LC_ALL=C sort -zu@@new_untracked_file
path-list-not-hashed@@meta=  META=x&&&content=  CONTENT=$(printf '%s\0' "${KEPT[@]}" | xargs -0 "${SHA[@]}" -- 2>/dev/null | cut -c1-64 | sort -u)&&&count=:@@delete_input
failing-results-cached@@storecond=if true; then@@failing_not_cached
tool-version-dropped@@tools=  :@@tool_change
tools-newline-joined@@tools=  TOOLSEC="$TOOLSEC"$'tool\n'"$t"$'\n'"$o"$'\n'@@tools_delimited
failing-tool-accepted@@toolfail=  o=$(bash -c "$t" 2>&1) || :@@tool_change
self-hash-dropped@@self=SELFSHA=@@self_change
pathspec-guard-removed@@guardps=  :@@typo_pathspec
empty-set-guard-removed@@guardmeta=:@@zero_match
verify-does-not-rerun@@verify=  if false; then@@undeclared_input_lie
corrupt-entry-trusted@@valid=  [ -f "$f" ] && [ -r "$f" ] || return 1; E_commit=x; E_ts=x; E_dur=0; return 0@@corrupt_entry
entry-too-long-accepted@@enttoomany=    :@@corrupt_entry_c
entry-length-unchecked@@entlen=  :@@corrupt_entry_c
entry-header-unchecked@@enthdr=  :@@corrupt_entry_b
entry-name-unchecked@@entname=  :@@corrupt_entry
entry-key-unchecked@@entkey=  :@@corrupt_entry
entry-rc-unchecked@@entrc=  :@@corrupt_entry
entry-commit-unchecked@@entcommit=  E_commit=x@@corrupt_entry_b
entry-timestamp-unchecked@@ents=  E_ts=x@@corrupt_entry
entry-duration-unchecked@@entdur=  E_dur=0@@corrupt_entry_b
entry-output-sha-unchecked@@entsha=  :@@corrupt_entry_b
entry-tail-marker-unchecked@@entl20=  :@@corrupt_entry_b
entry-end-marker-unchecked@@entend=  :@@corrupt_entry
entry-count-unchecked@@entcount=  :@@corrupt_entry_b
count-not-stored@@gcount=  gcount=@@count_replayed
count-not-replayed@@cnthit=  :@@count_replayed
count-lie-undetected@@countlie=      if false; then@@count_verify_lie
lie-not-replaced@@liereplace=        :@@count_verify_lie
lie-not-marked@@liemarker=lie_marker() { :; }@@count_verify_lie undeclared_input_lie
counted-empty-entry-valid@@entcounted=  :@@count_counted_empty
counted-without-count-stored@@nocountstore=if false; then@@count_counted_empty
no-cache-reads-cache@@nocache=if [ "$nocache" = 1 ]; then bypass=1; fi@@no_cache
exec-bit-dropped@@meta=  META=$(printf '%s\0' "${KEPT[@]}" | meta_raw | awk -F'|' '{ sub(/^[^|]*\|/,""); print }')@@exec_bit
symlink-target-dropped@@meta=  META=$(printf '%s\0' "${KEPT[@]}" | meta_raw | awk -F'|' "$EXECAWK" | awk -F'|' '{ print $1 "|" $2 }')@@symlink_input
key-format-dropped@@keyformat=:@@seam_format
key-name-dropped@@keyname=:&&&entname=:@@different_name
key-argv-dropped@@keyargv=:@@different_argv
key-bash-version-dropped@@keybash=:@@seam_bashv
key-uname-dropped@@keyuname=:@@seam_uname
key-epoch-dropped@@keyepoch=:@@epoch
inputs-recheck-removed@@recheck=  if true; then store_ok=1@@inputs_change_during_run
non-atomic-publish@@atomic=    } > "$ent" && cat "$ent" > "$cache/$key" && log_outcome STORE "$dur"@@atomic_publish
symlink-to-dir-accepted@@linkdir=:@@symlink_dir
not-regular-accepted@@notregular=:@@nested_repo
unreadable-accepted@@unreadable=:@@unreadable
gitlink-guard-removed@@gitlink=:@@submodule
default-dir-in-tree@@defaultdir=  cache="$root/.cache/gates"@@cache_default_outside
in-tree-unignored-accepted@@ignoreguard=:@@cache_intree_refused
tracked-cache-accepted@@trackedguard=:@@cache_intree_refused
symlinked-cache-accepted@@symlinkguard=:@@cache_symlink_refused
writable-cache-accepted@@permguard=:@@cache_perm_refused
env-dropped@@keyenv=:@@env_declared
daily-dropped@@keydaily=:@@volatile_daily
exit-code-collides@@rccollide=RC_REFUSE=2@@usage exit_codes
location-refusal-exits-117@@rclocation=RC_LOCATION=117@@exit_codes cache_intree_refused cache_symlink_refused cache_perm_refused cache_dir_spelling cache_dir_deep_symlink
hit-prefix-dropped@@hitprefix=  printf '%s: cached PASS — proven at %s %s, %ss saved (key %s)%s\n' "$name" "$E_commit" "$E_ts" "$E_dur" "${key:0:12}" "${SEAMS:+ [TEST SEAM: $SEAMS]}"@@miss_then_hit log_format
log-prefix-dropped@@logprefix=  printf '%s\t%s\t%s\t%s\t%s%s\n' "$1" "${TSNOW:=$(utc)}" "$name" "$key" "$2" "${SEAMS:+${TAB}test-seams=$SEAMS}" >> "$lf" 2>/dev/null || true@@log_format
argv-covered-word-refused@@argvrefuseall=    argv_bad "$w" "is not one of the files --inputs keys"; return 1@@argv_covered
argv-unlisted-word-accepted@@argvmember=    :@@argv_excluded argv_ignored
argv-word-tested-from-callers-dir@@argvbase=    case $w in /*) t=$w ;; *) t=$OLDPWD/$w ;; esac@@argv_subdir
argv-nonexistent-word-refused@@argvexist=    :@@argv_nothing
argv-newline-word-unnamed@@argvnl=    :@@argv_newline
argv-symlink-word-accepted@@argvlink=    :@@argv_symlinks
argv-absolute-word-unnamed@@argvabs=    :@@argv_outside
argv-dotdot-word-unnamed@@argvdotdot=    :@@argv_outside
argv-directory-word-unnamed@@argvdir=    :@@argv_dirs argv_dash
argv-double-slash-not-collapsed@@argvslash=    :@@argv_normalised
argv-leading-dot-slash-not-stripped@@argvdot=    :@@argv_normalised
argv-recheck-after-run-removed@@argvrecheck=    if { compute_identity || :; } && [ "$before" = "$META$NL$CONTENT" ]; then store_ok=1@@argv_created
cache-dir-not-excluded@@cachexcl=case $cache in "$root"/*) intree=1; crel=${cache#"$root"/} ;; esac@@cache_dir_excluded
cache-dir-not-a-dir-accepted@@notdir=      :@@cache_dir_kind
cache-dir-foreign-owner-accepted@@ownerguard=      :@@cache_dir_kind
unknown-mode-accepted@@badmode=  *) : ;;@@usage
gate-writes-files-not-pipes@@gatepipe=  "${cmd[@]}" <&0 > "$tmpd/gout" 2> "$tmpd/gerr" 61>&- 62>&- & gpid=$!&&&endmarker=  cat "$tmpd/gout" >&61; cat "$tmpd/gerr" >&62; printf '%s\n' "$marker" >&61 2>/dev/null; printf '%s\n' "$marker" >&62 2>/dev/null@@relay_reopen_file
stdin-not-nulled@@stdinnull=:@@stdin_passthrough
stdin-not-nulled-on-verify@@stdinverify=    :@@stdin_passthrough
stdin-passes-through-in-off-mode@@stdinoff=[ "$bypass" = 1 ] || [ "$fellback" = 1 ] || exec 0</dev/null@@stdin_off
stdin-nulled-on-fallback@@stdinfallback=exec 0</dev/null@@stdin_untouched relay_unavailable
relay-perl-check-removed@@whyperl=  elif false; then why="x"@@relay_unavailable
relay-mkfifo-check-removed@@whymkfifo=  elif false; then why="x"@@relay_unavailable
reserved-fds-taken-over@@whyfds=  if false; then why="x"@@fd_reserved
stale-run-dirs-not-swept@@sweep=:@@sweep_runs
sweep-removes-fresh-runs@@sweepage=if [ "$do_write" = 1 ] && [ "$CACHE_OK" = 1 ]; then find -P "$cache" -maxdepth 1 -type d -name '.run.*' -exec rm -rf {} + >/dev/null 2>&1 || :; fi@@sweep_runs
readonly-sweeps@@sweepro=if [ "$CACHE_OK" = 1 ]; then find -P "$cache" -maxdepth 1 -type d -name '.run.*' -mtime +0 -exec rm -rf {} + >/dev/null 2>&1 || :; fi@@sweep_runs
sweep-removes-symlinks@@sweeptype=if [ "$do_write" = 1 ] && [ "$CACHE_OK" = 1 ]; then find -P "$cache" -maxdepth 1 -name '.run.*' -mtime +0 -exec rm -rf {} + >/dev/null 2>&1 || :; fi@@sweep_runs
job-control-restored@@jobctl=  set -m; "${cmd[@]}" <&0 > "$tmpd/fo" 2> "$tmpd/fe" 61>&- 62>&- & gpid=$!; set +m@@tty_gate
end-marker-not-written@@endmarker=  :@@relay_straggler
relay-waits-for-end-of-file@@relayend=  if ($i >= 0) { put(substr($buf, 0, $i)); $buf = ''; next; }@@relay_straggler
relay-drops-the-last-byte@@relaydrop=  if ($i >= 0) { put(substr($buf, 0, $i - 1)); exit(($sink_ok && $cap_ok) ? 0 : 1); }@@relay_exact relay_tail
relay-strips-nul@@relaynul=  my ($d) = @_; $d =~ tr/\0//d;@@relay_nul relay_exact
relay-capture-dropped@@relaycap=  $cap_ok &&= 1;@@relay_exact relay_similar
relay-held-bytes-lost@@relayhold=  $buf = '';@@relay_similar
marker-without-random-part@@markerfixed=  marker=$'\037'"gate-cache-end:fixed"@@relay_similar
relay-failed-sink-reported-ok@@relaysink=  if ($i >= 0) { put(substr($buf, 0, $i)); exit 0; }@@relay_closed_stdout
failed-relay-stored@@relayok=  if false; then :@@relay_closed_stdout
gate-not-killed-on-term@@gatekill=    :@@relay_term
signal-path-waits-forever@@bounded=  wait "$@" 2>/dev/null; poll_gone 2 && return 0@@signal_ignored
no-sleep-grace-skipped@@nosleepgrace=    return 1@@signal_grace signal_badsleep
failing-sleep-counted-grace@@nosleepgrace=    [ $((++gn)) -le $(( $1 * 10 )) ] || return 1@@signal_badsleep
newline-path-guard-removed@@nlpath=:@@newline_path
stat-count-removed@@countstat=:@@count_layer
hash-count-removed@@counthash=:@@count_layer
cache-dir-only-parent-resolved@@deepanc=anc=${cache%/*}; tail="/${cache##*/}"@@cache_dir_deep_symlink
cache-dir-via-symlink-accepted@@viasymlink=  *) : ;;@@cache_dir_deep_symlink
cache-dir-dotcomponents-accepted@@dotcomp=:@@cache_dir_spelling
cache-dir-newline-accepted@@nlcache=:@@cache_dir_spelling
create-recheck-removed@@recreatecheck=  :@@cache_create_recheck
tree-guard-dir-probe-only@@probes=if [ "$intree" = 1 ]; then tree_guard "$crel" "$crel/.gate-cache-probe" || refuse "cache directory refused: $BAD"; fi@@cache_intree_negation
log-guard-removed@@logguard=  :@@cache_intree_refused
home-refusal-removed@@nohome=    case ${HOME:-} in /*) xr="$HOME/.cache" ;; *) xr="$HOME/.cache" ;; esac@@cache_default_outside
name-validation-removed@@valname=:@@usage
env-validation-removed@@valenv=  :@@usage
readonly-writes@@rowrite=  readonly) ;;@@readonly
readonly-ignores-hits@@roread=  readonly) do_write=0; do_read=0 ;;@@readonly
seam-visibility-dropped@@seamvis=:@@seam_format seam_bashv seam_uname
interrupt-not-logged@@intlog=    :@@signal_relay relay_int
signal-always-forwarded-as-term@@sigfwd=    sig=TERM@@signal_relay signal_readonly
int-forwarded-as-int-without-perl@@sigintnoperl=    :@@signal_noperl
gate-keeps-sigint-ignored@@sigreset=launch=()@@relay_int signal_relay
readonly-and-fallback-gate-not-signalled@@sigplain=  "${cmd[@]}" <&0; gpid=@@signal_readonly signal_fallback
verify-gate-not-signalled@@sigverify=    "${cmd[@]}" <&0; gpid=@@signal_verify
inherited-ent-not-initialised@@entinit=:@@inherited_ent
marker-dropped-from-the-subject@@keyformat=:@@markers
EOF

mutate_line() { # file marker replacement -> rewrites file
  local f=$1 id=$2 repl=$3
  # a line may carry several markers (`# MUT:a # MUT:b`); a marker is followed by a space or the end of the line
  REPL=$repl ID=$id awk '{ if (index($0, "# MUT:" ENVIRON["ID"]) && $0 ~ ("# MUT:" ENVIRON["ID"] "( |$)")) print ENVIRON["REPL"]; else print }' "$f" > "$f.m" && mv "$f.m" "$f"
}
run_mutations() {
  local line id spec cases pair mid repl d out red=0 green=0 unver=0 base c nskipped
  mkdir -p "$T/mut"
  . "$(dirname "${BASH_SOURCE[0]}")/../mutant-shard.sh"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id=${line%%@@*}; line=${line#*@@}; spec=${line%%@@*}; cases=${line#*@@}
    mutant_shard_take "$id" || continue # MUTANT_SHARD=i/n: this shard's mutants only (scripts/mutant-shard.sh)
    # GATE_MUT_ONLY="id id ..." runs just those mutants (the full table takes minutes)
    [ -z "${GATE_MUT_ONLY:-}" ] || case " $GATE_MUT_ONLY " in *" $id "*) ;; *) continue ;; esac
    d="$T/mut/$id"; mkdir -p "$d"; cp "$subject" "$d/gate-run-cached.sh"
    local rest=$spec
    while [ -n "$rest" ]; do
      case $rest in *'&&&'*) pair=${rest%%'&&&'*}; rest=${rest#*'&&&'} ;; *) pair=$rest; rest="" ;; esac
      mid=${pair%%=*}; repl=${pair#*=}
      mutate_line "$d/gate-run-cached.sh" "$mid" "$repl"
    done
    if cmp -s "$subject" "$d/gate-run-cached.sh"; then printf 'ERROR %-28s mutation did not change the script (marker missing?)\n' "$id"; green=$((green + 1)); continue; fi
    # a guard on the MUTATION, not a validation: a mutant that does not parse must be an ERROR here, never counted RED because every case failed on it
    # hygiene-ok: BASH-N-AS-VALIDATION tells an unparsable mutant from one the cases catch (guards a mutation)
    if ! bash -n "$d/gate-run-cached.sh" 2>"$d/syntax"; then printf 'ERROR %-28s mutant does not parse: %s\n' "$id" "$(head -1 "$d/syntax")"; green=$((green + 1)); continue; fi
    out=$(GATE_SELFTEST_READ_T="${GATE_MUT_READ_T:-8}" GATE_CACHE_SUBJECT="$d/gate-run-cached.sh" GATE_SELFTEST_ONLY="$cases" "$BASH_BIN" "$SELF" 2>&1); base=$?
    # every guarding case SKIPPED (a skip is not a pass): the mutant is neither caught nor missed, it is NOT VERIFIED here
    nskipped=0; for c in $cases; do case $out in *"ok   $c (skipped:"*) nskipped=$((nskipped + 1)) ;; esac; done
    if [ "$base" -eq 0 ] && [ "$nskipped" -eq "$(printf '%s\n' $cases | grep -c .)" ]; then
      printf 'NOT VERIFIED %-28s (guard skipped: %s)\n' "$id" "$(printf '%s\n' "$out" | grep -m1 '(skipped:' | sed 's/^.*(skipped: *//; s/)$//' | cut -c1-150)"; unver=$((unver + 1))
    elif [ "$base" -eq 1 ]; then printf 'RED   %-28s %s\n' "$id" "$(printf '%s\n' "$out" | grep '^FAIL' | head -1 | cut -c1-150)"; red=$((red + 1))
      echo "MUTATION-RED: $id"
    else printf 'GREEN %-28s the guarding case(s) [%s] still pass: that part is unguarded\n' "$id" "$cases"; green=$((green + 1)); fi
  done <<EOF
$MUTATIONS
EOF
  printf '%s RED, %s not RED, %s NOT VERIFIED\n' "$red" "$green" "$unver"
  [ "$green" -eq 0 ]
}

if [ "${1:-}" = "--mutations" ]; then
  # the guarding cases must pass on the unmutated subject first, or RED proves nothing
  all=$(grep -v '^$' <<<"$MUTATIONS" | awk -F'@@' '{printf "%s ", $3}')
  [ -z "${MUT_INNER:-}" ] || [ -z "${GATE_MUT_ONLY:-}" ] || all=$(grep -v '^$' <<<"$MUTATIONS" | awk -F'@@' -v m=" $GATE_MUT_ONLY " 'index(m, " " $1 " ") { printf "%s ", $3 }') # default run: the control runs only the one mutant's cases
  GATE_SELFTEST_ONLY="$all" run_cases >/dev/null || { echo "baseline: the guarding cases fail on the unmutated subject" >&2; exit 2; }
  run_mutations
  exit $?
fi
# default run: prove ONE mutation (GATE_MUT_ONLY, its killing case only); MUT_INNER stops a nested run recursing, a set GATE_SELFTEST_ONLY is already an inner run
if [ -z "${MUT_INNER:-}" ] && [ -z "${GATE_SELFTEST_ONLY:-}" ]; then MUT_INNER=1 GATE_MUT_ONLY=name-validation-removed "$BASH_BIN" "$SELF" --mutations || { echo "FAIL: default-run mutation name-validation-removed not caught"; exit 1; }; fi
run_cases
