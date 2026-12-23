#!/usr/bin/env bash
# lint-parallel.sh -- shellcheck over every tracked *.sh: real files, one per call, in parallel.
# No verdict is shared between files; a verdict is remembered between runs only through the content-addressed cache (CACHE below).
#
# WHAT IS LINTED (a definition, not an optimisation). THE CONTRACT IS OVER REAL FILES: for
# every tracked `*.sh` (`git ls-files -z '*.sh'`: the set CI sees; a file is covered the
# moment it is staged) take its real path (every symlink followed). Each distinct real file
# is linted exactly ONCE, by its repo-relative real path, with `shellcheck -x -S <sev> --
# <path>` from the repo root, working-tree content. A tracked symlink is not a separate
# script: it IS its target. The summary line says so: `N real file(s) linted for M tracked
# path(s); K symlink(s) resolve to a file already linted`. Findings are printed under the
# real path, followed by `also reachable as: <links>`.
#   - a tracked *.sh symlink whose target is outside the repo root, dangling, or a
#     directory: exit 2 naming it (the lint does not read outside the tree);
#   - a link to an in-repo file that is not tracked: the target is linted anyway and
#     `note: <link> -> <target> (target is not tracked)` goes to stderr; a clean run stays 0;
#   - a link whose target name does not end in .sh is still linted (it is reachable as a script).
#
# NO VERDICT IS SHARED between different real files, even byte-identical ones. An earlier
# version hashed contents and shared one verdict between equal copies; to do that soundly it
# had to predict everything shellcheck reads (rc files, source-path, ignored or binary
# sourced files, links out of the tree, abbreviated options) and four review rounds each
# found one more thing it could not see. shellcheck applies its rc files and options itself,
# so this tool no longer needs to know. Measured on this repo (2026-11-27): of 176 tracked
# *.sh, 25 are symlinks to another tracked script, and 22 invocations would have been saved
# by sharing between byte-identical REAL files (761 KB in all). Those files are linted
# separately on purpose, INCLUDING the second copy of the largest script (verify-standard.sh,
# 386 KB, about 3.7 s of CPU).
#
# A DEFINITION, NOT A PROOF OF EQUIVALENCE: a symlinked script that sources directory-
# relatively (source-path=SCRIPTDIR, dirname "$0") is checked only against its real
# directory's siblings; a link in another directory with different siblings is not checked.
# (shellcheck resolves that keyword from the path as given; measured on 0.11.0.)
#
# A link target is read exactly (readlink -n; a newline belonging to the name is kept). Exit 2,
# naming the link, when the link's own name, its target, or any intermediate LINK on the way
# contains a newline or a tab (a physically resolved path that is clean is linted), when the
# target is empty, or when the chain is longer than 40 links. Directories on the way are resolved physically (`d/..` after a symlinked `d`).
#
# -x PER FILE: shellcheck follows what a file sources, so a verdict never depends on who
# shares a command line. That is LOOSER than the old single-call recipe in two cases: a script
# sourcing a TRACKED NON-.sh file or an UNTRACKED file is followed and can be clean where the
# old recipe printed a false positive (SC2154). Consequence: an untracked or out-of-tree
# sourced file can make the local verdict differ from CI's, which has only the clone.
#
# COST. One shellcheck per real file: the invocation count is the cost driver (151 for 176
# tracked paths here); the largest file, verify-standard.sh, dominates and is the floor. CPU
# seconds of one run are in the Makefile comment (machine and load stated there). No
# wall-clock promise: it depends on load.
#
# TIMEOUT. A shellcheck that runs longer than LINT_FILE_TIMEOUT seconds (default 60) is
# signalled by a per-file watchdog (TERM, then KILL after 1 s; no GNU timeout: not on stock
# macOS) and the run exits 2 with `timeout: <path>`: a tool error, never a pass and never a
# finding. Which of the two happened is ONE atomic fact: the watchdog and the worker race to
# exclusively create the same file ($T/to.N); the watchdog does it BEFORE it signals, so a shellcheck that
# dies on the signal (or exits 0 on it) is `timeout` every time and never `exit 137`, and a
# file that finished first is classified by its own exit status. When the file finishes first,
# the watchdog and its sleep (their own process group) are killed with KILL and reaped; when
# the watchdog wins, the worker waits for its TERM -> KILL to complete.
#
# Usage: lint-parallel.sh   (from anywhere inside the work tree)
#   LINT_JOBS          parallel shellcheck processes: default min(4, cores), and no more
#                      than a cgroup v2 CPU quota.
#   LINT_SEVERITY      default warning (the -S argument).
#   LINT_FILE_TIMEOUT  seconds per shellcheck, default 60.
#   LINT_CACHE         on (default) | readonly | verify | off; falls back to GATE_CACHE. LINT_CACHE_DIR: where (see the CACHE block).
# Exit: 0 every real file clean; 1 findings; 2 tool or usage error (shellcheck missing, zero
# files, unreadable input, a link out of the tree / dangling / to a directory, a path with a
# newline or tab, shellcheck exit >= 2 or killed, a timeout). 2 wins over 1. Output is in
# real-path order for any job count. INT, TERM and HUP send TERM to the workers' process
# group, wait at most 1 s, send KILL to what is left, remove the temp dir and exit 130 / 143 /
# 129. SIGKILL of this script cannot be handled: it orphans the workers and can leave a
# $TMPDIR/lint-parallel.* dir. A grandchild that creates its own session survives a signal.
# K in the summary counts links to a tracked file; links to an untracked file (linted only
# through the link) are counted and worded separately.
set -uo pipefail

sev=${LINT_SEVERITY:-warning}
command -v shellcheck >/dev/null || { echo "shellcheck missing -- brew install shellcheck" >&2; exit 2; } # MUT:missing
root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "lint: not inside a git work tree" >&2; exit 2; }
case $root in *$'\n'* | *$'\t'*) echo "lint: a repo path with a newline or tab is unsupported" >&2; exit 2 ;; esac
cd "$root" && root=$(pwd -P) && cd "$root" || exit 2

case ${LINT_JOBS:-1} in *[!0-9]*) echo "lint: LINT_JOBS must be an integer" >&2; exit 2 ;; esac
[ "${LINT_JOBS:-1}" -ge 1 ] || { echo "lint: LINT_JOBS must be >= 1" >&2; exit 2; }
if [ -n "${LINT_PARALLEL_TEST_TERM_AFTER_FORK:-}" ] && [ -n "${MAKELEVEL:-}" ]; then echo "lint: LINT_PARALLEL_TEST_TERM_AFTER_FORK is test-only" >&2; exit 2; fi # MUT:seamrefuse
TMO=${LINT_FILE_TIMEOUT:-60}
case $TMO in '' | *[!0-9]*) echo "lint: LINT_FILE_TIMEOUT must be an integer" >&2; exit 2 ;; esac
[ "$TMO" -ge 1 ] || { echo "lint: LINT_FILE_TIMEOUT must be >= 1" >&2; exit 2; }
GRACE=1 # seconds between TERM and KILL, for a signalled run and for a timed-out file
pick_jobs() { # LINT_JOBS, else min(4, cores) and no more than a cgroup CPU quota
  jobs=${LINT_JOBS:-}
  if [ -z "$jobs" ]; then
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
}

T=$(mktemp -d "${TMPDIR:-/tmp}/lint-parallel.XXXXXX") || exit 2
CTMP="" # the cache_store temp in flight: a signal mid-write must not leave it behind
cleanup() { [ -z "$CTMP" ] || rm -f -- "$CTMP"; case $T in */lint-parallel.*) rm -rf -- "$T" ;; esac; }
trap cleanup EXIT
xpid=""
on_sig() { # TERM the workers' process group, bounded grace, KILL it; the EXIT trap removes the temp dir
  trap '' INT TERM HUP
  if [ -n "$xpid" ]; then
    kill -TERM -- "-$xpid" 2> /dev/null # MUT:termkill
    wait "$xpid" 2> /dev/null
    # a member that ignores TERM would outlive us: one bounded sleep, then KILL
    if kill -0 -- "-$xpid" 2> /dev/null; then sleep "$GRACE"; fi
    kill -KILL -- "-$xpid" 2> /dev/null # MUT:killesc
  fi
  exit "$1"
}
trap 'on_sig 143' TERM
trap 'on_sig 130' INT
trap 'on_sig 129' HUP

# ---- input set: tracked *.sh, NUL-safe, resolved to real files --------------------------
git ls-files -z '*.sh' > "$T/files0" || exit 2 # MUT:gitls
if ! [ -s "$T/files0" ]; then
  echo "lint: found ZERO shell scripts -- a clean lint over nothing is not a clean lint" >&2; exit 2 # MUT:zeroguard
fi
n=0
while IFS= read -r -d '' p; do
  case $p in *$'\n'* | *$'\t'*) echo "lint: a tracked *.sh path contains a newline or a tab -- unsupported, refusing" >&2; exit 2 ;; esac
  printf '%s\n' "$p"
  n=$((n + 1))
done < "$T/files0" > "$T/paths"

# resolve P -> REAL (absolute, every link followed, each directory made physical), or return 1 with RERR.
# A link target is read with readlink; the directory of every hop is made physical first, so `..` after
# a symlinked directory means what the kernel means.
resolve() {
  local p=$1 hops=0 d t
  while :; do
    d=${p%/*}; [ "$d" != "$p" ] || d=.; [ -n "$d" ] || d=/
    d=$(cd -P -- "$d" 2> /dev/null && pwd -P) || { RERR="a directory on its way is missing"; return 1; } # MUT:physical
    p=${d%/}/${p##*/}
    case $p in *$'\n'* | *$'\t'*) RERR="a path on its way contains a newline or a tab"; return 1 ;; esac # MUT:nlcheck
    [ -L "$p" ] || break
    hops=$((hops + 1)); [ "$hops" -le 40 ] || { RERR="too many levels of symbolic links"; return 1; } # MUT:hopcap
    # readlink -n prints the target with no newline of its own (the BSD and GNU ones differ without -n);
    # the printf x keeps $(...) from eating a newline that belongs to the name
    t=$(readlink -n -- "$p" && printf x) || { RERR="cannot read the link"; return 1; } # MUT:rlnl
    t=${t%x} # MUT:rlnl2
    [ -n "$t" ] || { RERR="target is empty"; return 1; }
    case $t in /*) p=$t ;; *) p=$d/$t ;; esac
  done
  [ -e "$p" ] || { RERR="dangling (target $p does not exist)"; return 1; } # MUT:dangling
  [ ! -d "$p" ] || { RERR="target $p is a directory"; return 1; } # MUT:isdir
  [ -f "$p" ] || { RERR="target $p is not a regular file"; return 1; } # MUT:notreg
  REAL=$p
}
nlinks=0; nuntr=0
: > "$T/map"
while IFS= read -r p; do
  if [ -L "$p" ]; then # MUT:realpath
    resolve "$p" || { echo "lint: tracked link $p: $RERR -- refusing (exit 2)" >&2; exit 2; }
    case $REAL in
      "$root"/*) rel=${REAL#"$root"/} ;; # MUT:outside
      *) echo "lint: tracked link $p -> $REAL points outside the repository -- refusing (exit 2)" >&2; exit 2 ;;
    esac
    if git ls-files --error-unmatch -- ":(literal)$rel" > /dev/null 2>&1; then nlinks=$((nlinks + 1))
    else nuntr=$((nuntr + 1)); echo "note: $p -> $rel (target is not tracked)" >&2; fi
  else
    [ -f "$p" ] && [ -r "$p" ] || { echo "lint: cannot read tracked file $p (deleted from the tree?)" >&2; exit 2; }
    rel=$p
  fi
  printf '%s\t%s\n' "$rel" "$p"
done < "$T/paths" > "$T/map"
# one line per real file: real path TAB the other tracked names (links), in byte order
LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2 "$T/map" > "$T/map.sorted" # MUT:sortmap
LC_ALL=C awk -F'\t' '
  function flush() { if (cur != "") print cur "\t" als }
  $1 != cur { flush(); cur = $1; als = "" }
  $2 != $1 { als = als (als == "" ? "" : ", ") $2 }
  END { flush() }' "$T/map.sorted" > "$T/groups"
L=0; REP=(); OTH=()
: > "$T/lint.nul"
while IFS=$'\t' read -r rep others; do
  L=$((L + 1)); REP[L]=$rep; OTH[L]=$others
  printf '%s\0%s\0' "$L" "$rep" >> "$T/lint.nul" # MUT:share
done < "$T/groups"
if [ "$L" -eq 0 ]; then echo "lint: resolved to ZERO files -- refusing to report clean over nothing" >&2; exit 2; fi

# ---- lint: ONE real file per shellcheck, with -x, in parallel --------------------------
cat > "$T/worker.sh" <<'WORKER'
# $1 = index, $2 = path. Output and exit code go to files; never to the shared stdout.
# ONE ATOMIC FACT decides "timeout or finished in time": the file $T/to.$1. Whoever creates it first
# wins: a noclobber redirect opens with O_EXCL (not `mkdir`: uutils mkdir, the Ubuntu 25.10+/26.04 default, can report success to several racers). The watchdog claims it BEFORE it sends any signal; the worker claims it after the
# shellcheck is gone. Worker won: the exit status is the verdict and the watchdog is reaped. Watchdog won:
# the file is `timeout`, whatever the exit status says, and the worker lets the watchdog finish its
# TERM -> grace -> KILL so nothing is left in the group. No timing can produce a third outcome.
# Each shellcheck and each watchdog runs in its OWN process group (job control for that one command): the
# worker reaps the watchdog and its sleep with KILL, which no disposition inherited from the caller (TERM
# ignored, a trap that did not run) can turn into a wait for the sleep.
sc=""; wd=""
abort() { # a signal to the worker: both groups go, with KILL
  local j
  # a job forked just before the signal has no $sc / $wd yet (the assignment is the next command): the job
  # table knows it, and under job control its pid is its group, so every job's group goes too
  for j in $(jobs -p); do kill -KILL -- "-$j" 2>/dev/null || kill -KILL "$j" 2>/dev/null; done # MUT:jobgroups
  [ -z "$sc" ] || kill -KILL -- "-$sc" 2>/dev/null || kill -KILL "$sc" 2>/dev/null
  if [ -n "$wd" ]; then
    kill -KILL -- "-$wd" 2>/dev/null || kill -KILL "$wd" 2>/dev/null
    wait "$wd" 2>/dev/null
    kill -KILL -- "-$wd" 2>/dev/null # a sleep forked while the first KILL was on its way
  fi
  exit 143
}
trap abort TERM HUP INT
# The worker has no diagnostics of its own to show (shellcheck writes to $T/o.N, the verdict to $T/rc.N). Its stderr would
# carry only bash's job-status line "Killed ( sleep ... )" for the watchdog it reaps with KILL, printed or not depending on
# whether the SIGCHLD handler or the `wait` builtin collected the child first: a race on the normal output.
exec 2> /dev/null
set -m
shellcheck $X -S "$SEV" $DD "$2" > "$T/o.$1" 2>&1 &
# TEST-ONLY seam (read here and nowhere else; refused under make by the main script): the value is a marker
# path the fake shellcheck creates once it runs; the worker waits (bounded) for it, then signals itself in the
# fork -> `sc=$!` window, which no outside signal can hit deterministically.
if [ -n "${LINT_PARALLEL_TEST_TERM_AFTER_FORK:-}" ]; then
  n=0; while [ ! -e "$LINT_PARALLEL_TEST_TERM_AFTER_FORK" ] && [ "$n" -lt 100 ]; do n=$((n + 1)); sleep 0.1; done
  kill -TERM $$
fi
sc=$!
(
  sleep "$TMO"
  ( set -C; : > "$T/to.$1" ) 2>/dev/null || exit 0 # MUT:wdclaim
  kill -TERM -- "-$sc" 2>/dev/null || kill -TERM "$sc" 2>/dev/null # MUT:wdterm
  sleep "$GRACE" # MUT:wdgrace
  kill -KILL -- "-$sc" 2>/dev/null || kill -KILL "$sc" 2>/dev/null # MUT:wdkill
  exit 0
) &
wd=$!
set +m
wait "$sc"; rc=$?
won=0
( set -C; : > "$T/to.$1" ) 2>/dev/null && won=1 # MUT:wonclaim
[ "$won" = 1 ] || rc=timeout # MUT:tomark
if [ "$won" = 1 ]; then kill -KILL -- "-$wd" 2>/dev/null || kill -KILL "$wd" 2>/dev/null; fi # MUT:wdreap
wait "$wd" 2>/dev/null
# SECOND SWEEP: a signal sent to a group does not reach a child that is being forked at that instant. The
# watchdog is dead now and can fork no more, so a sleep it had just started is a group member by now.
if [ "$won" = 1 ]; then kill -KILL -- "-$wd" 2>/dev/null; fi
printf '%s\n' "$rc" > "$T/rc.$1"
WORKER
export T TMO GRACE
SEV=$sev; export SEV
X=-x; export X # MUT:noxflag
DD=--; export DD # MUT:dashdash
# ---- the content-addressed cache and the dispatch order ---------------------------------
# CACHE. One entry per real file: what shellcheck printed and exited with, valid for exactly the inputs the key names.
# Mode: LINT_CACHE, else GATE_CACHE (the gate cache's own switch, so CI's `readonly` on a pull request is honoured), else on.
#   on        serve a valid entry, run the real shellcheck on anything else, store what it printed (rc 0 or 1 only)
#   readonly  serve, never store          off  neither          verify  run EVERYTHING, store, and exit 2 (LIE) on an entry that disagrees
# Where: LINT_CACHE_DIR; else $GATE_CACHE_DIR/shellcheck; else the gate cache's default directory (gate-run-cached.sh:
# ${XDG_CACHE_HOME:-$HOME/.cache}/gate-run-cached/<top-level-name>-<16 hex of the path>) plus /shellcheck. A directory that is
# inside the work tree, a symlink, not ours or writable by others is NOT used: the run goes uncached and says so.
# THE KEY (sha256 over, in this order): format version; `shellcheck --version`; the exact flags; SHELLCHECK_OPTS (set or unset);
# every .shellcheckrc on the way from each linted file up to / and the user-level rc files, with their content; the file's
# repo-relative real path (the output names it) and the sha256 of its bytes. A file that can pull in another file (a `source` word or
# a `.` command word outside a full-line comment, or a `# shellcheck` directive naming a source: a deliberately wide net, a miss costs only a hit) is keyed on top by a digest of the bytes of
# the transitive closure of the files it can source (resolved statically: see CLOSURE below), so it re-runs exactly when a file it can read changes.
# A file with a target that cannot be resolved (a variable, a glob, a command substitution) is keyed on EVERY tracked or untracked-not-ignored file's bytes instead (that file only). A file whose text names no
# source is read by shellcheck alone, so its verdict cannot depend on a neighbour. Not seen by the key: a file sourced from
# OUTSIDE the work tree, or from an ignored file, and shellcheck's own state outside its version (the same limits as the gate cache).
# An entry is trusted only if its header repeats the key's parts exactly and its output has the recorded size and hash; anything
# else (truncated, edited, wrong file's) is a miss. A timeout or tool error is never stored.
cmode=${LINT_CACHE:-${GATE_CACHE:-on}}
case $cmode in on | readonly | verify | off) ;; *) echo "lint: LINT_CACHE must be on, readonly, verify or off (got '$cmode')" >&2; exit 2 ;; esac
if command -v sha256sum > /dev/null 2>&1; then SHA=(sha256sum); else SHA=(shasum -a 256); fi
sha_of() { "${SHA[@]}" | cut -c1-64; } # stdin -> 64 hex
HIT=(); H=(); SRC=()
cdir=""; cnote=""; C1=""; C2=""
cache_off() { cnote=$1; cmode=off; cdir=""; }
if [ "$cmode" != off ]; then
  if [ -n "${LINT_CACHE_DIR:-}" ]; then cdir=$LINT_CACHE_DIR
  elif [ -n "${GATE_CACHE_DIR:-}" ]; then cdir=${GATE_CACHE_DIR%/}/shellcheck
  else
    cb=${XDG_CACHE_HOME:-}; case $cb in /*) ;; *) cb=${HOME:+$HOME/.cache} ;; esac
    if [ -n "$cb" ]; then cdir=$cb/gate-run-cached/${root##*/}-$(printf %s "$root" | sha_of | cut -c1-16)/shellcheck; fi
  fi
  [ -n "$cdir" ] || cache_off "no cache directory (no HOME)"
fi
if [ -n "$cdir" ]; then
  if [ ! -d "$cdir" ]; then (umask 077 && mkdir -p -- "$cdir") 2> /dev/null; fi
  if [ ! -d "$cdir" ] || [ -L "$cdir" ] || [ ! -O "$cdir" ] || [ ! -w "$cdir" ]; then cache_off "cache directory $cdir is not usable (missing, a symlink, not ours or not writable)"
  elif [ -n "$(find "$cdir" -maxdepth 0 \( -perm -020 -o -perm -002 \) 2> /dev/null)" ]; then cache_off "cache directory $cdir is writable by others"
  else
    cdir=$(cd -P -- "$cdir" && pwd -P) || cache_off "cache directory unreadable"
    case $cdir/ in "$root"/*) cache_off "cache directory is inside the work tree" ;; esac # MUT:intree
  fi
fi
if [ "$cmode" != off ]; then
  # one hashing pass over every real file; the n-th line is the n-th file
  printf './%s\0' "${REP[@]:1}" | xargs -0 "${SHA[@]}" > "$T/hashes" 2> /dev/null
  nh=$(wc -l < "$T/hashes" 2> /dev/null) || nh=0
  if [ "${nh//[[:space:]]/}" != "$L" ]; then cache_off "could not hash every file"
  else
    i=0
    while read -r h _; do
      i=$((i + 1)); H[i]=$h
      [ "${#h}" -eq 64 ] || { cache_off "unparseable hash line"; break; }
    done < "$T/hashes"
  fi
fi
clos_key() { # file index $1, its closure lines in $body: its context, or none (the whole-tree key) when a target was unresolvable
  case $body in '*'$'\n'*) return ;; esac # MUT:wild
  CK[$1]=$(printf '%s\n%s' "$ctxb" "$body" | sha_of) # MUT:clos
}
if [ "$cmode" != off ]; then
  # files the verdict of which needs no neighbour: `grep -L` lists only files it READ and found no source in (fail-closed)
  SRC=(); i=1; while [ "$i" -le "$L" ]; do SRC[i]=1; i=$((i + 1)); done
  # `iso.awk` prints a file only when it read it to the END and found no source in it; a file awk could not read is not printed
  # (fail-closed), an awk that fails at all marks every file as one that sources. A full-line comment is skipped unless it is a
  # `# shellcheck` directive naming a source; elsewhere a `source` word or a `.` command word (quotes tolerated) counts.
  cat > "$T/iso.awk" <<'ISO'
function flush() { if (prev != "" && !hit) print prev }
FNR == 1 { if (NR > 1) flush(); prev = FILENAME; hit = 0 }
{
  if ($0 ~ /^[ \t]*#/) { if ($0 ~ /^[ \t]*#[ \t]*shellcheck/ && $0 ~ /source/) hit = 1; next }
  if ($0 ~ /(^|[^A-Za-z0-9_.\/-])["']?source["']?([ \t\\]|$)/ || $0 ~ /(^|[^A-Za-z0-9_.\/-])["']?\.["']?([ \t\\])/) hit = 1
}
END { if (NR > 0) flush() }
ISO
  if isolated=$(printf './%s\0' "${REP[@]:1}" | LC_ALL=C xargs -0 awk -f "$T/iso.awk" 2> /dev/null); then iso=$'\n'"$isolated"$'\n'; else iso=$'\n'; fi
  i=1; while [ "$i" -le "$L" ]; do case $iso in *$'\n'"./${REP[i]}"$'\n'*) SRC[i]=0 ;; esac; i=$((i + 1)); done # MUT:isolated
  # every .shellcheckrc shellcheck could read for these files, then its content
  rcl=$'\n'; seen=$'\n'
  walk() { # directory D (relative to the root, or absolute): D and every parent up to . (or /)
    local d=$1
    while :; do
      case $seen in *$'\n'"$d"$'\n'*) return ;; esac
      seen+=$d$'\n'
      [ ! -f "$d/.shellcheckrc" ] || rcl+=$d/.shellcheckrc$'\n'
      [ "$d" != . ] && [ "$d" != / ] || return
      case $d in */*) d=${d%/*}; [ -n "$d" ] || d=/ ;; *) d=. ;; esac
    done
  }
  i=1; while [ "$i" -le "$L" ]; do case ${REP[i]} in */*) walk "${REP[i]%/*}" ;; *) walk . ;; esac; i=$((i + 1)); done
  walk "$root"
  for uf in "${HOME:-/nonexistent}/.shellcheckrc" "${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/shellcheckrc"; do [ ! -f "$uf" ] || rcl+=$uf$'\n'; done
  rcdig=$(printf '%s' "$rcl" | while IFS= read -r rf; do [ -z "$rf" ] || { printf '%s\n' "$rf"; "${SHA[@]}" < "$rf" 2> /dev/null || echo unreadable; }; done | sha_of)
  scv=$(shellcheck --version 2>&1) || scv="no-version"
  ctxb=$(printf '%s\n' "lint-cache-v1" "$scv" "flags: shellcheck $X -S $sev $DD <path>" "opts: ${SHELLCHECK_OPTS+set:$SHELLCHECK_OPTS}" "rc: $rcdig") # MUT:ctxb
  C1=$(printf '%s' "$ctxb" | sha_of)
  C2=""; CK=()
  case " ${SRC[*]:1} " in *" 1 "*)
    # the universe: every tracked or untracked-not-ignored file, by path and bytes (working tree, so an unstaged edit counts)
    git ls-files -z --cached --others --exclude-standard | xargs -0 "${SHA[@]}" -- > "$T/uni" 2> /dev/null || :
    # the closure of what a sourcing file can read: CLOSURE.awk resolves `source`/`.` targets statically (a literal path, a
    # $(dirname "$0") / ${BASH_SOURCE%/*} / $(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) prefix, a `# shellcheck source=` directive),
    # transitively, and prints one line per file of the closure (its bytes, or `absent` for a candidate that is not there yet).
    # A target it cannot resolve (a variable, a glob, a command substitution) or a file it cannot digest prints `*`: THAT file
    # falls back to the whole-tree key below. An awk that fails at all puts every sourcing file on the whole-tree key.
    cat > "$T/closure.awk" <<'CLO'
function dirof(p,   n) { n = match(p, /\/[^\/]*$/); return n ? substr(p, 1, n - 1) : "." }
function norm(p,   n, a, i, k, out, st) {
  n = split(p, a, "/"); k = 0
  for (i = 1; i <= n; i++) {
    if (a[i] == "" || a[i] == ".") continue
    if (a[i] == "..") { if (k == 0) return ""; k--; continue }
    st[++k] = a[i]
  }
  out = ""
  for (i = 1; i <= k; i++) out = out (i > 1 ? "/" : "") st[i]
  return out
}
function addedge(f, p) { if (p == "") return; if (!((f SUBSEP p) in has)) { has[f, p] = 1; ne[f]++; edge[f, ne[f]] = p } }
function addcand(f, w,   d) {
  if (w ~ /[$`*?~{(\[@'"";&|<>\\ \t]/) { wild[f] = 1; return }   # a target with a shell or glob character is unresolvable: that file takes the whole-tree key # MUT:meta
  if (substr(w, 1, 1) == "/") { if (index(w, ROOT "/") == 1) addedge(f, norm(substr(w, length(ROOT) + 2))); return }
  d = dirof(f)
  addedge(f, norm(d "/" w)); addedge(f, norm(w))
}
function parse(f,   a, as, ae, b, bs, be, pos, line, s, rest, w, pend, filelvl, cmds, tok, ok, probe, rc) {
  if (f in done) return
  done[f] = 1; ne[f] = 0; pend = 0; filelvl = 0; cmds = 0
  while ((getline line < ("./" f)) > 0) {
    if (line ~ /^[ \t]*#/) {
      if (line ~ /^[ \t]*#[ \t]*shellcheck[ \t]/) {
        if (line ~ /source-path[ \t]*=/) wild[f] = 1
        if (match(line, /[ \t,]source=[^ \t]+/)) {
          tok = substr(line, RSTART, RLENGTH); sub(/^[ \t,]source=/, "", tok)
          if (tok != "/dev/null") { if (index(tok, "SCRIPTDIR/") == 1) tok = substr(tok, 11); addcand(f, tok) }
          pend = 1; if (cmds == 0) filelvl = 1
        }
      }
      continue
    }
    if (line ~ /^[ \t]*$/) continue
    cmds++
    s = line
    while (1) {
      a = match(s, /(^|[^A-Za-z0-9_.\/-])["']?source["']?([ \t\\]|$)/); as = RSTART; ae = RSTART + RLENGTH
      b = match(s, /(^|[;&|({`]|[ \t](then|do|else))[ \t]*["']?\.["']?[ \t\\]/); bs = RSTART; be = RSTART + RLENGTH
      if (!a && !b) break
      if (a && (!b || as <= bs)) pos = ae; else pos = be
      rest = substr(s, pos); s = rest
      gsub(/\$\(cd "\$\(dirname "?(\$0|\$\{BASH_SOURCE\[0\]\}|\$BASH_SOURCE|\$\{0\})"?\)" && pwd\)/, "@D", rest)
      gsub(/\$\(dirname "?(\$0|\$\{BASH_SOURCE\[0\]\}|\$BASH_SOURCE|\$\{0\})"?\)/, "@D", rest)
      gsub(/\$\{(BASH_SOURCE(\[0\])?|0)%\/\*\}/, "@D", rest)
      sub(/^[ \t]+/, "", rest); gsub(/["']/, "", rest)
      w = ""
      if (match(rest, /^[^ \t;&|)<>]+/)) w = substr(rest, RSTART, RLENGTH)
      if (pend || filelvl) { pend = 0; if (w == "" || w ~ /[$`*?~{(\[]/) continue }
      if (w == "") { wild[f] = 1; continue }
      if (index(w, "@D/") == 1) w = dirof(f) "/" substr(w, 4)
      if (w ~ /[$`*?~{(\[@]/) { wild[f] = 1; continue }
      addcand(f, w)
    }
  }
  close("./" f)
}
function visit(p,   h, probe, k) {
  if (p in vis) return
  vis[p] = 1
  if (p in hash) { out[++no] = hash[p] " " p; parse(p); if (wild[p]) rootwild = 1; for (k = 1; k <= ne[p]; k++) visit(edge[p, k]) }
  else if (p ~ /[$`*?~{(\[@'"";&|<>\\ \t]/) rootwild = 1   # a name with a shell or glob character: never probed, never resolved # MUT:vmeta
  else if (!(p in dirs) && ((getline probe < ("./" p)) >= 0)) { close("./" p); rootwild = 1 }   # a file that is not in the digested tree (ignored, behind a link): cannot be keyed (no shell: the name comes from a file) # MUT:sys
  else out[++no] = "absent " p
}
BEGIN {
  while ((getline l < UNI) > 0) { if (substr(l, 65, 2) == "  " || substr(l, 65, 2) == " *") hash[substr(l, 67)] = substr(l, 1, 64) }
  close(UNI)
  for (p in hash) { d = p; while (match(d, /\/[^\/]*$/)) { d = substr(d, 1, RSTART - 1); dirs[d] = 1 } }
}
{
  r = $0; if (r == "") next
  split("", vis); split("", out); no = 0; rootwild = 0
  visit(r)
  if (rootwild) print NR "\t*"
  else for (k = 1; k <= no; k++) print NR "\t" out[k]
}
CLO
    : > "$T/clos"
    if [ -s "$T/uni" ]; then
      if printf '%s\n' "${REP[@]:1}" | LC_ALL=C awk -v UNI="$T/uni" -v ROOT="$root" -f "$T/closure.awk" > "$T/clos.raw" 2> /dev/null && LC_ALL=C sort -u "$T/clos.raw" > "$T/clos"; then :; else : > "$T/clos"; fi
    fi
    needwhole=0; i=1; while [ "$i" -le "$L" ]; do [ "${SRC[i]}" != 1 ] || CK[i]=""; i=$((i + 1)); done
    cur=""; body=""
    while IFS=$'\t' read -r ri ent; do
      if [ "$ri" != "$cur" ]; then
        if [ -n "$cur" ]; then clos_key "$cur"; fi
        cur=$ri; body=""
      fi
      body+=$ent$'\n'
    done < "$T/clos"
    if [ -n "$cur" ]; then clos_key "$cur"; fi
    i=1; while [ "$i" -le "$L" ]; do if [ "${SRC[i]}" = 1 ] && [ -z "${CK[i]}" ]; then needwhole=1; fi; i=$((i + 1)); done
    if [ "$needwhole" = 1 ]; then
      uni=$(sha_of < "$T/uni") || uni=""
      if [ -s "$T/uni" ] && [ -n "$uni" ]; then C2=$(printf '%s\n%s' "$ctxb" "$uni" | sha_of); else cache_off "could not digest the work tree"; fi
      i=1; while [ "$i" -le "$L" ]; do if [ "${SRC[i]}" = 1 ] && [ -z "${CK[i]}" ]; then CK[i]=$C2; fi; i=$((i + 1)); done
    fi
    ;;
  esac
fi
entry_name() { # NM for file $1: bytes hash, then the whole path made safe (a long one: its own hash); the header repeats the path
  NM=${REP[$1]//[^A-Za-z0-9._-]/_}
  if [ "${#NM}" -gt 150 ]; then NM=${NM: -60}-$(printf %s "${REP[$1]}" | sha_of | cut -c1-32); fi
  NM=${H[$1]:0:24}-$NM # MUT:nmhash
}
# cache_lookup I OUTFILE: 0 and RCV set when the entry for file I is valid and its output is in OUTFILE; 1 otherwise
cache_lookup() {
  local i=$1 out=$2 e ctx l1 l2 l3 l4 l5 l6 l7 l8 NM
  entry_name "$i"
  e=$cdir/$NM
  [ -f "$e" ] && [ ! -L "$e" ] || return 1
  if [ "${SRC[i]}" = 1 ]; then ctx=${CK[i]}; else ctx=$C1; fi # MUT:ctxl
  [ -n "$ctx" ] || return 1
  {
    IFS= read -r l1 && IFS= read -r l2 && IFS= read -r l3 && IFS= read -r l4 && IFS= read -r l5 && IFS= read -r l6 && IFS= read -r l7 && IFS= read -r l8
  } < "$e" 2> /dev/null || return 1
  [ "$l1" = "lint-cache-v1" ] && [ "$l8" = "--" ] || return 1
  [ "$l2" = "ctx $ctx" ] || return 1 # MUT:ctxchk
  [ "$l3" = "path ${REP[i]}" ] || return 1
  [ "$l4" = "sha ${H[i]}" ] || return 1 # MUT:shachk
  case $l5 in "rc 0" | "rc 1") RCV=${l5#rc } ;; *) return 1 ;; esac
  case $l6 in "bytes "*[!0-9]* | "bytes ") return 1 ;; "bytes "*) ;; *) return 1 ;; esac
  l6=${l6#bytes }
  if [ "$l6" = 0 ]; then : > "$out"; [ "$l7" = "out-sha -" ] || return 1; return 0; fi
  tail -n +9 -- "$e" > "$out" 2> /dev/null || return 1
  [ "$(wc -c < "$out")" -eq "$l6" ] 2> /dev/null || return 1 # (the size is cheap defence in depth: the output hash below catches every change it catches)
  [ "$l7" = "out-sha $(sha_of < "$out")" ] || return 1 # MUT:outsha
  return 0
}
cache_store() { # I: store the run's own output and rc (never a timeout or tool error)
  local i=$1 rcv=$2 e tmp NM ctx n osha
  entry_name "$i"
  e=$cdir/$NM
  [ ! -d "$e" ] || return 0 # a directory at the entry path: mv would move the temp INTO it; the entry is a miss
  tmp=$(mktemp "$cdir/.e.XXXXXX" 2> /dev/null) || return 0 # unpredictable name, O_EXCL: a planted symlink is never followed
  CTMP=$tmp
  if [ "${SRC[i]}" = 1 ]; then ctx=${CK[i]}; else ctx=$C1; fi # MUT:ctxs
  [ -n "$ctx" ] || return 0
  n=$(wc -c < "$T/o.$i"); n=${n//[[:space:]]/}
  if [ "$n" = 0 ]; then osha=-; else osha=$(sha_of < "$T/o.$i"); fi
  if { printf '%s\n' "lint-cache-v1" "ctx $ctx" "path ${REP[i]}" "sha ${H[i]}" "rc $rcv" "bytes $n" "out-sha $osha" "--"; cat "$T/o.$i"; } > "$tmp" 2> /dev/null; then mv -f -- "$tmp" "$e" 2> /dev/null || rm -f -- "$tmp"; else rm -f -- "$tmp"; fi
  CTMP=""
  return 0
}
# split into hits and misses (verify mode serves nothing)
RCV=""; nhit=0
: > "$T/order"
i=1
while [ "$i" -le "$L" ]; do
  HIT[i]=0
  if [ "$cmode" = on ] || [ "$cmode" = readonly ]; then
    if cache_lookup "$i" "$T/o.$i"; then HIT[i]=1; printf '%s\n' "$RCV" > "$T/rc.$i"; nhit=$((nhit + 1)); fi
  fi
  # misses: largest first (the run is as long as its longest tail), written as `size index`
  [ "${HIT[i]}" = 1 ] || printf '%s %s\n' "$(wc -c < "${REP[i]}" | tr -d '[:space:]')" "$i" >> "$T/order"
  i=$((i + 1))
done
: > "$T/lint.nul"
while read -r _ oi; do printf '%s\0%s\0' "$oi" "${REP[oi]}" >> "$T/lint.nul"; done < <(LC_ALL=C sort -k1,1nr -k2,2n "$T/order")
pick_jobs
# own process group (job control on for this one command): INT/TERM/HUP signal the group
set -m
if [ -s "$T/lint.nul" ]; then # every verdict from the cache: nothing to run (xargs would run once on empty input)
  xargs -0 -n 2 -P "$jobs" bash "$T/worker.sh" < "$T/lint.nul" &
  xpid=$!
  set +m
  wait "$xpid"; xrc=$?
  xpid=""
else set +m; xrc=0; fi
# the worker never exits non-zero: any non-zero here is the harness failing.
[ "$xrc" -eq 0 ] || { echo "lint: the parallel runner failed" >&2; exit 2; }

# ---- cache: verify against / store what the real shellcheck just printed -----------------
lie=0
if [ "$cmode" = on ] || [ "$cmode" = verify ]; then # MUT:storemode
  i=1
  while [ "$i" -le "$L" ]; do
    if [ "${HIT[i]}" = 0 ]; then
      rcv=""; read -r rcv < "$T/rc.$i" 2> /dev/null || rcv=""
      case $rcv in
        0 | 1)
          if [ "$cmode" = verify ] && cache_lookup "$i" "$T/ov.$i"; then
            if [ "$RCV" != "$rcv" ] || ! cmp -s "$T/ov.$i" "$T/o.$i"; then lie=1; echo "lint: LIE: the cache entry for ${REP[i]} disagrees with the real shellcheck (repaired)" >&2; fi # MUT:liecmp
          fi
          cache_store "$i" "$rcv"
          ;;
      esac
    fi
    i=$((i + 1))
  done
  find "$cdir" -maxdepth 1 -type f -mtime +30 -delete 2> /dev/null
fi
if [ "$cmode" != off ] || [ -n "$cnote" ]; then
  echo "lint: cache $cmode: $nhit hit(s), $((L - nhit)) run${cnote:+; $cnote}" >&2
fi
[ "$lie" = 0 ] || exit 2


# ---- verdicts, in real-path order (so stdout is the same for any LINT_JOBS) --------------
dirty=0; toolerr=0
i=1
while [ "$i" -le "$L" ]; do
  rcv=""
  read -r rcv < "$T/rc.$i" 2> /dev/null || rcv=""
  case $rcv in
    0) # MUT:rc0
      ;;
    1) # MUT:rc1
      cat "$T/o.$i"
      [ -z "${OTH[i]}" ] || printf 'also reachable as: %s\n' "${OTH[i]}" # MUT:alsoprint
      dirty=$((dirty + 1))
      ;;
    timeout)
      toolerr=$((toolerr + 1))
      echo "lint: timeout: ${REP[i]} (no verdict within ${TMO}s; LINT_FILE_TIMEOUT raises it) -- not a finding" >&2
      ;;
    *)
      toolerr=$((toolerr + 1))
      echo "lint: TOOL ERROR on ${REP[i]}: shellcheck exit '${rcv:-none}' (not a finding): $(head -1 "$T/o.$i" 2> /dev/null)" >&2
      head -c 400 "$T/o.$i" 2> /dev/null >&2
      ;;
  esac
  i=$((i + 1))
done

if [ "$toolerr" -gt 0 ]; then
  echo "lint: $toolerr tool error(s): the lint did not complete -- exit 2" >&2
  exit 2
fi
extra=""
[ "$nuntr" -eq 0 ] || extra="; $nuntr symlink(s) lead to an untracked file, linted only through the link"
echo "shellcheck: $L real file(s) linted for $n tracked path(s); $nlinks symlink(s) resolve to a file already linted$extra; severity=$sev"
if [ "$dirty" -gt 0 ]; then
  echo "shellcheck: findings in $dirty of $L real file(s)" >&2
  exit 1
fi
