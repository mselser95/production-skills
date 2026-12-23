#!/usr/bin/env bash
# suite-inputs-check.sh -- prove that a suite's DECLARED inputs cover what it really reads.
#
# WHY. benchmarks/suite-inputs.tsv declares, per selftest suite, the pathspecs whose content keys the
# gate cache (scripts/gate-run-cached.sh). A cache hit on an incomplete declaration serves a stale
# green: the one failure a cache must never have. Verify mode on master catches it one push late;
# this check catches it before the row lands. It runs the suite once under
# `strace -f -e trace=openat,execve`, takes every file the run opened successfully (not write-only)
# or executed, keeps those that are repo files (tracked, or untracked and not ignored, as of the
# start), and fails on every one that no pathspec of the row covers.
#
# Usage: suite-inputs-check.sh [--root DIR] [--tsv FILE] (--all | <suite>...)
#   <suite>   a row id of the tsv, the suite's path relative to the repo root; it is run as
#             `bash <suite>` from the root with stdin /dev/null
#   --all     every row of the tsv (slow: it runs every suite once)
#   --root    the repo root (default: the root of the repo this script lives in)
#   --tsv     the declaration (default: <root>/benchmarks/suite-inputs.tsv)
# The tsv: `<suite>TAB<pathspec>[TAB<pathspec>...]`, `#` lines and blank lines ignored. A pathspec is
# a git pathspec relative to the root and may not start with `-`.
#
# TRACE-FAULT: when strace itself reports `ptrace(PTRACE_...): Input/output error` (a race it has with multi-threaded tracees, no option avoids it)
# the row is printed `TRACE-FAULT`, exits 0 (not a pass: unverified; not a suite failure), and is logged in the ledger; the 3rd in a row FAILs (exit 3).
# EXIT CODES, one per verdict class (a reader of "exit 1" must never have to guess which failure it was):
#   0   ok: every suite's reads are declared; an UNTRACED row and a TRACE-FAULT (see above) also exit 0 (not a pass, not a failure)
#   1   VERDICT=SUITE-FAILED: the suite itself exited non-zero under strace (a trace of a failed run is incomplete, so it never counts as a pass)
#   2   VERDICT=UNDECLARED-READ or UNDECLARED-TOOL: the suite reads a path, or runs a tool, that no pathspec / `tool:` column of its row covers
#   3   VERDICT=TRACE-FAULT-LIMIT (3rd TRACE-FAULT in a row), EXPIRED-UNTRACEABLE (an @untraceable past its date) or NO-TRACE (strace left no read):
#       the tracer could not verify the row
#   64  usage or environment: a bad flag, a malformed or duplicated row, an unknown suite, a missing suite file, strace or git missing.
#       A missing strace is NEVER a pass.
# With several rows the exit is the HIGHEST code of any row (so any non-zero fails a caller that only tests `!= 0`).
# SUMMARY LINE: each row prints ONE line first, then its detail lines:
#   suite-inputs: <row>: VERDICT=<ok|UNTRACED|TRACE-FAULT|SUITE-FAILED|UNDECLARED-READ|UNDECLARED-TOOL|TRACE-FAULT-LIMIT|EXPIRED-UNTRACEABLE|NO-TRACE> exit=<code> ...
# SUITE-FAILED carries the failing case, taken from the suite's own output (its first FAIL / not ok line): `case=<text>`.
#
# TOOLS ARE INPUTS TOO. Every program the run executes from OUTSIDE the repo (execve, by basename: perl,
# cat, git, sha256sum ...) must be declared, as a `tool:<name>` column of the row or of the shared row
# `@tools` (applies to every suite; not itself a suite). An undeclared one is `UNDECLARED-TOOL <suite> runs
# <name>`. Declaring is the half this script proves; the other half is the cache key keying that tool's
# version (--tool): the wiring must pass every declared tool to gate-run-cached.sh. Not detectable here:
# PATH, other environment variables and the image digest (strace sees what runs, not what chose it).
#
# WHAT COUNTS AS AN INPUT: any path under the root the suite LOOKS AT, not only files it opens:
#   - a successful open/exec of a repo file: that file must be covered by a pathspec;
#   - a stat, access or readlink of a path (strace %file class), and a FAILED open or stat of any
#     path under the root (`[ -f data/opt.txt ]`, an optional file that is absent): the path is an input
#     even when it does not exist, because creating it changes the result. It must be matched by a
#     pathspec (a name, a directory prefix or a glob; `.` matches all);
#   - a directory listing (getdents: a glob, `ls`, `find`): the DIRECTORY is an input, so a pathspec
#     must cover the whole directory (the dir, a parent, or a glob that matches it), never a list of
#     the files that are in it today;
#   - git state: any access under <root>/.git needs the token `@git` in the row. `@git` means the
#     suite reads HEAD, the index or objects, so the cache wrapper must key the HEAD tree and the index
#     (and, for `git show HEAD:x` object reads, the objects: keyed only if the wrapper does it).
# A relative path is resolved against the process's real cwd (strace -y prints it). Pathspec magic
# (`:(...)`) is refused; a pathspec is a name, a directory, a glob or `.`.
# LIMITS (stated, not hidden): reads through a file descriptor inherited from before the run, mmap of
# an already-open file, and files read by a process strace cannot trace (setuid) are not seen. A
# success on a path that did not exist at the start (the suite made it) and on a git-ignored file is
# not an input. Programs executed from /tmp or /var/tmp (the suite's own fixtures) are not tools; the
# toolchain internals under .../pkg/tool/ count as `go`; the dynamic loader (ld-linux*.so*, ld-musl*, ld.so) and a
# compiler driver's linker internals (collect2, lto-wrapper, ld, ld.bfd, ld.gold, ld.lld, rust-lld) are no tool at all.
# TWO NAMED TOOL LIMITS, pinned by the selftest (KNOWN-LIMIT (a), (b)):
#   (a) a script a suite writes under /tmp and deletes before it exits: its #! interpreter is read after
#       the run, so it is missed;
#   (b) a real tool COPIED (not linked) into a /tmp dir and run from there is skipped as a /tmp fixture.
# The cache key MUST include the image digest; without it these are false greens (every tool that is
# copied or interpreted from /tmp comes from the image).
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
die() { echo "suite-inputs-check: $*" >&2; exit 64; }

root=''; tsv=''; all=0; suites=()
while (($#)); do
  case $1 in
    --root) (($# >= 2)) || die "--root needs a directory"; root=$2; shift 2 ;;
    --tsv) (($# >= 2)) || die "--tsv needs a file"; tsv=$2; shift 2 ;;
    --all) all=1; shift ;;
    -h|--help) sed -n 2,50p "${BASH_SOURCE[0]}"; exit 0 ;;
    -*) die "unknown flag: $1" ;;
    *) suites+=("$1"); shift ;;
  esac
done
[ -n "$root" ] || root=$(cd "$here/.." && pwd)
root=$(cd "$root" 2>/dev/null && pwd -P) || die "no such root"
[ -n "$tsv" ] || tsv=$root/benchmarks/suite-inputs.tsv
if ((all)); then ((${#suites[@]} == 0)) || die "--all takes no suite names"; elif ((${#suites[@]} == 0)); then die "name a suite or pass --all"; fi

command -v strace >/dev/null 2>&1 || die "strace is not installed: this check cannot run, and a check that cannot run never passes"
command -v git >/dev/null 2>&1 || die "git is not installed"
[ -r "$tsv" ] || die "no declaration at $tsv"
git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$root is not a git work tree"

# Parse the tsv into parallel arrays; every malformed row is exit 64.
ids=(); specs=(); n=0; shared_tools=''
while IFS= read -r line || [ -n "$line" ]; do
  n=$((n + 1))
  case $line in ''|'#'*) continue ;; esac
  IFS=$'\t' read -r -a f <<<"$line"
  ((${#f[@]} >= 2)) || die "$tsv:$n: a row needs a suite and at least one pathspec"
  id=${f[0]}
  [ -n "$id" ] || die "$tsv:$n: empty suite id"
  for e in "${ids[@]+"${ids[@]}"}"; do [ "$e" = "$id" ] && die "$tsv:$n: duplicate row for $id"; done
  if [ "$id" = "@tools" ]; then shared_tools=$(printf '%s\n' "${f[@]:1}" | sed -n 's/^tool://p'); continue; fi
  for ((i = 1; i < ${#f[@]}; i++)); do
    [ -n "${f[i]}" ] || die "$tsv:$n: empty pathspec in $id"
    case ${f[i]} in tool:) die "$tsv:$n: empty tool name in $id" ;; esac
    case ${f[i]} in :*) die "$tsv:$n: pathspec magic is not supported: ${f[i]}" ;; esac
    case ${f[i]} in -*) die "$tsv:$n: pathspec starts with '-': ${f[i]}" ;; esac
  done
  ids+=("$id"); specs+=("${line#*$'\t'}")
done <"$tsv"
((${#ids[@]})) || die "$tsv has no rows"
if ((all)); then suites=(${ids[@]+"${ids[@]}"}); fi

scratch=$(mktemp -d "${TMPDIR:-/tmp}/suite-inputs.XXXXXX") || die "no scratch dir"
trap 'rm -rf -- "$scratch"' EXIT
# Every repo file as of the start: tracked, or untracked and not ignored. NUL-split, one per line.
git -C "$root" ls-files -z --cached --others --exclude-standard | tr '\0' '\n' | LC_ALL=C sort -u >"$scratch/repo" || die "git ls-files failed"

# awk: strace lines to "<kind> <ok|miss|err> <absolute normalised path>" (POSIX awk only: mawk and gawk alike).
# kind E = execve, D = a directory listed (getdents), P = any other path lookup (open, stat, access, readlink ...).
read -r -d '' AWK <<'AWKEOF'
function norm(p,   n, a, i, s, k, out) {
  n = split(p, a, "/"); k = 0
  for (i = 1; i <= n; i++) {
    if (a[i] == "" || a[i] == ".") continue
    if (a[i] == "..") { if (k > 0) k--; continue }
    s[++k] = a[i]
  }
  out = ""
  for (i = 1; i <= k; i++) out = out "/" s[i]
  return out == "" ? "/" : out
}
function quoted(s,   i, c, esc) {          # s starts just after an opening quote
  esc = 0
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (esc) { esc = 0; continue }
    if (c == "\\") { esc = 1; continue }
    if (c == "\"") return substr(s, 1, i - 1)
  }
  return ""
}
# the cwd of each traced process: the root process (its first line execs the suite) starts in ROOT, a child
# inherits its parent's cwd at the clone, anything else is UNKNOWN and a relative path in it fails closed
FNR == 1 { pid = FILENAME; sub(/^.*trace\./, "", pid); if (pid in CWDOF) CWD = CWDOF[pid]; else if ($0 ~ /^execve\(/ && index($0, SUITE) > 0) CWD = ROOT; else CWD = "" }
{
  line = $0
  par = index(line, "(")
  if (par == 0) next
  name = substr(line, 1, par - 1)
  if (name !~ /^[a-z_0-9]+$/) next
  rest = line; last = ""
  while ((i = index(rest, " = ")) > 0) { rest = substr(rest, i + 3); last = rest }
  if (last == "") next
  st = (last ~ /^[0-9]/) ? "ok" : ((last ~ /^-1 (ENOENT|ENOTDIR)/) ? "miss" : "err")   # an absent path is an input; EINVAL and friends are not
  args = substr(line, par + 1)
  fdp = ""
  if (match(args, /^[A-Z_0-9]+<[^>]*>/)) {
    fdp = substr(args, 1, RLENGTH)
    isc = (fdp ~ /^AT_FDCWD</)
    sub(/^[A-Z_0-9]+</, "", fdp); sub(/>$/, "", fdp)
    if (isc) CWD = fdp
  }
  if (name ~ /^(clone|clone3|fork|vfork)$/) { if (st == "ok") CWDOF[last + 0] = CWD; next }
  if (name == "chdir") {
    if (st == "ok") {
      q = index(args, "\""); p = quoted(substr(args, q + 1))
      if (substr(p, 1, 1) == "/") CWD = norm(p); else if (CWD != "") CWD = norm(CWD "/" p); else CWD = ""
    }
    next
  }
  if (name ~ /^getdents/) { if (fdp != "") print "D ok " norm(fdp); next }
  if (name ~ /^symlink(at)?$/) {      # a link made during the run (a PATH shim): exec through it names the REAL file
    if (st == "ok") {
      q = index(args, "\""); tgt = quoted(substr(args, q + 1))
      r2 = substr(args, q + 1 + length(tgt) + 1)
      base = CWD
      if (match(r2, /[A-Z_0-9]+<[^>]*>/)) { base = substr(r2, RSTART, RLENGTH); sub(/^[A-Z_0-9]+</, "", base); sub(/>$/, "", base) }
      q2 = index(r2, "\""); lnk = quoted(substr(r2, q2 + 1))
      if (lnk != "" && tgt != "" && base != "") {
        if (substr(lnk, 1, 1) != "/") lnk = base "/" lnk
        lnk = norm(lnk)
        if (substr(tgt, 1, 1) != "/") { d = lnk; sub(/\/[^\/]*$/, "", d); tgt = d "/" tgt }
        LINK[lnk] = norm(tgt)
      }
    }
    next
  }
  if (name ~ /^(unlink|mkdir|rmdir|rename|chmod|fchmod|chown|fchown|lchown|truncate|mknod|symlink|link|utime|setxattr|lsetxattr|removexattr|chdir|umount|mount|chroot|statfs|execveat)/) next
  q = index(args, "\"")
  if (q == 0) next
  p = quoted(substr(args, q + 1))
  if (p == "") next
  if (name ~ /^open/ && args ~ /O_WRONLY/ && args !~ /O_RDWR/) next
  if (substr(p, 1, 1) != "/") {
    base = (fdp != "") ? fdp : CWD
    if (base == "") { print "R miss " p; next }
    p = base "/" p
  }
  p = norm(p)
  if (name == "execve") for (n = 0; n < 10 && (p in LINK); n++) p = LINK[p]
  print ((name == "execve") ? "E" : "P") " " st " " p
}
AWKEOF

# does a declared pathspec cover rel path $1 (name, directory prefix, glob, or `.`)?
covers() {
  local r=$1 p
  for p in ${paths[@]+"${paths[@]}"}; do
    p=${p%/}
    [ "$p" = . ] && return 0
    [ "$r" = "$p" ] && return 0
    [[ $r == "$p"/* ]] && return 0
    # shellcheck disable=SC2053 # the pathspec is a glob on purpose
    [[ $r == $p ]] && return 0
  done
  return 1
}

ledger=${SUITE_INPUTS_FAULT_LEDGER:-$root/benchmarks/suite-inputs-faults.tsv}
rc=0
# check_row <suite>: runs in a subshell (its stdout is buffered so the summary line leads); prints the detail lines, leaves the
# verdict class in $scratch/cls and the summary tail in $scratch/sum, and returns the row's exit code.
check_row() {
  local suite=$1
  row=''
  for ((i = 0; i < ${#ids[@]}; i++)); do [ "${ids[i]}" = "$suite" ] && row=${specs[i]}; done
  [ -n "$row" ] || die "no row for $suite in $tsv"
  [ -f "$root/$suite" ] || die "the suite file $suite does not exist under $root"
  IFS=$'\t' read -r -a ps <<<"$row"
  paths=(); tools=$shared_tools; usegit=0; bpf=--seccomp-bpf; untr=''; warm=0
  for e in "${ps[@]}"; do case $e in tool:*) tools=$tools$'\n'${e#tool:} ;; @git) usegit=1 ;; @plain-strace) bpf='' ;; @warm-go) warm=1 ;; @untraceable*) untr=$e ;; *) paths+=("$e") ;; esac; done
  ((${#paths[@]})) || die "the row for $suite declares no pathspec"
  if [ -n "$untr" ]; then
    # `@untraceable:<YYYY-MM-DD>:<reason>`: the tracer cannot trace this suite today. Dated (<= 2026-12-26) and reasoned, or refused; past its date it FAILS.
    # Its DECLARED inputs stay as they are (the pre-push guard and the cache key still use them); only the proof by trace is skipped, loudly.
    u_date=${untr#@untraceable:}; u_reason=${u_date#*:}; u_date=${u_date%%:*}
    [[ $untr == @untraceable:* && $untr == *:*:* ]] || die "$suite: '@untraceable' needs a date and a reason: @untraceable:<YYYY-MM-DD>:<reason>"
    [[ $u_date =~ ^20[0-9]{2}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]] || die "$suite: @untraceable date '$u_date' is not YYYY-MM-DD"
    [ -n "${u_reason// /}" ] || die "$suite: @untraceable needs a reason after the date"
    [[ $u_date > 2026-12-26 ]] && die "$suite: @untraceable date $u_date is past the 2026-12-26 cap"
    if [[ ${SUITE_INPUTS_TODAY:-$(date +%F)} > $u_date ]]; then
      echo "FAIL $suite: @untraceable expired on $u_date ($u_reason): trace it again or move the date with a new reason"
      echo EXPIRED-UNTRACEABLE >"$scratch/cls"; echo "expired=$u_date" >"$scratch/sum"
      return 3
    else
      echo "UNTRACED $suite until $u_date: $u_reason"
      echo UNTRACED >"$scratch/cls"; echo "until=$u_date" >"$scratch/sum"
    fi
    return 0
  fi
  printf '%s\n' "$tools" | LC_ALL=C sort -u >"$scratch/dtools"
  git -C "$root" ls-files -z --cached --others --exclude-standard -- ${paths[@]+"${paths[@]}"} | tr '\0' '\n' | LC_ALL=C sort -u >"$scratch/declared" || die "git ls-files failed for $suite"
  rm -f "$scratch"/trace.* "$scratch"/reads* "$scratch/rel" "$scratch"/u.*
  gocache_env=()
  if ((warm)); then
    # `@warm-go`: strace dies with `ptrace(PTRACE_LISTEN): Input/output error` when a Go process exits while a thread is still starting
    # (exit_group racing a new thread's first stop), and a COLD Go build/vet/test is a fan-out of such processes. Run the suite once
    # UNTRACED against a private GOCACHE, then trace it against the warmed cache: build, vet and test hit the cache, so the traced run
    # starts one `go` per command and no compile/link/test-binary fan-out. The cache lives outside the repo, so it adds no read to the
    # declared set; the warm run only fills it and its verdict is ignored (the traced run is the verdict).
    rm -rf "$scratch/gocache"; mkdir -p "$scratch/gocache"
    (cd "$root" && GOCACHE="$scratch/gocache" bash "$suite" </dev/null >"$scratch/warm.out" 2>&1) || true
    gocache_env=(env "GOCACHE=$scratch/gocache")
  fi
  (cd "$root" && ${gocache_env[@]+"${gocache_env[@]}"} strace -ff ${bpf:+$bpf} -qq -y -s 4096 -e 'trace=%file,%process,getdents64,?getdents' -o "$scratch/trace" -- bash "$suite" </dev/null >"$scratch/out" 2>&1)
  srv=$?
  fault=0
  if ((srv != 0)) && grep -aqE '^strace: ptrace\(PTRACE_[A-Z_]+.*\): Input/output error' "$scratch/out"; then fault=1; fi
  if ((fault)); then
    # TRACE-FAULT: strace ITSELF died (`ptrace(PTRACE_LISTEN): Input/output error`, an exit_group racing a new thread's first stop; no strace
    # option avoids it). That is the tracer's fault, not the suite's (the selftests shards run the suite), and it is not a pass: this run's
    # inputs stay UNVERIFIED. The suite is NOT re-run here (a retry would hide the rate). Bound: a row whose last 2 ledger entries are
    # TRACE-FAULT too (3 in a row) FAILs, so a tracer that cannot trace a row never passes by repetition. Ledger: SUITE_INPUTS_FAULT_LEDGER
    # (default benchmarks/suite-inputs-faults.tsv), lines `<run id><TAB><suite><TAB>TRACE-FAULT|ok`, committed by hand; a CI run prints the line to add
    # and appends it only to its own checkout. Any other non-zero exit is a FAIL exactly as before.
    streak=0
    if [ -f "$ledger" ]; then
      streak=$(awk -F'\t' -v S="$suite" '/^#/ || $2 != S {next} $3 == "TRACE-FAULT" {n++; next} {n = 0} END {print n + 0}' "$ledger")
    fi
    line=$(printf '%s\t%s\tTRACE-FAULT' "${SUITE_INPUTS_RUN_ID:-${GITHUB_RUN_ID:-local}}" "$suite")
    if ((streak >= 2)); then
      echo "FAIL $suite: TRACE-FAULT again ($((streak + 1)) in a row in $ledger): strace cannot trace this row, its inputs have not been verified for $((streak + 1)) runs"
      echo TRACE-FAULT-LIMIT >"$scratch/cls"; echo "in_a_row=$((streak + 1))" >"$scratch/sum"; fcode=3
    else
      echo "TRACE-FAULT $suite: strace itself failed (${streak} earlier in a row), inputs NOT verified this run; ledger line: ${line//$'\t'/ | }"
      echo TRACE-FAULT >"$scratch/cls"; echo "in_a_row=$((streak + 1))" >"$scratch/sum"; fcode=0
    fi
    [ -f "$ledger" ] && printf '%s\n' "$line" >>"$ledger"
    return "$fcode"
  fi
  for f in "$scratch"/trace.*; do echo "${f##*.} $f"; done | LC_ALL=C sort -n | cut -d' ' -f2- >"$scratch/tlist"
  mapfile -t tfiles <"$scratch/tlist"
  awk -v ROOT="$root" -v SUITE="$suite" "$AWK" ${tfiles[@]+"${tfiles[@]}"} >"$scratch/reads" 2>/dev/null || die "awk failed parsing the trace of $suite"
  [ -s "$scratch/reads" ] || { echo "FAIL $suite: the trace holds no read at all (strace did not trace the run)"; echo NO-TRACE >"$scratch/cls"; return 3; }
  # tools: every executed file is resolved first. A repo file or a script under /tmp is no tool, but its #! interpreter
  # is; anything else is a tool by the name it was run as (toolchain internals count as go). A symlink in a /tmp
  # shim dir therefore still names the real tool.
  tm=''; [ -n "${TMPDIR:-}" ] && tm=${TMPDIR%/}/
  grep -a '^E ok ' "$scratch/reads" | cut -c6- | LC_ALL=C sort -u | while IFS= read -r ep; do
    rp=$(realpath -- "$ep" 2>/dev/null) || rp=$ep
    case $rp in
      "$root"/*|/tmp/*|/var/tmp/*) : ;;
      */pkg/tool/*) echo go ;;
      # the dynamic loader (exec'd directly to start a program) and a compiler driver's linker internals are no tool a suite CHOOSES: they run
      # because a declared tool (cc, rustc, python3) does, and their versions are that tool's
      */ld-linux*.so*|*/ld-musl-*.so*|*/ld64.so*|*/ld.so|*/ld.so.[0-9]*|*/collect2|*/lto-wrapper|*/ld|*/ld.bfd|*/ld.gold|*/ld.lld|*/rust-lld) : ;; # MUT:toolinternals
      *) if [ -n "$tm" ] && [[ $rp == "$tm"* ]]; then :; else echo "${ep##*/}"; fi ;;
    esac
    if [ -f "$rp" ]; then
      l=''; IFS= read -r l <"$rp" 2>/dev/null || true
      case $l in
        '#!'*)
          # shellcheck disable=SC2086 # word splitting of the #! line is the point
          set -- ${l#\#!}
          w=${1:-}; shift
          if [ "${w##*/}" = env ]; then
            w=''; for a in "$@"; do case $a in -*|*=*) ;; *) w=$a; break ;; esac; done
          fi
          [ -n "$w" ] && echo "${w##*/}" ;;
      esac
    fi
  done | LC_ALL=C sort -u >"$scratch/rtools"
  LC_ALL=C comm -23 "$scratch/rtools" "$scratch/dtools" >"$scratch/badtools"
  # everything under the root, as <kind> <status> <relative path>
  awk -v R="$root" '{ p = $3; if (p == R) p = "."; else if (index(p, R "/") == 1) p = substr(p, length(R) + 2); else next; print $1, $2, p }' "$scratch/reads" >"$scratch/rel"
  : >"$scratch/u.files"; : >"$scratch/u.dirs"; : >"$scratch/u.miss"; gitread=0
  # successful reads of repo files: exact, through the files the pathspecs name
  awk '$2 == "ok" && $1 != "D" {print $3}' "$scratch/rel" | LC_ALL=C sort -u | { grep -v -e '^\.git$' -e '^\.git/' || true; } >"$scratch/okp"
  LC_ALL=C comm -12 "$scratch/okp" "$scratch/repo" >"$scratch/mine"
  LC_ALL=C comm -23 "$scratch/mine" "$scratch/declared" >"$scratch/u.files"
  # a repo DIRECTORY looked up (`[ -d lib ]`) is an input: its existence must be covered by a pathspec (the root itself is not: every process looks at its cwd)
  { awk -F/ '{ q = ""; for (i = 1; i < NF; i++) { q = (q == "" ? "" : q "/") $i; print q } }' "$scratch/repo"; } | LC_ALL=C sort -u >"$scratch/repodirs"
  LC_ALL=C comm -12 "$scratch/okp" "$scratch/repodirs" | while IFS= read -r d; do
    # covered by a pathspec for the dir, or by any declared FILE inside it (the dir cannot vanish without that file changing)
    covers "$d" || awk -v d="$d/" 'index($0, d) == 1 { f = 1 } END { exit !f }' "$scratch/declared" || echo "$d"
  done >"$scratch/u.looks"
  grep -a '^R ' "$scratch/reads" | cut -c8- | LC_ALL=C sort -u >"$scratch/u.unres" || true
  # listed directories and failed lookups: matched against the pathspecs themselves
  while IFS=' ' read -r k st rp; do
    case $rp in .git|.git/*) gitread=1; continue ;; esac
    if [ "$k" = D ]; then covers "$rp" || echo "$rp" >>"$scratch/u.dirs"
    elif [ "$st" = miss ]; then
      # an option-shaped name (`-c`) that is no repo file is a tool stat-ing its own argument, not a look at a repo path (seen on the
      # GitHub runner: `python3 -I -c` probes `-c`). A repo file of that name (listed at start) still counts.
      case ${rp##*/} in -*) grep -qxF -- "$rp" "$scratch/repo" || continue ;; esac
      covers "$rp" || echo "$rp" >>"$scratch/u.miss"
    fi
  done < <(LC_ALL=C sort -u "$scratch/rel")
  LC_ALL=C sort -u -o "$scratch/u.dirs" "$scratch/u.dirs"; LC_ALL=C sort -u -o "$scratch/u.miss" "$scratch/u.miss"
  ((usegit)) && gitread=0
  nread=$(wc -l <"$scratch/mine" | tr -d ' ')
  nund=$(cat "$scratch/u.files" "$scratch/u.dirs" "$scratch/u.miss" "$scratch/u.looks" "$scratch/u.unres" | wc -l | tr -d ' '); nund=$((nund + gitread))
  nbad=$(wc -l <"$scratch/badtools" | tr -d ' ')
  if ((srv != 0)); then
    echo "FAIL $suite: the suite exited $srv under strace, so its trace is incomplete (last output: $(tail -n 3 "$scratch/out" | tr '\n' '|'))"
    # the failing case, from the suite's own output: its first FAIL / not ok line (selftests print `FAIL <case>` or `  FAIL <case> ...`)
    fcase=$(grep -aEm1 '^[[:space:]]*(FAIL|not ok|RED)[[:space:]]' "$scratch/out" | sed -E 's/^[[:space:]]+//' | cut -c1-120 | tr '\t' ' ')
    echo SUITE-FAILED >"$scratch/cls"; echo "suite_exit=$srv case=${fcase:-<none printed>}" >"$scratch/sum"
    return 1
  elif ((nund + nbad > 0)); then
    while IFS= read -r u; do echo "UNDECLARED-TOOL $suite runs $u"; done <"$scratch/badtools"
    ((gitread)) && echo "UNDECLARED-GIT $suite reads .git (declare @git)"
    while IFS= read -r u; do echo "UNDECLARED $suite reads $u"; done <"$scratch/u.files"
    while IFS= read -r u; do echo "UNDECLARED $suite lists $u"; done <"$scratch/u.dirs"
    while IFS= read -r u; do echo "UNDECLARED $suite probes $u"; done <"$scratch/u.miss"
    while IFS= read -r u; do echo "UNDECLARED $suite looks at directory $u"; done <"$scratch/u.looks"
    while IFS= read -r u; do echo "UNRESOLVED $suite $u"; done <"$scratch/u.unres"
    echo "FAIL $suite: $nund undeclared of $nread repo files read, $nbad undeclared tools"
    if ((nund == 0)); then echo UNDECLARED-TOOL >"$scratch/cls"; else echo UNDECLARED-READ >"$scratch/cls"; fi
    echo "undeclared_reads=$nund undeclared_tools=$nbad" >"$scratch/sum"
    return 2
  else
    [ -f "$ledger" ] && grep -qF "$(printf '\t%s\tTRACE-FAULT' "$suite")" "$ledger" && printf '%s\t%s\tok\n' "${SUITE_INPUTS_RUN_ID:-${GITHUB_RUN_ID:-local}}" "$suite" >>"$ledger"
    echo "ok $suite: $nread repo files read, all declared, $(wc -l <"$scratch/rtools" | tr -d ' ') tools declared"
    echo ok >"$scratch/cls"; echo "reads=$nread" >"$scratch/sum"
    return 0
  fi
}
rc=0
for suite in ${suites[@]+"${suites[@]}"}; do
  : >"$scratch/cls"; : >"$scratch/sum"
  rowout=$(check_row "$suite"); rrc=$?
  ((rrc == 64)) && exit 64
  cls=$(<"$scratch/cls"); sum=$(<"$scratch/sum")
  echo "suite-inputs: $suite: VERDICT=$cls exit=$rrc${sum:+ $sum}"
  [ -z "$rowout" ] || printf '%s\n' "$rowout"
  ((rrc > rc)) && rc=$rrc
done
exit "$rc"
