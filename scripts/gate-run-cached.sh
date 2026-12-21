#!/usr/bin/env bash
# gate-run-cached.sh -- run a gate command unless nothing it reads has changed.
#
# WHY THIS EXISTS. Measured on this repo: the CI job `gates` takes 17 minutes and
# the pre-commit hook re-runs every gate on every commit, so a docs-only PR ran
# 36 selftest suites and a 6 MB shellcheck. The rule here is that checks finish
# in under a minute and nothing re-runs unless its inputs changed. But this repo
# exists to catch gates that pass without doing their job, and a cache is by
# definition a gate that passes without running. So this one is built to be
# provably honest: it says on stdout every time it did NOT run something, it logs
# every run that gets past the key (an interrupted one as INTERRUPTED; a refusal,
# --explain and --help log nothing), it has a mode (verify) that re-runs on a hit to catch an
# incomplete input list, it FAILS CLOSED on anything it cannot key, and the
# selftest proves each key component and each guard necessary by mutation
# (`gate-run-cached-selftest.sh --mutations`).
#
# TRUST MODEL. This guards against mistakes and against forged or committed cache
# entries replayed from a clone. It does not defend against a local attacker who
# can write the user's own cache directory (the checks below are made before use,
# not atomically with it).
#
# Usage:
#   gate-run-cached.sh --name <id> --inputs <pathspec> [--inputs <pathspec> ...]
#                      [--tool '<cmd printing a version>' ...] [--env NAME ...]
#                      [--volatile-daily] [--explain] [--no-cache] [--help]
#                      -- <command> [args...]
#
#   Pathspecs are git pathspecs relative to the REPO ROOT; the command runs with
#   the repo root as its working directory (the script may be called from any
#   subdirectory). Outside a git work tree it refuses (exit 117).
#
# THE KEY. sha256 over these sections, in this exact order:
#   1  format version constant            "gate-cache-key-v5"
#   2  --name
#   3  the command argv, NUL-separated
#   4  per input file, sorted: exec bit | path | what `stat` prints for the name or the
#      symlink target     (the "meta"; the exec bit of a symlink is the LINK's own mode)
#   5  per input file, sorted: sha256 and path, from its WORKING-TREE content, which for a
#      symlink is the content of the regular file it points to   (the "content")
#   6  each --tool: <length>:<command string><length>:<combined output>;, length-delimited
#      (a tool output or command containing newlines cannot imitate another tool list)
#   7  the first line of `bash --version` (the bash on PATH)
#   8  `uname -sm` (system name and machine)
#   9  sha256 of this script file
#   10 GATE_CACHE_EPOCH (default 1; bump it to invalidate everything by hand)
#   11 each --env NAME: the name and its value, or "unset"
#   12 --volatile-daily: the UTC date (YYYY-MM-DD), else the word "off"
# Test seams (selftest only): GATE_CACHE_TEST_FORMAT, _BASHV, _UNAME and _TODAY. Each
# ADDS a "|test:<value>" suffix to its own section (1, 7, 8, 12), so setting one can
# only produce a key a normal run never computes: it cannot forge a hit. A run under
# a seam is NOT disguised: the log line gets a sixth field `test-seams=<NAMES>`, the
# HIT line ends in ` [TEST SEAM: <NAMES>]` and --explain prints `test-seams <NAMES>`
# (names only; no value is ever printed). No other environment variable is keyed
# except the declared --env ones and GATE_CACHE_EPOCH (what is merely READ is listed in
# the limits). The gate's stdin is not keyed either: it is /dev/null (see STDIN).
#
# INPUT FILES = `git ls-files -z --cached --others --exclude-standard -- <pathspecs>`:
# tracked AND untracked-not-ignored, so a NEW file under an input dir invalidates.
# Content is read from the WORKING TREE, not the index: an unstaged edit invalidates.
# A git-IGNORED file is not an input (it is invisible to git, so a change to it still
# HITs; declare what a gate reads, do not hide it in an ignored file). A tracked file
# deleted from the tree leaves the key (its line disappears). A symlink contributes
# its target path string and the content of the REGULAR FILE it points to. EVERY
# POSITIVE --inputs pathspec (an exclusion, `:!x` or `:(exclude)x`, is not required to
# match anything) must match at least one file by itself (a typo in one of several is
# exit 117 naming the pathspec), and the set as a whole must not be empty: never a
# cache hit over an empty set. A cache dir inside the work tree is excluded.
#
# THE COMMAND LINE. The caller declares everything the gate reads with --inputs; this
# script never adds a file to the key and never resolves a path. It only REFUSES to
# cache (exit 117, nothing run) when the command line visibly names something on disk
# that the declared inputs do not cover exactly. The rule, for each word after `--`:
# if it exists as a path (tested from the repo root, where the command runs, as
# `./word` for a relative word), it is ACCEPTED only when, after a purely textual
# normalisation (`//` collapsed, leading `./` stripped), it is EXACTLY one of the files
# in the hashed list. A word that exists and is anything else is REFUSED, naming the
# word and the two ways out (`--inputs <path>`, or `sh -c '...'` with explicit
# --inputs): a directory, any symlink (a symlink INPUT is keyed, by its target string
# and its target's content, but a symlink WORD is refused whatever it points to), a
# file the list does not hold (ignored by git, or dropped by an exclusion
# pathspec, or under no --inputs), an absolute path, a word with a `..` component
# (neither is normalised), a path outside the tree, a special file, and a name
# containing a newline. A word that names nothing is not a path and is ignored (so a
# multi-line `sh -c` script is fine). The rule runs again from scratch after the gate:
# a pass is not stored if a word that named nothing before now names something the
# list does not hold. A word that merely CONTAINS a path (`-Ipath`, `--config=x`) is
# not looked at. A gate that takes a directory argument must be wrapped as `sh -c`
# with explicit --inputs.
#
# FAIL CLOSED. Any listed input the script cannot hash is exit 117 naming the path,
# never a silently shorter key: an unreadable file, a directory (an untracked nested
# repository too), a symlink whose target is a directory, is dangling, or is not a
# regular file, a special file, a path containing a newline. Symlinks to DIRECTORIES
# are REFUSED, not tree-hashed. SUBMODULES are REFUSED outright: any gitlink (mode
# 160000) matched by the pathspecs is exit 117, because its content cannot be keyed
# cheaply; exclude it (`:(exclude)path`) or name the files you mean. After hashing,
# the number of hash lines and stat lines must equal the number of files (this count
# is its own layer: a hash tool that silently drops a line is caught here only).
#
# WHAT IS NOT IN THE KEY (the limits, one honest paragraph). Undeclared environment
# variables (declare with --env). What the script READS from the environment without
# keying it: GATE_CACHE, GATE_CACHE_DIR, GATE_CACHE_LOG, XDG_CACHE_HOME and HOME
# (where, not what), PATH (which tools run; only --tool strings are keyed) and the
# GATE_CACHE_TEST_* seams (keyed AND shown, see above); GATE_CACHE_EPOCH, the
# declared --env variables and those seams are the only keyed ones. Also: the clock (a gate whose
# verdict depends on the date or time must not be cached; for a gate that only compares
# DATES use --volatile-daily, which keys the UTC date so a cached pass cannot outlive
# the day), randomness, input read from /dev/tty (the gate's stdin is /dev/null, but a gate
# that opens the terminal reads whatever is typed, which is not keyed: a gate whose verdict
# depends on terminal input must not be cached), git-ignored files, files a gate reads that no --inputs names
# (only GATE_CACHE=verify finds those, after the fact), tools behind a version string
# (--tool keys what the string prints, not what is installed), libraries and system
# files, and the network: a gate that fetches anything is cached as if the world stood
# still. A pass while an input is edited in parallel is only caught at two instants
# (before and after).
#
# STDIN. In every run that can serve a HIT or store a pass (modes on, readonly, verify, off,
# and --no-cache) the gate runs with stdin from /dev/null, the same on every run, so a
# stored pass and a later run saw the same stdin (it is not in the key); only on the
# uncached fallback below, where nothing is stored, does stdin pass through untouched.
#
# OUTPUT RELAY (a MISS that may store: modes on and off, not readonly, not the verify run
# of a HIT, not the uncached fallback; there the gate keeps the caller's own descriptors,
# a tty included). The gate runs in the background (the wrapper
# waits for it) with stdout and stderr connected to two PIPES (named, in the run
# directory). Each pipe is read by one `perl` relay that copies every byte to the
# wrapper's own stdout or stderr AND to a capture file; the wrapper holds a write end
# of each pipe itself, on descriptors 61 and 62, which the gate does not inherit (a
# caller that holds 61 or 62 open is sent to the uncached fallback, not taken over). When the GATE exits the wrapper writes one END marker line (a
# control byte, a fixed text and a random part: `\037gate-cache-end:<random>`) into
# each pipe and closes its end; the relay copies everything before the marker and
# exits AT the marker, without waiting for end-of-file. So: a pipe, unlike a file, is
# not truncated when a gate reopens it by path (`echo x > /dev/stderr`), nothing the
# gate wrote before exiting is lost, and the wrapper returns when the GATE exits, not
# when a straggler that inherited the output exits (what the straggler writes after
# the marker is not relayed). stdout and stderr stay separate streams. The relay is
# byte-exact because it uses only sysread and syswrite on raw bytes (no encoding
# layer, no line splitting, no newline appended) and looks for the marker with
# `index` on the byte string: output with no trailing newline, NUL bytes and lines
# that merely resemble the marker pass through unchanged. It holds back, until the
# next read, only a final stretch of bytes that could still be the start of the
# marker. If the wrapper's own stdout or stderr cannot be written in full (a closed
# pipe: `... | head -1`), the capture and the gate still complete and the run is NOT
# stored. A SIGKILL cannot be trapped and leaves the gate running and its run directory
# behind; the next run that may write sweeps `.run.*` directories older than a day from
# the cache dir (a gate that itself runs for over a day is not safe from that sweep).
# A HIT prints the one announcement line below, not the stored output, plus `gate-cache: COUNT <n>` when the run that
# stored the entry printed a `gate-count: <n>` line (the case count of a selftest: the trend gate reads it, nothing re-runs the suite).
#
# SIGNALS. On EVERY path where the wrapper runs a gate (the relay, the readonly miss, the
# verify run of a HIT, the uncached fallback) the gate is a background job the wrapper
# `wait`s for, so a TERM or INT to the wrapper is acted on at once: it is forwarded to the
# GATE's pid only, THE SAME SIGNAL (INT as INT, TERM as TERM; the one exception is below),
# then the relays are killed, the run directory removed, NOTHING IS STORED, the run is
# logged once as INTERRUPTED (unless an outcome was already logged) and the wrapper exits
# 143 (TERM) or 130 (INT). The wrapper uses no job control, so the gate stays in the
# wrapper's own process group: when that group is the FOREGROUND one of its terminal a gate
# that reads /dev/tty is not stopped by SIGTTIN (in a background group any read of the
# terminal still stops it); what the gate itself started is its own to stop. A background
# job of a non-interactive shell starts with SIGINT and SIGQUIT IGNORED, which would keep
# Ctrl-C from reaching the gate and everything it starts. So where perl is on PATH the gate
# is started through `perl -e '$SIG{INT} = $SIG{QUIT} = "DEFAULT"; exec { $ARGV[0] } @ARGV'
# -- <gate>` (same pid, no shell: a one-word command stays one word; a command that cannot
# be started is 127 if it does not exist and 126 otherwise), and the terminal's INT reaches
# the whole foreground group as it would with no wrapper. WITHOUT perl (the uncached
# fallback of that cause only) the gate keeps INT and QUIT ignored, a terminal's Ctrl-C does
# not reach it or its children, and an INT to the wrapper is forwarded as TERM, because an
# ignored INT would leave the gate running and the wrapper waiting for it.
#
# UNCACHED FALLBACK. A run that may write but cannot use the relay (cache dir unusable,
# no run directory, no perl, no mkfifo, descriptor 61 or 62 open in the caller) runs the
# gate directly on the caller's own descriptors and stdin (still a background job the
# wrapper waits for: SIGNALS), stores nothing, and prints on stderr `gate-run-cached: not caching this
# run: <the first cause>; running uncached`. A HIT is served even where the relay cannot
# run (no perl, no mkfifo): a HIT needs none.
#
# MODES (env GATE_CACHE, default on):
#   on        read the cache, store passes.
#   off       always run (stdin from /dev/null, as in every mode), never read, DO store a
#             pass (a run that skips the cache read on the default branch refreshes the
#             cache). Same as --no-cache. Logs BYPASS.
#   readonly  read the cache, never store an entry or sweep (the log line is still
#             appended, which creates the cache dir when it is missing).
#   verify    on a HIT run the command ANYWAY; if it now fails: print CACHE LIE to
#             stderr, delete the entry, exit 118 -- the gate's --inputs are
#             incomplete. Logs VERIFY (hit confirmed) or LIE.
#
# CACHE DIRECTORY. The DEFAULT cache directory is OUTSIDE the work tree:
#   ${XDG_CACHE_HOME:-$HOME/.cache}/gate-run-cached/<top-level-name>-<16 hex>
# where <16 hex> is the first 16 hex digits of sha256 of the ABSOLUTE PHYSICAL
# PATH of the repository's top level (`pwd -P`; the path is the repository's
# identity here, so a copy or a clone gets its own directory and never inherits
# entries). XDG_CACHE_HOME must be absolute or it is ignored; with no usable
# XDG_CACHE_HOME or HOME the script refuses. GATE_CACHE_DIR overrides it (relative
# = to the repo root; no '.', '..' or '//' components). TRUST RULES, checked before
# anything in the directory is read or written (a forged entry in a refused
# location is never read), refusal = exit 116 (every refusal that is about WHERE the
# cache lives, with the same "gate-run-cached:" message; see EXIT CODES): the directory and every component
# below the cache root (the XDG/HOME location, or the work tree top level for an
# in-tree directory) must not be a symlink, must be owned by the current user and
# must not be writable by group or others; an explicit directory outside the tree
# gets the same checks on itself; a directory INSIDE the work tree is accepted only
# if `git check-ignore` reports ignored EVERY path of the shape the script really
# writes there (a probe entry `<64 hex>`, a temp entry `.entry.*`, a temp run
# `.run.*/out` and, unless GATE_CACHE_LOG is set, `hits.log`: an ignore rule with a
# negation that un-ignores entries is refused) and git tracks nothing under it. A cache
# directory (GATE_CACHE_DIR or the default) that reaches the work tree through a
# symlink is refused: the DEEPEST EXISTING ancestor of the requested directory is
# resolved physically and the verdict is applied to the resolved location BEFORE
# anything is created, so a refused run leaves the work tree untouched. The
# cache root itself is the user's own and is trusted. Directories are created 0700.
# One text file per key: name, key, rc=0, commit (+dirty), UTC time, duration,
# sha256 of the output (stdout then stderr), last 20 lines. Written to a temp file
# in the same dir and RENAMED into place: a reader sees the old entry or the new one,
# never half of one. An entry that is truncated, has the wrong name/key, lacks
# rc=0, or is unreadable is a MISS and is overwritten by the next pass. Nothing is
# ever written outside the cache dir (and ${GATE_CACHE_LOG} if set, with the missing
# directories above it; a log inside the work tree must satisfy the same
# ignored-and-untracked rule).
#
# LOG AND ANNOUNCEMENTS. ${GATE_CACHE_LOG:-<cache dir>/hits.log}, one TSV line per
# run that gets past the key (a refusal, --explain and --help log nothing; neither does a
# SIGKILL), in this exact format (fixed prefix first, five fields; a sixth field
# `test-seams=<NAMES>` is appended ONLY under a test seam):
#   gate-cache: <HIT|MISS|STORE|BYPASS|VERIFY|LIE|INTERRUPTED><TAB><UTC ts><TAB><name><TAB><key><TAB><seconds>
# A hit is HIT (seconds = the run it saved); a gate that ran to its end is MISS (or
# BYPASS), followed by STORE when it passed and was cached; a run stopped by TERM or INT
# before any outcome was logged is INTERRUPTED (seconds = until the stop; never followed by
# STORE). VERIFY and LIE are executed runs, so "attested" = HIT lines and "executed" =
# MISS + BYPASS + VERIFY + LIE + INTERRUPTED (the last ran the gate only in part). A HIT is also
# announced on STDOUT as one line with the same fixed prefix:
#   gate-cache: HIT <name>: cached PASS — proven at <commit> <UTC ts>, <N>s saved (key <12 hex>)
# so a wrapper detects "the gate did not run" with `grep -q '^gate-cache: HIT '`.
# A MISS is not announced (the command's stdout and stderr reach the caller's byte for
# byte and not interleaved; through the relay's pipes when it is used, see OUTPUT RELAY,
# else on the caller's own descriptors); read it from the log.
#
# EXIT CODES. A gate's own exit code is passed through UNCHANGED (0 pass or HIT).
# The script's own failures use codes a gate is very unlikely to use, all < 126:
#   116  NO USABLE CACHE LOCATION: nothing was run. A refusal about where the cache
#        lives and nothing else: no absolute XDG_CACHE_HOME or HOME; GATE_CACHE_DIR with
#        a '.', '..' or '//' component or a newline; a directory that reaches the work
#        tree through a symlink; a cache directory (or a component) that is a symlink,
#        not a directory, not owned by the caller or group/other-writable; a cache
#        directory whose existing ancestor cannot be resolved ("cannot resolve ...") or
#        that cannot be stat'ed ("cannot stat the cache directory"); an in-tree
#        directory or GATE_CACHE_LOG that git does not ignore or under which git tracks
#        files. These checks all run BEFORE the directory is created. A check that
#        fails AFTER creating it (the re-check of the fresh directory), or a directory
#        that cannot be created, is NOT a 116: it is a FALLBACK, the notice "not caching
#        this run" on stderr and the gate runs uncached, so its exit code is the gate's.
#        A gate may exit 116 itself, so a 116 after a run proves nothing about the
#        location: a caller that wants to degrade asks first, with --explain, which
#        answers 116 for these refusals and runs nothing, and never re-runs a gate.
#        A caller may fall back to running the gate uncached on this code from --explain ONLY.
#   117  usage error or any other refusal: nothing was run (a refusal's message on stderr
#        starts "gate-run-cached:"; a usage error prints the usage text): unknown
#        GATE_CACHE mode, a bad --name or --env, not inside a git work tree, an --inputs
#        pathspec that matches nothing, an input that cannot be hashed, a submodule, an
#        argv word that names something on disk the inputs do not key, a failing --tool.
#        A caller must treat it as a bug in how the wrapper is called, never as "no cache".
#   118  CACHE LIE (verify mode): the cached pass is no longer true
#   119  informational (--explain, --help): nothing was run, NOT a pass
# A gate that itself exits 116-119 cannot be told apart by the code alone; use the
# stderr prefix. A non-zero exit, a death by signal (exit > 128) or a pass during
# which the inputs changed under it is NEVER cached.
#
# COST. Hashing never forks per file: one `git ls-files | sort | xargs sha256sum` and
# one `xargs stat`, plus a constant number of other processes (sha256sum is preferred;
# `shasum -a 256` is used when sha256sum is absent; one `find` for the sweep; two `perl`
# relays and one `mkfifo` per MISS that may store); per-file checks are shell builtins. One more `git ls-files` per
# --inputs pathspec. The words of the command line are checked with shell builtins
# only (`[ -e ]`, `[ -L ]`, `[ -d ]`, `case`): a word forks nothing. The selftest
# counts processes: the same count for 20 and for 200 input files, and for 0 and for
# 200 argv path words.
set -uo pipefail
unset CDPATH   # `cd` must never print or search elsewhere

FORMAT_VERSION="gate-cache-key-v5"
RC_LOCATION=116 # MUT:rclocation
RC_REFUSE=117 # MUT:rccollide
RC_LIE=118
RC_INFO=119
NL=$'\n'
TAB=$'\t'
SEAMS=""
for s in FORMAT BASHV UNAME TODAY; do s=GATE_CACHE_TEST_$s; [ -z "${!s:-}" ] || SEAMS="${SEAMS:+$SEAMS,}$s"; done # MUT:seamvis
self_src=${BASH_SOURCE[0]}
case $self_src in */*) self_dir=${self_src%/*} ;; *) self_dir=. ;; esac
self="$(cd "$self_dir" && pwd)/${self_src##*/}"

# The relay (header: OUTPUT RELAY). argv: the end marker, the capture file. stdin: the pipe.
# stdout: the wrapper's stream. Exit 0 = the marker was reached and everything was written
# to both; 1 = it was reached but a write failed; 2 = end of file before the marker.
IFS= read -r -d '' RELAY_PL <<'PERL' || true
use strict; use warnings;
$SIG{PIPE} = 'IGNORE';
my ($mk, $cap) = @ARGV;
$mk .= "\n";
my $keep = length($mk) - 1;
open(my $cf, '>', $cap) or exit 3;
binmode($cf); binmode(STDIN); binmode(STDOUT);
my ($sink_ok, $cap_ok, $buf) = (1, 1, '');
sub wr {
  my ($h, $d) = @_;
  my ($o, $l) = (0, length($d));
  while ($o < $l) {
    my $w = syswrite($h, $d, $l - $o, $o);
    if (!defined $w) { next if $!{EINTR}; return 0; }
    $o += $w;
  }
  return 1;
}
sub put {
  my ($d) = @_; # MUT:relaynul
  return unless length($d);
  $cap_ok &&= wr($cf, $d); # MUT:relaycap
  $sink_ok &&= wr(\*STDOUT, $d);
}
for (;;) {
  my $n = sysread(STDIN, my $c, 65536);
  if (!defined $n) { next if $!{EINTR}; exit 4; }
  if ($n == 0) { put($buf); exit 2; }
  $buf .= $c;
  my $i = index($buf, $mk);
  if ($i >= 0) { put(substr($buf, 0, $i)); exit(($sink_ok && $cap_ok) ? 0 : 1); } # MUT:relayend # MUT:relaydrop # MUT:relaysink
  my $h = 0;
  for (my $k = ($keep < length($buf) ? $keep : length($buf)); $k > 0; $k--) { if (substr($buf, -$k) eq substr($mk, 0, $k)) { $h = $k; last; } }
  put(substr($buf, 0, length($buf) - $h));
  $buf = $h ? substr($buf, -$h) : ''; # MUT:relayhold
}
PERL

usage_text() {
  cat <<'EOF'
usage: gate-run-cached.sh --name <id> --inputs <pathspec> [--inputs <pathspec> ...]
                          [--tool '<cmd>' ...] [--env NAME ...] [--volatile-daily]
                          [--explain] [--no-cache] [--help] -- <command> [args...]
exit codes: a gate's own code unchanged; 116 no usable cache location (nothing run);
            117 usage/any other refusal (nothing run); 118 CACHE LIE (verify);
            119 --explain/--help (nothing run, not a pass)
every POSITIVE --inputs pathspec must match a file (an exclusion need not); a word of the
command that names something on disk must be exactly one of the files --inputs keys, else
the run is refused: see the header of this script
env: GATE_CACHE=on|off|readonly|verify  GATE_CACHE_DIR  GATE_CACHE_LOG  GATE_CACHE_EPOCH
stdin: the gate gets /dev/null in every mode (on, readonly, verify, off, --no-cache); only
       on the uncached fallback, where nothing is stored, does it pass through untouched
descriptors 61 and 62 are the wrapper's: a caller that holds either gets an uncached run on
a miss (a HIT is still served)
signals: TERM or INT to the wrapper reach the gate as the same signal on every path (INT as
         TERM when perl is missing), nothing is stored, the run is logged INTERRUPTED
EOF
}
usage() { usage_text >&2; exit "$RC_REFUSE"; }
refuse() { printf 'gate-run-cached: %s\n' "$*" >&2; exit "$RC_REFUSE"; }
refuse_location() { printf 'gate-run-cached: %s\n' "$*" >&2; exit "$RC_LOCATION"; } # no usable cache LOCATION: not about the inputs or the command

# ---- arguments ---------------------------------------------------------------
name="" ; inputs=() ; tools=() ; envs=() ; explain=0 ; nocache=0 ; daily=0 ; cmd=() ; seen_dd=0
while [ $# -gt 0 ]; do
  case $1 in
    --name)     [ $# -ge 2 ] || usage; name=$2; shift 2 ;;
    --inputs)   [ $# -ge 2 ] || usage; inputs+=("$2"); shift 2 ;;
    --tool)     [ $# -ge 2 ] || usage; tools+=("$2"); shift 2 ;;
    --env)      [ $# -ge 2 ] || usage; envs+=("$2"); shift 2 ;;
    --volatile-daily) daily=1; shift ;;
    --explain)  explain=1; shift ;;
    --no-cache) nocache=1; shift ;;
    --help|-h)  usage_text; exit "$RC_INFO" ;;
    --)         shift; seen_dd=1; cmd=("$@"); break ;;
    *)          usage ;;
  esac
done
[ -n "$name" ] || usage
[ "${#inputs[@]}" -gt 0 ] || usage
[ "$seen_dd" = 1 ] && [ "${#cmd[@]}" -gt 0 ] || usage
case $name in *[!A-Za-z0-9._:+-]*) refuse "--name may only contain A-Za-z0-9._:+-" ;; esac # MUT:valname
for n in ${envs[@]+"${envs[@]}"}; do
  case $n in ''|[0-9]*|*[!A-Za-z0-9_]*) refuse "--env wants a variable NAME (letters, digits, _), got '$n'" ;; esac # MUT:valenv
done

mode=${GATE_CACHE:-on}
do_read=1 do_write=1 do_verify=0 bypass=0
case $mode in
  on) ;;
  off) do_read=0; bypass=1 ;;
  readonly) do_write=0 ;; # MUT:rowrite # MUT:roread
  verify) do_verify=1 ;;
  *) refuse "GATE_CACHE must be on|off|readonly|verify (got '$mode')" ;; # MUT:badmode
esac
if [ "$nocache" = 1 ]; then do_read=0; bypass=1; fi # MUT:nocache

# ---- helpers: sha256, stat -----------------------------------------------------
# sha256sum first: it is a native binary, shasum is a perl script (about 30 ms of start-up per call, several calls per run)
if command -v sha256sum >/dev/null 2>&1; then SHA=(sha256sum)
elif command -v shasum >/dev/null 2>&1; then SHA=(shasum -a 256)
else refuse "neither sha256sum nor shasum on PATH"; fi
sha() { local h; h=$("${SHA[@]}"); printf '%s' "${h%% *}"; }   # stdin -> hex
utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
if stat --version >/dev/null 2>&1; then
  meta_raw() { xargs -0 stat -c '%a|%n|%N' -- 2>/dev/null; }
  stat_modes() { stat -L -c '%a %n' -- "$@" 2>/dev/null; }   # -L: the mode of what a symlink points to
else
  meta_raw() { xargs -0 stat -f '%Lp|%N|%Y' -- 2>/dev/null; }
  stat_modes() { stat -L -f '%Lp %N' -- "$@" 2>/dev/null; }
fi
# first field = octal mode -> "x" or "-" for the owner exec bit; rest = path|target
EXECAWK='{ m=$1; d=substr(m,length(m)-2,1)+0; x=(d%2==1)?"x":"-"; sub(/^[^|]*\|/,""); print x "|" $0 }'

# ---- repo root and cache directory ----------------------------------------------
root=$(git rev-parse --show-toplevel 2>/dev/null) || refuse "not inside a git work tree"
root=$(cd "$root" 2>/dev/null && pwd -P) || refuse "cannot resolve the repository root"
cd "$root" || refuse "cannot enter $root"

cache_base=""   # the cache root: trusted, and where the component checks stop (empty = none)
if [ -n "${GATE_CACHE_DIR:-}" ]; then
  cache=$GATE_CACHE_DIR
  case $cache in /*) ;; *) cache="$root/$cache" ;; esac
  while [ "${#cache}" -gt 1 ] && [ "${cache%/}" != "$cache" ]; do cache=${cache%/}; done
  case "$cache/" in */../*|*/./*|*//*) refuse_location "GATE_CACHE_DIR must have no '.', '..' or '//' components: $cache" ;; esac # MUT:dotcomp
  case $cache in *"$NL"*) refuse_location "GATE_CACHE_DIR must not contain a newline" ;; esac # MUT:nlcache
else
  xr=${XDG_CACHE_HOME:-}
  case $xr in /*) ;; *) xr="" ;; esac
  if [ -z "$xr" ]; then
    case ${HOME:-} in /*) xr="$HOME/.cache" ;; *) refuse_location "no absolute XDG_CACHE_HOME or HOME: set GATE_CACHE_DIR" ;; esac # MUT:nohome
  fi
  while [ "${#xr}" -gt 1 ] && [ "${xr%/}" != "$xr" ]; do xr=${xr%/}; done
  rid=$(printf '%s' "$root" | "${SHA[@]}"); rid=${rid%% *}
  rname=${root##*/}; rname=${rname//[!A-Za-z0-9._-]/_}
  cache="$xr/gate-run-cached/$rname-${rid:0:16}" # MUT:defaultdir
  cache_base=$xr
fi
# Where does the requested directory REALLY live? Resolve the deepest existing ancestor
# physically (a symlink anywhere above a not-yet-created tail counts) and judge the
# resolved location before anything is created.
anc=$cache tail=""
while [ ! -e "$anc" ] && [ ! -L "$anc" ]; do tail="/${anc##*/}$tail"; anc=${anc%/*}; [ -n "$anc" ] || anc=/; done # MUT:deepanc
resolved=$cache
if [ -d "$anc" ]; then ra=$(cd "$anc" 2>/dev/null && pwd -P) || refuse_location "cannot resolve $anc"; resolved="${ra%/}$tail"; fi
case $cache in
  "$root"/*) ;;
  *) case $resolved in "$root"|"$root"/*) refuse_location "the cache directory $cache reaches the work tree through a symlink (it resolves to $resolved)" ;; esac ;; # MUT:viasymlink
esac
intree=0 crel="" excl=()
case $cache in "$root"/*) intree=1; crel=${cache#"$root"/}; excl=(":(exclude,literal)$crel") ;; esac # MUT:cachexcl

BAD=""
ZEROS=0000000000000000000000000000000000000000000000000000000000000000
tree_guard() { # tracked-path probe...: (all relative to the root) every probe ignored by git AND nothing tracked under the first
  local t=$1 pr; shift
  for pr in "$@"; do
    git check-ignore -q -- "$pr" 2>/dev/null || { BAD="$pr is inside the work tree and is not ignored by git"; return 1; } # MUT:ignoreguard
  done
  [ -z "$(git ls-files -- ":(literal)$t" 2>/dev/null)" ] || { BAD="git tracks files under $t"; return 1; } # MUT:trackedguard
  return 0
}
cache_dir_verdict() { # 0 = trusted (or not created yet); 1 = BAD says why
  local p=$cache stop="" list=() l perms m g o
  BAD=""
  if [ -n "$cache_base" ]; then stop=$cache_base; elif [ "$intree" = 1 ]; then stop=$root; fi
  while [ -n "$p" ] && [ "$p" != "$stop" ]; do
    if [ -L "$p" ]; then BAD="$p is a symlink"; return 1; fi # MUT:symlinkguard
    if [ -e "$p" ]; then
      [ -d "$p" ] || { BAD="$p is not a directory"; return 1; } # MUT:notdir
      [ -O "$p" ] || { BAD="$p is not owned by the current user"; return 1; } # MUT:ownerguard
      list+=("$p")
    fi
    [ -n "$stop" ] || break
    p=${p%/*}
  done
  [ "${#list[@]}" -gt 0 ] || return 0
  perms=$(stat_modes ${list[@]+"${list[@]}"}) || { BAD="cannot stat the cache directory"; return 1; }
  while IFS= read -r l; do
    m=000${l%% *}; g=${m: -2:1}; o=${m: -1}
    if [ $(( (g | o) & 2 )) -ne 0 ]; then BAD="${l#* } is writable by group or others"; return 1; fi # MUT:permguard
  done <<< "$perms"
  return 0
}
if [ "$intree" = 1 ]; then probes=("$crel/$ZEROS" "$crel/.entry.probe" "$crel/.run.probe/out"); [ -n "${GATE_CACHE_LOG:-}" ] || probes+=("$crel/hits.log"); tree_guard "$crel" ${probes[@]+"${probes[@]}"} || refuse_location "cache directory refused: $BAD"; fi # MUT:probes
cache_dir_verdict || refuse_location "cache directory refused: $BAD"
CACHE_OK=0; [ -d "$cache" ] && CACHE_OK=1
ensure_cache_dir() { # create (0700) and re-verify; 1 = unusable
  [ "$CACHE_OK" = 1 ] && return 0
  ( umask 077; mkdir -p "$cache" ) 2>/dev/null || return 1
  cache_dir_verdict || return 1 # MUT:recreatecheck
  CACHE_OK=1
}
lf=${GATE_CACHE_LOG:-$cache/hits.log}
if [ -n "${GATE_CACHE_LOG:-}" ]; then
  case $lf in /*) ;; *) lf="$root/$lf" ;; esac
  case $lf in "$root"/*) tree_guard "${lf#"$root"/}" "${lf#"$root"/}" || refuse_location "GATE_CACHE_LOG refused: $BAD" ;; esac # MUT:logguard
fi
specs=(${inputs[@]+"${inputs[@]}"} ${excl[@]+"${excl[@]}"})

# ---- the content identity of the inputs -----------------------------------------
list_files() { # NUL-separated, sorted, unique: what --inputs selects
  git ls-files -z --cached --others --exclude-standard -- ${specs[@]+"${specs[@]}"} | LC_ALL=C sort -zu # MUT:untracked
}
load_files() { # FILES = the listing, in a bash array: ONE git + ONE sort, no per-file process
  local f
  FILES=()
  while IFS= read -r -d '' f; do FILES+=("$f"); done < <(list_files)
}
nlines() { # number of lines in $1 (0 for the empty string), no process
  # a read loop, not ${s//$NL/}: that substitution is quadratic in bash 3.2 (2000 lines never finished)
  local s=$1 n=0
  [ -n "$s" ] || { echo 0; return; }
  while IFS= read -r _; do n=$((n + 1)); done <<< "$s"
  echo "$n"
}

argv_bad() { # word reason -> BAD (the two ways out are always named)
  BAD="argv word '${1//$NL/\\n}' $2: add --inputs <path> so the file is keyed, or pass the argument through sh -c '...' together with explicit --inputs for what the gate reads"
}
argv_checks() { # THE rule (header: THE COMMAND LINE), from scratch on every call; KEPT is the hashed list; 1 with BAD
  local w t n f LIST=""
  for w in ${cmd[@]+"${cmd[@]}"}; do
    [ -n "$w" ] || continue
    case $w in /*) t=$w ;; *) t=./$w ;; esac # MUT:argvbase
    [ -e "$t" ] || [ -L "$t" ] || continue # MUT:argvexist
    case $w in *"$NL"*) argv_bad "$w" "names an existing path whose name contains a newline, which cannot be keyed safely"; return 1 ;; esac # MUT:argvnl
    if [ -L "$t" ]; then argv_bad "$w" "is a symlink (a symlink word is never accepted, whatever it points to)"; return 1; fi # MUT:argvlink
    case $w in /*) argv_bad "$w" "is an absolute path (only a plain relative path is matched to the files --inputs keys)"; return 1 ;; esac # MUT:argvabs
    case /$w/ in */../*) argv_bad "$w" "has a '..' component (it is not normalised, so it cannot be matched to a keyed file)"; return 1 ;; esac # MUT:argvdotdot
    if [ -d "$t" ]; then argv_bad "$w" "is a directory (a directory is never keyed as a whole)"; return 1; fi # MUT:argvdir
    n=$w
    while case $n in *//*) true ;; *) false ;; esac; do n=${n//\/\//\/}; done # MUT:argvslash
    while case $n in ./*) true ;; *) false ;; esac; do n=${n#./}; done # MUT:argvdot
    # ONE printf builtin, not `LIST="$LIST$f$NL"` per file: that append re-copies the growing string for every file (quadratic; the
    # 3.4k-file entry of evidence-shard-selftest spent over half its --explain here, ~10 s idle, past a 60 s wall cap on a loaded runner)
    if [ -z "$LIST" ]; then LIST=$NL; if [ "${#KEPT[@]}" -gt 0 ]; then printf -v f '%s\n' "${KEPT[@]}"; LIST=$LIST$f; fi; fi
    case $LIST in *"$NL$n$NL"*) ;; *) argv_bad "$w" "is not one of the files --inputs keys (ignored by git, dropped by an exclusion pathspec, under no --inputs pathspec, or a special file)"; return 1 ;; esac # MUT:argvmember # MUT:argvrefuseall
  done
  return 0
}

compute_identity() { # sets KEPT, META, CONTENT; returns 1 with BAD naming what cannot be keyed
  local f gl n
  BAD=""; META=""; CONTENT=""; KEPT=()
  while IFS= read -r -d '' gl; do
    case $gl in 160000\ *) BAD="${gl#*$'\t'}: a submodule (gitlink) cannot be keyed by content; exclude it from --inputs"; return 1 ;; esac # MUT:gitlink
  done < <(git ls-files -s -z -- ${specs[@]+"${specs[@]}"} 2>/dev/null)
  load_files
  for f in ${FILES[@]+"${FILES[@]}"}; do
    case $f in *"$NL"*) BAD="$f: a path containing a newline cannot be keyed"; return 1 ;; esac # MUT:nlpath
    if [ -L "$f" ]; then
      [ -f "$f" ] || { BAD="$f: a symlink whose target is a directory, is dangling or is not a regular file cannot be keyed by content"; return 1; } # MUT:linkdir
    elif [ -e "$f" ]; then
      [ -f "$f" ] || { BAD="$f: not a regular file (directory, nested repository or special file) cannot be keyed by content"; return 1; } # MUT:notregular
    else continue                    # a tracked file deleted from the tree: it leaves the key
    fi
    [ -r "$f" ] || { BAD="$f: unreadable, cannot be keyed by content"; return 1; } # MUT:unreadable
    KEPT+=("$f")
  done
  if [ "${#KEPT[@]}" -gt 0 ]; then
    n=${#KEPT[@]}
    META=$(printf '%s\0' ${KEPT[@]+"${KEPT[@]}"} | meta_raw | awk -F'|' "$EXECAWK") # MUT:meta
    CONTENT=$(printf '%s\0' ${KEPT[@]+"${KEPT[@]}"} | xargs -0 "${SHA[@]}" -- 2>/dev/null) # MUT:content
    [ "$(nlines "$META")" -eq "$n" ] || { BAD="could not stat every input (expected $n lines)"; return 1; } # MUT:countstat # MUT:count
    [ "$(nlines "$CONTENT")" -eq "$n" ] || { BAD="could not hash every input (expected $n lines)"; return 1; } # MUT:counthash # MUT:count
  fi
  argv_checks # last: META and CONTENT are already set when it fails (the store decision tells the two apart)
}

# EVERY pathspec must match something on its own, whatever their number (a typo must
# not silently shrink the input set)
p=""
for p in ${inputs[@]+"${inputs[@]}"}; do
  if ! IFS= read -r -d '' _ < <(git ls-files -z --cached --others --exclude-standard -- "$p" 2>/dev/null); then refuse "inputs matched nothing: refusing to cache over nothing (pathspec '$p')"; fi # MUT:guardps
done
compute_identity || refuse "$BAD"
[ -n "$META" ] || refuse "inputs matched nothing: refusing to cache over nothing (no matched file exists in the tree)" # MUT:guardmeta

TOOLSEC=""
for t in ${tools[@]+"${tools[@]}"}; do
  o=$(bash -c "$t" 2>&1) || refuse "--tool failed: $t" # MUT:toolfail
  TOOLSEC="$TOOLSEC${#t}:$t${#o}:$o;" # MUT:tools
done
FORMAT_SEC="$FORMAT_VERSION${GATE_CACHE_TEST_FORMAT:+|test:$GATE_CACHE_TEST_FORMAT}"
BASHV=$(bash --version 2>&1); BASHV="${BASHV%%$'\n'*}${GATE_CACHE_TEST_BASHV:+|test:$GATE_CACHE_TEST_BASHV}"
UNAME="$(uname -sm)${GATE_CACHE_TEST_UNAME:+|test:$GATE_CACHE_TEST_UNAME}"  # = `uname -s` and `uname -m`
SELFSHA=$("${SHA[@]}" < "$self"); SELFSHA=${SELFSHA%% *} # MUT:self
EPOCH=${GATE_CACHE_EPOCH:-1}
DAILY=off
if [ "$daily" = 1 ]; then DAILY="$(date -u +%Y-%m-%d)${GATE_CACHE_TEST_TODAY:+|test:$GATE_CACHE_TEST_TODAY}"; fi

key=$( {
  printf 'format\0%s\0' "$FORMAT_SEC" # MUT:keyformat
  printf 'name\0%s\0' "$name" # MUT:keyname
  printf 'argv\0'; printf '%s\0' ${cmd[@]+"${cmd[@]}"} # MUT:keyargv
  printf 'meta\0%s\0' "$META"
  printf 'content\0%s\0' "$CONTENT"
  printf 'tools\0%s\0' "$TOOLSEC"
  printf 'bash\0%s\0' "$BASHV" # MUT:keybash
  printf 'uname\0%s\0' "$UNAME" # MUT:keyuname
  printf 'self\0%s\0' "$SELFSHA"
  printf 'epoch\0%s\0' "$EPOCH" # MUT:keyepoch
  for n in ${envs[@]+"${envs[@]}"}; do if [ -n "${!n+x}" ]; then printf 'env\0%s\0set\0%s\0' "$n" "${!n}"; else printf 'env\0%s\0unset\0' "$n"; fi; done # MUT:keyenv
  printf 'daily\0%s\0' "$DAILY" # MUT:keydaily
} | "${SHA[@]}" ); key=${key%% *}
[ "${#key}" = 64 ] || refuse "could not compute the key"

if [ "$explain" = 1 ]; then
  printf 'key %s\nname %s\nepoch %s\ndaily %s\ncache %s\n' "$key" "$name" "$EPOCH" "$DAILY" "$cache"
  for n in ${envs[@]+"${envs[@]}"}; do if [ -n "${!n+x}" ]; then printf 'env %s set\n' "$n"; else printf 'env %s unset\n' "$n"; fi; done
  [ -z "$SEAMS" ] || printf 'test-seams %s\n' "$SEAMS"
  printf -- '--- content (sha256  path)\n%s\n--- meta (exec|path|link target)\n%s\n' "$CONTENT" "$META"
  exit "$RC_INFO"
fi

# ---- the cache ------------------------------------------------------------------
tmpd="" gpid="" p1="" p2="" gsig="" logged="" termed="" grc=0
# cleanup removes the file `ent` names: an INHERITED `ent` must never name a victim, so it starts empty
ent="" # MUT:entinit
start=$SECONDS
# How the gate is started (header: SIGNALS): a background job of a non-interactive shell has SIGINT and SIGQUIT ignored, and
# so would everything it starts. With perl the gate is exec'd through a one-liner that sets both back to the default (same pid).
LAUNCH_PL='$SIG{INT} = $SIG{QUIT} = "DEFAULT"; { exec { $ARGV[0] } @ARGV; } print STDERR "gate-run-cached: cannot run $ARGV[0]: $!\n"; exit($!{ENOENT} ? 127 : 126);'
launch=()
if command -v perl >/dev/null 2>&1; then launch=(perl -e "$LAUNCH_PL" --); fi # MUT:sigreset
# SHUTDOWN IS BOUNDED: no blocking `wait` runs after a signal or inside cleanup (a wait on a child that the group's INT already
# killed, or that ignores every signal, may never report). stop_pids signals, polls `kill -0` for 2 s, then KILLs and polls 1 s
# more: the wrapper reaches its exit whatever its children do. (`sleep 0.1`: GNU and BSD sleep both take a fraction; the bound is elapsed $SECONDS, so with no usable `sleep` the wait spins, never shorter.)
live=""
alive() { # narrows $live to the pids that still exist
  local p keep=""
  for p in $live; do if kill -0 "$p" 2>/dev/null; then keep="$keep $p"; fi; done
  live=$keep
}
have_sleep=""
if command -v sleep >/dev/null 2>&1; then have_sleep=1; fi
poll_gone() { # seconds bound: returns 0 once no pid in $live exists, 1 when the bound ran out
  local t0=$SECONDS
  while :; do
    alive; [ -n "$live" ] || return 0
    # the bound is ELAPSED TIME, never a count of sleeps: a missing `sleep`, or one that rejects 0.1 (minimal busybox), fails at once and a count would run out in microseconds, KILLing before the gate's trap ran. A diff above N is more than N real seconds; `sleep` is only a throttle, without it this spins.
    [ $((SECONDS - t0)) -le "$1" ] || return 1 # MUT:nosleepgrace
    [ -z "$have_sleep" ] || sleep 0.1 2>/dev/null || :
  done
}
stop_pids() { # signal pid...
  local sig=$1 p
  shift
  live=""
  for p in "$@"; do if kill -"$sig" "$p" 2>/dev/null; then live="$live $p"; fi; done
  poll_gone 2 && return 0 # MUT:bounded
  for p in $live; do kill -KILL "$p" 2>/dev/null; done
  poll_gone 1 || :
  return 0
}
cleaning=""
cleanup() { # EXIT (also after TERM and INT): the gate and the relays are ours to stop; an interrupted run is logged, never stored
  [ -z "$cleaning" ] || return 0 # once: a signal during cleanup neither restarts it nor changes what it decides
  cleaning=1
  trap '' INT TERM
  local sig
  if [ -n "$gpid" ]; then
    sig=${gsig:-TERM} # MUT:sigfwd
    [ "$sig" != INT ] || [ "${#launch[@]}" -gt 0 ] || sig=TERM # MUT:sigintnoperl
    stop_pids "$sig" "$gpid" # MUT:gatekill
  fi
  # shellcheck disable=SC2086 # the relay pids are plain numbers (or empty)
  stop_pids TERM $p1 $p2
  [ -z "$tmpd" ] || rm -rf "$tmpd"
  [ -z "${ent:-}" ] || rm -f "$ent" 2>/dev/null # a signal during the store phase must not leave a partial `.entry.*`
  [ -z "$gsig" ] || [ -n "$logged" ] || log_outcome INTERRUPTED $((SECONDS - start)) # MUT:intlog
}
# The trap does the minimum: it records the signal in gsig FIRST (the first one wins); every later decision reads gsig
sig_exit() { case $gsig in INT) exit 130 ;; *) exit 143 ;; esac; }
trap cleanup EXIT
trap '[ -n "$gsig" ] || gsig=TERM; sig_exit' TERM
trap '[ -n "$gsig" ] || gsig=INT; sig_exit' INT
# A TERM or INT between the fork and the assignment of gpid is only recorded (gate_arm), then acted on once the gate is known
gate_arm() { termed=""; trap 'termed=TERM' TERM; trap 'termed=INT' INT; }
gate_wait() { # after `... & gpid=$!`: wait for the gate (a trapped signal ends the wait at once and exits through cleanup); grc = its code
  trap '[ -n "$gsig" ] || gsig=TERM; sig_exit' TERM; trap '[ -n "$gsig" ] || gsig=INT; sig_exit' INT
  if [ -n "$termed" ]; then gsig=$termed; sig_exit; fi
  wait "$gpid"; grc=$?
  # a signal recorded while the wait ended: never on to another wait (the relays), straight to the bounded shutdown
  if [ -n "$gsig" ]; then sig_exit; fi
  gpid=""
}

log_outcome() { # outcome seconds
  logged=1
  if [ -z "${GATE_CACHE_LOG:-}" ]; then ensure_cache_dir || return 0
  else case $lf in */*) ( umask 077; mkdir -p "${lf%/*}" ) 2>/dev/null ;; esac; fi
  printf 'gate-cache: %s\t%s\t%s\t%s\t%s%s\n' "$1" "${TSNOW:=$(utc)}" "$name" "$key" "$2" "${SEAMS:+${TAB}test-seams=$SEAMS}" >> "$lf" 2>/dev/null || true # MUT:logprefix
}

COMMIT_RE='^commit=(([0-9a-f]{40,64}|nocommit)(\+dirty)?)$'
TS_RE='^timestamp=([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z)$'
DUR_RE='^duration=([0-9]+)$'
SHA_RE='^output_sha256=[0-9a-f]{64}$'
COUNT_RE='^count=([0-9]{0,9})$'
E_commit="" E_ts="" E_dur=0 E_count=""
counted=0; for w in ${cmd[@]+"${cmd[@]}"}; do [ "$w" != --count ] || counted=1; done

entry_valid() { # 0 only for a complete, self-consistent entry for THIS name and key
  local f="$cache/$key" l i=0
  local L=()
  [ -f "$f" ] && [ -r "$f" ] || return 1 # MUT:valid
  while IFS= read -r l || [ -n "$l" ]; do
    L[i]=$l; i=$((i + 1))
    [ "$i" -le 60 ] || return 1 # MUT:enttoomany
  done < "$f"
  [ "$i" -ge 11 ] || return 1 # MUT:entlen
  # an entry written before the count existed (v1) is a MISS: the gate runs for real, where its tools are, and stores a v2
  [ "${L[0]}" = "gate-cache-entry v2" ] || return 1 # MUT:enthdr
  [ "${L[1]}" = "name=$name" ] || return 1 # MUT:entname
  [ "${L[2]}" = "key=$key" ] || return 1 # MUT:entkey
  [ "${L[3]}" = "rc=0" ] || return 1 # MUT:entrc
  [[ ${L[4]} =~ $COMMIT_RE ]] || return 1; E_commit=${BASH_REMATCH[1]} # MUT:entcommit
  [[ ${L[5]} =~ $TS_RE ]] || return 1; E_ts=${BASH_REMATCH[1]} # MUT:ents
  [[ ${L[6]} =~ $DUR_RE ]] || return 1; E_dur=${BASH_REMATCH[1]} # MUT:entdur
  [[ ${L[7]} =~ $SHA_RE ]] || return 1 # MUT:entsha
  [[ ${L[8]} =~ $COUNT_RE ]] || return 1; E_count=${BASH_REMATCH[1]} # MUT:entcount
  # a COUNTED gate (run through `--count`) is cached only WITH its count: an entry without one would be a HIT that carries nothing,
  # and the trend gate would then fail on it for ever. It is invalid, so the suite runs again and stores a complete entry.
  [ "$counted" != 1 ] || [ -n "$E_count" ] || return 1 # MUT:entcounted
  [ "${L[9]}" = "--- last 20 lines" ] || return 1 # MUT:entl20
  [ "${L[$((i - 1))]}" = "--- end" ] || return 1 # MUT:entend
  return 0
}

# A run directory left by a wrapper that was SIGKILLed is swept once it is older than a day (one `find`, never
# following a symlink, only directories of this very shape, only where the run may write; a failure is no error).
if [ "$do_write" = 1 ] && [ "$CACHE_OK" = 1 ]; then find -P "$cache" -maxdepth 1 -type d -name '.run.*' -mtime +0 -exec rm -rf {} + >/dev/null 2>&1 || :; fi # MUT:sweep # MUT:sweepage # MUT:sweepro # MUT:sweeptype

# write_entry OUT ERR DURATION: the entry for $name/$key from a run that PASSED (stdout file, stderr file). One writer for a normal store
# and for the verify path's correction of a lying count: what a real run produced is a legitimate entry.
write_entry() {
  local fo=$1 fe=$2 dur=$3 outsha gcount gmut tail20 ent
  outsha=$(cat "$fo" "$fe" | sha)
  # LC_ALL=C and stderr dropped: a locale that rejects the gate's bytes ("Illegal byte sequence") must not write into the gate's stderr
  # the gate's own count line (`gate-count: N`, printed by scripts/run-once.sh --quiet --count): part of the cached VALUE, never of the key
  gcount=$(LC_ALL=C sed -n 's/^gate-count: \([0-9]\{1,9\}\)$/\1/p' "$fo" 2>/dev/null | tail -n 1) # MUT:gcount
  # the MUTATION-RED count of the run (`gate-mutred: N`, printed by run-once.sh --quiet --count): a sidecar `<key>.mutred` BESIDE the entry (the v2 entry format
  # is untouched), written before the entry, removed when this run printed none, so a HIT replays what the stored run counted and never invents a number
  gmut=$(LC_ALL=C sed -n 's/^gate-mutred: \([0-9]\{1,9\}\)$/\1/p' "$fo" 2>/dev/null | tail -n 1)
  if [ -n "$gmut" ]; then printf '%s\n' "$gmut" > "$cache/$key.mutred" 2>/dev/null || rm -f "$cache/$key.mutred" 2>/dev/null; else rm -f "$cache/$key.mutred" 2>/dev/null; fi
  tail20=$( { cat "$fo" "$fe" | tail -n 20 | LC_ALL=C tr -d '\000' | LC_ALL=C sed 's/^/| /'; } 2>/dev/null )
  ent=$(mktemp "$cache/.entry.XXXXXX") || ent=""
  if [ -n "$ent" ]; then
    {
      printf 'gate-cache-entry v2\nname=%s\nkey=%s\nrc=0\ncommit=%s\ntimestamp=%s\nduration=%s\noutput_sha256=%s\ncount=%s\n--- last 20 lines\n' \
        "$name" "$key" "$commit" "${TSNOW:=$(utc)}" "$dur" "$outsha" "$gcount"
      [ -z "$tail20" ] || printf '%s\n' "$tail20"
      printf -- '--- end\n'
    } > "$ent" && mv -f "$ent" "$cache/$key" && log_outcome STORE "$dur" # MUT:atomic
    rm -f "$ent" 2>/dev/null
  fi
}
commit_of() { # the commit the entry records, as the MISS path computes it
  local c; c=$(git rev-parse --verify -q HEAD 2>/dev/null) || c=nocommit
  [ -z "$(git status --porcelain -- . ${excl[@]+"${excl[@]}"} 2>/dev/null)" ] || c="$c+dirty"
  printf '%s' "$c"
}
# A LIE (a cached PASS the verify re-run contradicts) is repaired in the same run and MARKED: `<cache dir>.lie` tells the workflow that the
# run failed on a lie, so it still saves the corrected bundle (an ordinary failure writes no marker and saves nothing).
lie_marker() { [ "$do_write" = 1 ] && [ "$CACHE_OK" = 1 ] && : > "${cache%/}.lie" 2>/dev/null || :; } # MUT:liemarker

# ---- HIT ------------------------------------------------------------------------
if [ "$do_read" = 1 ] && entry_valid; then
  if [ "$do_verify" = 1 ]; then # MUT:verify
    exec 0</dev/null # MUT:stdinverify
    gate_arm
    # the re-run's stdout goes to a file first: its `gate-count:` line is compared with the stored count, then it is passed on
    vout=""; tmpd=$(mktemp -d "${TMPDIR:-/tmp}/gate-verify.XXXXXX" 2>/dev/null) && vout="$tmpd/out" || vout=/dev/null
    ${launch[@]+"${launch[@]}"} ${cmd[@]+"${cmd[@]}"} <&0 >"$vout" & gpid=$! # MUT:sigverify
    gate_wait; vrc=$grc
    dur=$((SECONDS - start))
    [ "$vout" = /dev/null ] || cat "$vout"
    if [ "$vrc" -eq 0 ]; then
      vcount=""; [ "$vout" = /dev/null ] || vcount=$(LC_ALL=C sed -n 's/^gate-count: \([0-9]\{1,9\}\)$/\1/p' "$vout" | tail -n 1)
      # a count that differs from the stored one means it depends on something the key does not cover (locale, tools, uid...):
      # the entry is deleted and the run fails ONCE, loudly; the next run stores a fresh entry
      if [ -n "$E_count" ] && [ "$vcount" != "$E_count" ]; then # MUT:countlie
        printf '%s: COUNT LIE: the count depends on an undeclared input (stored %s, re-run %s) for key %s; the entry is replaced by this re-run\n' "$name" "$E_count" "${vcount:-none}" "$key" >&2
        rm -f "$cache/$key"
        # the re-run really executed the suite and passed: its result is a legitimate fresh entry (only when the inputs did not move meanwhile)
        before="$META$NL$CONTENT"
        if [ "$vout" != /dev/null ] && [ -n "$vcount" ] && [ "$do_write" = 1 ] && [ "$CACHE_OK" = 1 ] && compute_identity && [ "$before" = "$META$NL$CONTENT" ]; then commit=$(commit_of); write_entry "$vout" /dev/null "$dur"; fi # MUT:liereplace
        lie_marker
        log_outcome LIE "$dur"
        exit "$RC_LIE"
      fi
      log_outcome VERIFY "$dur"; exit 0
    fi
    printf '%s: CACHE LIE — cached PASS for key %s but the command fails now; an input is undeclared\n' "$name" "$key" >&2
    rm -f "$cache/$key"
    lie_marker
    log_outcome LIE "$dur"
    exit "$RC_LIE"
  fi
  printf 'gate-cache: HIT %s: cached PASS — proven at %s %s, %ss saved (key %s)%s\n' "$name" "$E_commit" "$E_ts" "$E_dur" "${key:0:12}" "${SEAMS:+ [TEST SEAM: $SEAMS]}" # MUT:hitprefix
  # the count the run printed as `gate-count: N` when this content last ran, handed on so a HIT and a real run say the same thing
  [ -z "$E_count" ] || printf 'gate-cache: COUNT %s\n' "$E_count" # MUT:cnthit
  # the MUTATION-RED count the storing run printed (sidecar): replayed verbatim; absent or not a number = nothing is said
  if [ -r "$cache/$key.mutred" ]; then _m=$(head -n 1 "$cache/$key.mutred" 2>/dev/null); case "$_m" in ''|*[!0-9]*) ;; *) [ "${#_m}" -le 9 ] && printf 'gate-cache: MUTRED %s\n' "$_m" ;; esac; fi
  log_outcome HIT "$E_dur"
  exit 0
fi

# ---- MISS: run, and store only a clean pass --------------------------------------
outcome=MISS ; [ "$bypass" = 1 ] && outcome=BYPASS
commit=nocommit
fellback=0   # 1 = the run could not use the cache machinery and goes uncached: stdin is then left alone
if [ "$do_write" = 1 ]; then
  # why = the FIRST thing that stops the relay machinery (empty = all there); the notice names exactly that
  why=""
  if [ -e /dev/fd/61 ] || [ -e /dev/fd/62 ]; then why="file descriptor 61 or 62 is open in the caller, and the output relay reserves both" # MUT:whyfds
  elif ! ensure_cache_dir; then why="the cache directory $cache is not usable"
  elif ! tmpd=$(mktemp -d "$cache/.run.XXXXXX" 2>/dev/null); then why="no run directory could be created in $cache"
  elif ! command -v perl >/dev/null 2>&1; then why="perl is not on PATH (the output relay needs it)" # MUT:whyperl
  elif ! mkfifo "$tmpd/fo" "$tmpd/fe" 2>/dev/null; then why="mkfifo is missing or failed (the output relay needs two named pipes)" # MUT:whymkfifo
  fi
  if [ -z "$why" ]; then
    commit=$(git rev-parse --verify -q HEAD 2>/dev/null) || commit=nocommit
    [ -z "$(git status --porcelain -- . ${excl[@]+"${excl[@]}"} 2>/dev/null)" ] || commit="$commit+dirty"
  else
    printf 'gate-run-cached: not caching this run: %s; running uncached\n' "$why" >&2
    do_write=0; fellback=1; [ -z "$tmpd" ] || rm -rf "$tmpd"; tmpd=""
  fi
fi
# STDIN (header): every run that can serve a HIT or store a pass (off and --no-cache store) sees /dev/null, so a stored pass and a
# later run saw the same stdin; only the uncached fallback, which stores nothing, leaves it alone
[ "$fellback" = 1 ] || exec 0</dev/null # MUT:stdinnull # MUT:stdinoff # MUT:stdinfallback

outsha="" tail20="" relay_ok=1
if [ "$do_write" = 1 ]; then
  # the gate writes PIPES, one relay per pipe copies them (header: OUTPUT RELAY); fds 61 and 62 are ours (a caller that
  # holds either was sent uncached above), and the gate does not inherit them
  marker=$'\037'"gate-cache-end:$$.$RANDOM$RANDOM$RANDOM.$SECONDS" # MUT:markerfixed
  exec 61<>"$tmpd/fo" 62<>"$tmpd/fe"
  perl -e "$RELAY_PL" "$marker" "$tmpd/out" < "$tmpd/fo" 61>&- 62>&- & p1=$!
  perl -e "$RELAY_PL" "$marker" "$tmpd/err" < "$tmpd/fe" >&2 61>&- 62>&- & p2=$!
  # no job control (`set -m` would put the gate in a BACKGROUND process group, and a gate that reads /dev/tty is then stopped
  # by SIGTTIN while the wrapper waits for it): the gate stays in the wrapper's own group; gate_arm / gate_wait forward a TERM or INT
  gate_arm
  ${launch[@]+"${launch[@]}"} ${cmd[@]+"${cmd[@]}"} <&0 > "$tmpd/fo" 2> "$tmpd/fe" 61>&- 62>&- & gpid=$! # MUT:gatepipe # MUT:jobctl
  gate_wait; rc=$grc
  printf '%s\n' "$marker" >&61 2>/dev/null; printf '%s\n' "$marker" >&62 2>/dev/null # MUT:endmarker
  exec 61>&- 62>&-
  wait "$p1"; r1=$?; wait "$p2"; r2=$?
  p1="" p2=""
  [ "$r1" = 0 ] && [ "$r2" = 0 ] || relay_ok=0
else
  # readonly miss and the uncached fallback: the caller's own descriptors and (on the fallback) its stdin, but still a background
  # job the wrapper waits for, so that a TERM or INT is acted on at once (header: SIGNALS)
  gate_arm
  ${launch[@]+"${launch[@]}"} ${cmd[@]+"${cmd[@]}"} <&0 & gpid=$! # MUT:sigplain
  gate_wait; rc=$grc
fi
dur=$((SECONDS - start))
log_outcome "$outcome" "$dur"

store_ok=0
if [ "$rc" -eq 0 ] && [ "$do_write" = 1 ]; then # MUT:storecond
  if [ "$relay_ok" != 1 ]; then printf '%s: not cached — its output could not be relayed in full (stdout or stderr closed or failing)\n' "$name" >&2 # MUT:relayok
  else
    before="$META$NL$CONTENT"
    if compute_identity && [ "$before" = "$META$NL$CONTENT" ]; then store_ok=1 # MUT:recheck # MUT:argvrecheck
    else printf '%s: not cached — the inputs changed while the command ran%s\n' "$name" "${BAD:+ ($BAD)}" >&2; fi
  fi
fi
if [ "$store_ok" = 1 ] && [ "$counted" = 1 ] && ! LC_ALL=C grep -q '^gate-count: [0-9]' "$tmpd/out" 2>/dev/null; then # MUT:nocountstore
  printf '%s: not cached — a counted gate printed no gate-count line\n' "$name" >&2; store_ok=0
fi
if [ "$store_ok" = 1 ]; then write_entry "$tmpd/out" "$tmpd/err" "$dur"; fi
exit "$rc"
