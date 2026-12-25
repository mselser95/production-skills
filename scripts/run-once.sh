#!/usr/bin/env bash
# run-once.sh -- run a gate or a selftest suite exactly ONCE, in a CLEAN ENVIRONMENT, and record
# the outcome, so a later step can ATTEST to it instead of running it again.
#
# WHY THIS EXISTS
#
# One CI run executed the same gate or selftest suite three or four times: `make
# check-fast` and `make selftests`, again inside mutation-baseline.sh (which ran
# every suite to count its cases), again as a GATES entry of `make evidence`, and
# once more as named workflow steps. Measured on the `gates` job: 847 s, of which
# `make evidence` alone was 484 s, almost all of it re-execution.
#
# THE PROPERTY THAT MUST SURVIVE: an attested PASS exists only if that exact gate
# command really ran, on this tree, in this run, and exited 0.
#
# TRUST MODEL (the same paragraph stands in run-once.sh and evidence-record.sh; a selftest pins that). A result line proves that this exact
# argv was executed by this runner, on this tree, in this run, under the allowlisted environment, and exited with the
# recorded status. It guards against ACCIDENTS: a stale line, a line of another run, tree, runner version or allowlist,
# a dry run, a relabelled command, and a gate weakened because something LEAKED from the caller's environment
# (a developer's or CI image's BASH_ENV, exported functions, aliases, SHELLOPTS, IFS, CDPATH, GLOBIGNORE, a gate switch
# such as SKIP=1). It is an accident guard, not a tamper guard: it does NOT guard against a tracked file or a job step
# that deliberately writes the results file or redefines the shell (the same trust as editing a gate; review catches
# it), nor against a substituted tool on PATH (PATH is trusted and passed as is).
#
# HOW A LINE IS MADE TRUE
#   * WHAT IS RECORDED IS DERIVED FROM WHAT IS EXECUTED, never supplied beside it.
#     The command column is the exact argv this script runs, each argument quoted
#     with `printf %q` and joined by single spaces (`canon`). There is no `--as`
#     label: a label is a claim, and nothing compared it to what ran.
#   * THE ENVIRONMENT IS CLEAN. The argv runs as `/usr/bin/env -i <allowlisted NAME=value ...> argv`. The
#     allowlist is the ALLOW array below, each name with its reason; anything else the caller or
#     a Makefile exported (SKIP=1, BASH_ENV, ENV, CDPATH, GLOBIGNORE, SHELLOPTS, BASHOPTS, IFS,
#     function exports, MAKEFLAGS, MAKELEVEL, a target-specific `export`) never reaches the gate.
#     Variables that WEAKEN a gate (REGISTRIES_DIR, DB_PIN_FAIL_DAYS, DB_PIN_TODAY,
#     MUTATION_BASELINE_*, SKILLS_STATIC_REQUIRE_ALL, ...) are not on it. The same environment is
#     used whether this is entered through make or directly. Each line carries a short hash of the
#     allowlist NAMES (never the values) and the hash of this script, and a reader trusts a line
#     only when both equal its own: editing the allowlist or the runner voids earlier lines.
#   * NOTHING IS RECORDED WITHOUT AN EXPLICIT RUN ID. With EVIDENCE_RUN_ID unset
#     (a developer machine, a pre-commit hook) the command still runs and its exit
#     code is returned, but no line is written and nothing can be attested, so a stale
#     local line can never vouch for anything and the file never grows. CI sets the id
#     per job attempt.
#   * NOTHING IS RUN OR RECORDED UNDER `make -n`, `-q` or `-t`. GNU make still executes a
#     recipe line containing $(MAKE) (or starting with `+`) in those modes. MAKEFLAGS and MFLAGS
#     are read the way make writes them: ONLY the first word, when it does not start with `-`, is
#     a cluster of single letters (`nw -- VAR=x`); a dashed word is scanned letter by letter and
#     the scan STOPS at a letter that takes an argument (C f I j l o O W E), because make writes
#     that argument attached (`-Otarget`, `-Iinc`, `-ofile`) and its letters are not flags. The
#     call exits 2 with one line, writing nothing. Make never sees these lines in a dry run when
#     the recipe has no $(MAKE); this is defence in depth.
#   * The line carries the tree identity measured before AND after the command, the
#     run id and the time. A reader (`resolve`) trusts a line only when every field is
#     strictly well-formed and every one matches what it is about to claim.
#
# RESULTS FILE: ${EVIDENCE_RESULTS:-.evidence/results.tsv}, one TSV line per run,
# fourteen columns, no header:
#   v3 | id | command | exit | duration_ms | output_sha256 | utc | epoch | tree | run | count | evidence | env | runner
# `command` is `canon` of the argv (for `bash -c '<loop>'` that is `bash -c <the loop,
# quoted>`). `tree` is `<HEAD>+clean`, `<HEAD>+dirty-<sha256>` or `<HEAD>+unstable` (the
# command changed the tree while it ran: never attestable). `run` is $EVIDENCE_RUN_ID.
# `count` is the suite's own case count (only with --count). `env` is the first 12 hex of the
# git object hash of the allowlist names; `runner` the first 16 hex of the git blob hash of this script.
# Keep the file under .evidence/ or outside the tree: a results file inside the tree is itself a
# change to it.
#
# WHEN A LINE IS WRITTEN, AND WHEN IT CAN BE ATTESTED
#   CI (run id set)                    written; attestable in the same run, same tree, <= MAX_AGE
#   local, EVIDENCE_RUN_ID set         written; attestable the same way
#   local, no run id                   runs the command, writes NOTHING, nothing attestable
#   under make -n / -q / -t            refused (exit 2): not run, not written
#
# TREE IDENTITY, and its boundary. HEAD plus tracked changes (`git diff HEAD --binary`,
# no textconv, no external diff) plus the CONTENT of untracked-not-ignored files, with
# the user's and the system's git config neutralised. It does NOT cover git-IGNORED
# files, the repo-local `.git/config`, or anything outside the work tree: a gate that
# reads an ignored file can change its verdict under an unchanged identity. That is not
# knowable from here; the age limit and the per-run id are the second guard (the runner's
# own hash is the third for this very file).
#
# Usage:
#   run-once.sh [--quiet] [--count] <id> -- <command...>
#       runs once, in the clean environment; exit code = the command's. --quiet prints nothing on
#       success and the last 20 lines on failure.
#   run-once.sh canon <arg...>     print the canonical command string of an argv
#   run-once.sh tree-id            print the tree identity
#   run-once.sh count              stdin -> the suite's case count (exit 1 if none)
#   run-once.sh summary <rc>       stdin -> the one-line evidence of a gate's output
#   run-once.sh resolve <id> <cmd> print `attested<TAB>...` or `miss<TAB><reason>`
#   run-once.sh resolve-set        stdin `id<TAB>cmd` lines -> one `id<TAB>attested|miss...` line each
#   run-once.sh counts             print `<id><TAB><command><TAB><count>` for every trusted passing line
# It may also be sourced (evidence-record.sh does, for canon / summary / resolve): nothing runs then.
# Exit: the command's own (run) · 0 ok (others) · 1 nothing to report · 2 refused
# ---- end of header ----------------------------------------------------------------------------------------
# CLEAN START: the first executable lines, identical in scripts/run-once.sh and scripts/evidence-record.sh (a selftest
# pins that). A BASH_ENV, exported function, alias or SHELLOPTS leaked from the caller by accident is already in this
# shell before the first line runs, so nothing below may be a command that a function or an alias can stand in for.
# shellcheck disable=SC2188  # the redirection-only command IS the point (see its comment)
>/dev/null"${_:$((PS4=0)):0}"  # a redirection-only command is never traced; its arithmetic offset assigns PS4=0 BEFORE any traced command, so a leaked SHELLOPTS=xtrace with PS4='$(cmd)' expands nothing
POSIXLY_CORRECT=1  # an assignment: no command lookup. In POSIX mode the special builtins (exec, unset, set, export, eval, trap, :, .) are found BEFORE functions
\unset -f alias unalias declare typeset compgen command builtin type echo printf shopt local  # `\` defeats alias expansion (POSIX mode expands aliases in scripts); -f drops a function named like a non-special builtin used below
_cs_dirt=${_cs_dirt-}  # what is already known to be unclean; a sourcing script has recorded its own, never reset it here
_cs_al=$(\alias)  # an assignment (no alias can apply); the aliases are read BEFORE they are removed
\unalias -a  # from the next line on, no alias can stand in for a word
_cs_fn=$(\declare -F)  # every function defined at this point (an exported one is imported before the first line)
[[ -z "$_cs_al" ]] || _cs_dirt="$_cs_dirt alias"
[[ -z "$_cs_fn" ]] || _cs_dirt="$_cs_dirt function"
[[ "${IFS-x}" == $' \t\n' ]] || _cs_dirt="$_cs_dirt IFS"
IFS=$' \t\n'
\unset -v _cs_al _cs_fn
# Where this file is, without a `cd` (a sourcing script has not changed directory yet, and the re-exec below needs $0 as given).
case "${BASH_SOURCE[0]}" in /*) SELF="${BASH_SOURCE[0]}" ;; *) SELF="$PWD/${BASH_SOURCE[0]}" ;; esac

RESULTS="${EVIDENCE_RESULTS:-.evidence/results.tsv}"
# No default: an unset id disables recording and attestation (see the header).
RUN_ID="${EVIDENCE_RUN_ID:-}"
# a line older than this is not "this run" on a developer machine, where the file
# outlives the run that wrote it. CI never gets near it. A second guard after the run id.
MAX_AGE="${EVIDENCE_MAX_AGE:-3600}"

# THE ALLOWLIST: the only variables a gate, a suite or the recorder sees, taken from the caller
# when set. Built from an inventory of what the scripts named in GATES and the selftest
# directories READ from the environment (grep over them, 2026-11-27); a name is here for the
# reason beside it. Everything else, in particular every variable that can WEAKEN a gate, is
# dropped, and a selftest that needs such a variable for its own fake sets it itself.
ALLOW=(
  PATH                  # tools are found through it; TRUSTED and passed as is (a substituted tool is outside what a result line guards)
  HOME                  # install.sh:24 (cfg default), git and pip look in it
  TMPDIR                # brand-strings.sh:58, acceptance-audit-selftest.sh:58, every mktemp
  LANG LC_ALL LC_CTYPE  # sort / grep / awk collation, so a glob and a sort read alike
  TERM                  # tput-using tools; no gate reads it for a verdict
  USER LOGNAME          # git and mktemp identity fallbacks
  CI GITHUB_ACTIONS     # tool conventions only (pip, git); no repo script reads them (inventory)
  CLAUDE_CONFIG_DIR     # install.sh:24: tcb-integrity (`install.sh --verify`) reads the cfg dir CI installed into
  EVIDENCE_RUN_ID       # mutation-baseline.sh:72 reads the suite counts by run id; nested make selftests records
  EVIDENCE_RESULTS      # ...from the same results file
  GOROOT                # toolchain location (setup-go): where `go` and its stdlib live
  GOPATH                # toolchain location: `$(go env GOPATH)/bin` holds the pinned actionlint / shellcheck wrappers
  GOCACHE               # toolchain cache location: a missing one makes `go` rebuild or fail on a read-only HOME
  GOMODCACHE            # toolchain cache location: module downloads (pinned tool installs)
  GOPROXY               # where `go install` fetches pinned tools from (a mirror in CI); not a gate switch
  GOTOOLCHAIN           # which go toolchain is used (setup-go pins it); GOFLAGS stays OUT, it can change what builds
  LD_LIBRARY_PATH       # runner-provided shared libraries for python and tools; a location, not a switch
  pythonLocation        # setup-python: the interpreter's home, used by tool wrappers
  PKG_CONFIG_PATH       # runner library lookup for python builds; a location only
  RUNNER_TEMP           # runner scratch dir that CI steps use for tool installs (pr.yaml)
  RUNNER_OS             # runner OS name that tool wrappers branch on
  GITHUB_WORKSPACE      # checkout root; pr.yaml steps and tool wrappers resolve paths from it
  XDG_CACHE_HOME        # pip / tool cache location
  LINT_JOBS             # lint-parallel.sh:62: parallel shellcheck count, a resource knob; no verdict depends on it (LINT_SEVERITY stays OUT: it can weaken the gate) # MUT:lintjobs
  LINT_FILE_TIMEOUT     # lint-parallel.sh:65: per-file shellcheck watchdog seconds; a slow runner needs it raised, and a timeout is exit 2, never a pass # MUT:linttmo
  EVIDENCE_IN_GATE      # the marker "this process runs inside a gate": passed through the clean start so a nested recorder sees it; a GATE gets it forced to 1 (see the execution below)
)
ALLOW_EXTRA=()  # extra names a DIRECT run of this script keeps through its own clean start (set below); the recorder keeps its own list (ALLOW_EXTRA in evidence-record.sh)
CENV=()
build_env() {
  local n
  CENV=()
  for n in "${ALLOW[@]}"; do # MUT:allowextra
    if [[ -n "${!n+x}" ]]; then CENV+=("$n=${!n}"); fi
  done
}
ENV_SIG=""; RUNNER_SHA=""
contract() {
  [[ -z "$RUNNER_SHA" ]] || return 0
  # git's object hash, not sha256: one fast C binary instead of a perl start (`shasum`) per call,
  # and these two are identifiers of a contract, not secrets.
  local names; printf -v names '%s\n' "${ALLOW[@]}"
  ENV_SIG=$(git hash-object --stdin <<<"${names%$'\n'}"); ENV_SIG=${ENV_SIG:0:12}
  RUNNER_SHA=$(git hash-object --no-filters -- "$SELF"); RUNNER_SHA=${RUNNER_SHA:0:16}
}

# The canonical command string: every argument through printf %q, joined by one space.
# printf -v, not $(printf ...): no fork per argument.
canon() { local o="" a q; for a in "$@"; do printf -v q '%q' "$a"; o+="${o:+ }$q"; done; printf '%s' "$o"; }

# make_dry_run: true when make was started with -n / -q / -t (or their long forms). See the header
# for the grammar. dry_scan WORD: does this cluster of single letters hold n, q or t BEFORE a letter
# that takes an argument (the rest of the word is then that argument, not flags)?
dry_scan() {
  local s="$1" i c
  for (( i = 0; i < ${#s}; i++ )); do
    c=${s:i:1}
    case "$c" in
      [nqt]) return 0 ;;
      [CfIjlOoWE]) return 1 ;;
    esac
  done
  return 1
}
make_dry_run() {
  local v w idx
  set -f
  for v in "${MAKEFLAGS:-}" "${MFLAGS:-}"; do
    idx=0
    for w in $v; do
      case "$w" in
        --) break ;;
        --dry-run|--just-print|--recon|--question|--touch) set +f; return 0 ;;
        --*) ;;
        -*) if dry_scan "${w#-}"; then set +f; return 0; fi ;;
        *=*) ;;
        *) if (( idx == 0 )) && [[ "$v" != [[:space:]]* ]] && dry_scan "$w"; then set +f; return 0; fi ;;
      esac
      idx=$((idx+1))
    done
  done
  set +f
  return 1
}

# clean_start ATTEMPT [ARGS...]: is THIS shell clean? It is when every exported name is on the allowlist (plus the few bash
# always sets) AND no BASH_ENV / ENV / CDPATH / GLOBIGNORE is present AND no function or alias exists (the facts the
# prologue collected in _cs_dirt). Clean: leave POSIX mode and return. Otherwise re-exec this very script, ONCE, under
# `/usr/bin/env -i <allowlisted names>` and `bash -p`: env -i drops every other variable and exported function; -p makes
# bash ignore BASH_ENV, SHELLOPTS and imported functions (and BASHOPTS on bash 5; bash 3.2 relies on env -i for that one).
# The re-exec'd instance gets --clean-attempt=1 as an ARGUMENT and checks again; still unclean -> exit 2, never a loop.
# A make dry run is refused HERE, while MAKEFLAGS is still visible (the allowlist drops it).
clean_start() {
  _cs_att=$1; shift
  _cs_ok=" ${ALLOW[*]} ${ALLOW_EXTRA[*]-} PWD SHLVL _ OLDPWD "
  \set -f
  for _cs_n in $(\compgen -e); do
    [[ "$_cs_ok" == *" $_cs_n "* ]] || _cs_dirt="$_cs_dirt export:$_cs_n"
  done
  \set +f
  [[ -z "${BASH_ENV+x}${ENV+x}${CDPATH+x}${GLOBIGNORE+x}" ]] || _cs_dirt="$_cs_dirt var"
  if make_dry_run; then
    echo "refusing to run or write under a make dry run / question / touch (MAKEFLAGS='${MAKEFLAGS:-}' MFLAGS='${MFLAGS:-}')" >&2
    exit 2
  fi
  if [[ -z "$_cs_dirt" ]]; then
    \set +o posix
    \unset -v POSIXLY_CORRECT _cs_dirt _cs_att _cs_ok _cs_n
    return 0
  fi
  if [[ "$_cs_att" != 0 ]]; then
    echo "refusing to run: the clean start did not give a clean shell (attempt $_cs_att; unclean:$_cs_dirt)" >&2
    exit 2
  fi
  _cs_b=${BASH-}; [[ "$_cs_b" == /* && -x "$_cs_b" ]] || _cs_b=/bin/bash  # this bash, only if it is an absolute path to an executable
  build_env
  for _cs_n in ${ALLOW_EXTRA[@]+"${ALLOW_EXTRA[@]}"}; do if [[ -n "${!_cs_n+x}" ]]; then CENV+=("$_cs_n=${!_cs_n}"); fi; done
  exec /usr/bin/env -i ${CENV[@]+"${CENV[@]}"} "$_cs_b" --noprofile --norc -p "$0" --clean-attempt=1 "$@"
  exit 2
}
# run directly (not sourced): clean the shell BEFORE anything reads the arguments or changes directory
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  ALLOW_EXTRA=(EVIDENCE_MAX_AGE)  # run-once's own knob (the age limit of `resolve`): kept for a direct call, NEVER passed to a gate, and dropped by the recorder
  _cs_att=0
  if [[ "${1-}" == --clean-attempt=* ]]; then _cs_att=${1#--clean-attempt=}; \shift; fi
  clean_start "$_cs_att" "$@"
  cd "${SELF%/*}/.." || exit 2
fi
set -uo pipefail
for _v in "${!GIT_@}"; do unset "$_v"; done; unset _v
shopt -u nullglob failglob dotglob nocaseglob nocasematch globstar extglob 2>/dev/null
set +e +f +x +v

sha256() { local h; if command -v sha256sum >/dev/null 2>&1; then h=$(sha256sum); else h=$(shasum -a 256); fi; printf '%s' "${h%% *}"; }

now_ms() { if [[ -n "${EPOCHREALTIME:-}" ]]; then local t=${EPOCHREALTIME/[.,]/}; echo "${t:0:13}"; else echo "$(date +%s)000"; fi; }

# CPU OF THE SUITE'S TREE (sidecar cpu.tsv, never results.tsv): the bash builtin `times` prints this shell's own user/sys on line 1 and
# the CUMULATIVE user/sys of every child it has reaped on line 2 (`NmN.NNNs NmN.NNNs`); no fork, bash 3.2 and 5. It must run in THIS
# shell: `$(times)` is a subshell with no reaped children. cpu_snap FILE sets CPU_MS="<user_ms> <sys_ms>" (children, cumulative);
# two snapshots around the exec, subtracted, exclude the tree_id git calls that ran before it.
cpu_snap() {
  local f=$1 l2 u s
  times >"$f" 2>/dev/null
  { IFS= read -r _; IFS= read -r l2; } <"$f"
  u=${l2%% *}; s=${l2#* }
  CPU_MS="$(tms "$u") $(tms "$s")"
}
tms() { # NmN.NNNs -> integer ms
  local m=${1%%m*} r=${1#*m} sec frac
  r=${r%s}; sec=${r%%[.,]*}; frac=${r#*[.,]}; [[ "$r" == *[.,]* ]] || frac=000
  frac="${frac}000"; frac=${frac:0:3}
  echo $(( 10#${m:-0} * 60000 + 10#${sec:-0} * 1000 + 10#$frac ))
}

# git with the user's and the system's configuration neutralised: a textconv or an external
# diff driver in ~/.gitconfig must not decide what "the tree" is.
#
# GIT_OPTIONAL_LOCKS=0: the two tree measurements of a recorded run only READ. Without it `git status` (and `git diff`)
# opportunistically refresh the index and take .git/index.lock to write it back; with several run-once invocations on one
# repository at once (the recorder's selftest pool) that is a write nobody asked for, and a lock another git command of
# the same repository can trip over. With it git skips the refresh and never touches .git/index.
g() { GIT_OPTIONAL_LOCKS=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME=/dev/null/none git "$@"; } # MUT:optlocks

# own_dirs_out TEXT: OWN_OUT = TEXT without the lines `?? .prod/evidence[/]` and `?? .evidence[/]` (this tooling's own
# output directories), in bash: a pipeline into grep is more processes on every tree measurement.
OWN_OUT=""
own_dirs_out() {
  local l o="" nl=$'\n'
  while IFS= read -r l; do
    case "$l" in
      "?? .prod/evidence"|"?? .prod/evidence/"|"?? .evidence"|"?? .evidence/"|"") ;;
      *) o+="$l$nl" ;;
    esac
  done <<<"$1"
  OWN_OUT=${o%"$nl"}
}

# The tree identity. .prod/evidence and .evidence are this tooling's own output
# directories, so their existence must not be what makes the tree dirty.
tree_id() {
  local head st untracked h
  head=$(g rev-parse HEAD 2>/dev/null) || { echo "run-once: not a git work tree with a HEAD" >&2; return 1; }
  st=$(g status --porcelain --untracked-files=normal 2>/dev/null) || { echo "run-once: git status failed: no tree identity" >&2; return 1; }
  own_dirs_out "$st"; st=$OWN_OUT
  if [[ -z "$st" ]]; then echo "${head}+clean"; return 0; fi
  untracked=$(g ls-files -o --exclude-standard 2>/dev/null) || { echo "run-once: git ls-files failed: no tree identity" >&2; return 1; }
  untracked=$(printf '%s\n' "$untracked" | grep -vE '^(\.prod/evidence|\.evidence)/'; exit $(( $? > 1 ? 1 : 0 ))) || { echo "run-once: untracked filter failed: no tree identity" >&2; return 1; }
  h=$({ printf '%s\n' "$st"; g diff HEAD --no-ext-diff --no-textconv --binary 2>/dev/null || exit 1
        if [[ -n "$untracked" ]]; then printf '%s\n' "$untracked" | g hash-object --no-filters --stdin-paths 2>/dev/null || exit 1; fi
      } | sha256; ps=("${PIPESTATUS[@]}"); exit $((ps[0] || ps[1]))) || { echo "run-once: git diff/hash-object failed: no tree identity" >&2; return 1; }
  echo "${head}+dirty-${h}"
}

# dirty_list: the porcelain status lines, minus this tooling's own output directories (what tree_id hashes first).
dirty_list() { local st; st=$(g status --porcelain --untracked-files=normal 2>/dev/null); own_dirs_out "$st"; printf '%s\n' "$OWN_OUT"; }

# The suite's own case count. mutation-baseline.sh's fallback (a suite with no
# recorded line) carries the same expression; scripts/tests/run-once-selftest.sh pins
# that the two agree on every summary shape. It takes the
# number that PRECEDES `ok` or `case`, anywhere on the line: suites word their
# summary differently ("12 ok, 0 failed", "60 case(s), every verdict...",
# "probe-self gate selftest: 29 ok"), and matching any integer would pick up the
# "0 failed".
count_of() { local n; n=$(grep -oE '[0-9]+ (ok|case)' | tail -1 | grep -oE '^[0-9]+' || true); [[ -n "$n" ]] || return 1; echo "$n"; }

# The last non-empty UNINDENTED line. Every gate here ends with its own summary at
# column 0 ("52 keys -- 52 scored", "TCB verified: 309 files") and puts detail
# underneath it indented. A plain `tail -1` captured the DETAIL instead:
# probe-wiring's record read "excused: verify-standard.sh ..." rather than "13
# invoked + 1 declared-exception of 15", which is the number a reader actually
# wants. Measured on the first run of the evidence recorder.
#
# A record holding rc and no evidence is a boolean pretending to be an attestation,
# so a gate that prints nothing on success is a gate to invoke through its Makefile
# target instead -- `make actionlint` says "workflows valid", bare actionlint says
# nothing at all.
# make's own recursion chatter is filtered as well as suppressed. CI runs GNU make
# 4.x, which prints `make[1]: Entering/Leaving directory '...'` around every
# sub-make; those lines are unindented, so the rule above picked THEM as the
# summary. Measured on run 33284769197: three of nine gates recorded "make[1]:
# Leaving directory '/home/runner/work/production-skills/...'" as their evidence.
# --no-print-directory is passed to those gates too, but it cannot be observed on
# macOS (GNU make 3.81 never emits the lines), so a filter is kept as well.
summary_of() {
  local rc="$1" out line ev="" last=""
  IFS= read -r -d '' out || true
  while IFS= read -r line; do
    case "$line" in
      *[![:space:]]*) last="$line" ;;
      *) continue ;;
    esac
    case "$line" in
      "make: Entering directory"*|"make: Leaving directory"*|"make["[0-9]*"]: Entering directory"*|"make["[0-9]*"]: Leaving directory"*) continue ;;
      [[:space:]]*) continue ;;
    esac
    ev="$line"
  done <<<"$out"
  [[ -n "$ev" ]] || ev="$last"
  [[ -n "$ev" ]] || ev="(gate produced no output; verdict from exit code $rc alone)"
  printf '%s' "$ev"
}

clean_field() { local s="${1//[$'\t\r\n']/ }"; printf '%s' "${s:0:200}"; }

# The awk every reader shares: ONE strict definition of a well-formed line. Hand-written
# lines are the attack, so nothing is accepted by leniency: the exit code is 0 or 1..999 with
# no leading zero (`00` is not a pass), the epoch and the hash have fixed shapes, the id and
# the run id come from a fixed charset, exactly fourteen columns, no CR. No `{n}` intervals:
# the macOS awk does not implement them.
AWK_WF='
function wellformed(   n, tp, hd, tl) {
  if (NF != 14 || $1 != "v3") return 0
  if (index($0, "\r") > 0) return 0
  if ($2 !~ "^[A-Za-z0-9_:./-]+$") return 0
  if ($3 == "") return 0
  if ($4 !~ /^(0|[1-9][0-9]?[0-9]?)$/) return 0
  if ($5 !~ /^[0-9]+$/) return 0
  if (length($6) != 64 || $6 !~ /^[0-9a-f]+$/) return 0
  if ($7 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z$/) return 0
  if ($8 !~ /^[1-9][0-9]*$/ || length($8) < 9 || length($8) > 12) return 0
  n = split($9, tp, "+"); if (n != 2) return 0
  hd = tp[1]; tl = tp[2]
  if ((length(hd) != 40 && length(hd) != 64) || hd !~ /^[0-9a-f]+$/) return 0
  if (tl != "clean" && tl != "unstable") {
    if (substr(tl, 1, 6) != "dirty-" || length(tl) != 70 || substr(tl, 7) !~ /^[0-9a-f]+$/) return 0
  }
  if ($10 !~ "^[A-Za-z0-9_.:-]+$") return 0
  if ($11 != "" && $11 !~ /^(0|[1-9][0-9]*)$/) return 0
  if (length($13) != 12 || $13 !~ /^[0-9a-f]+$/) return 0
  if (length($14) != 16 || $14 !~ /^[0-9a-f]+$/) return 0
  return 1
}'

# resolve_core <want-file> <prefix 0|1>: for every `id<TAB>command` in the want file decide
# whether the results file holds a line this run may attest to. Never prints `attested`
# unless exactly the same id, command string, tree identity and run id are on a well-formed
# line within MAX_AGE, and every such line agrees on the exit code. A line dated more than
# 300 s in the future, or any malformed line, voids the WHOLE file.
resolve_core() {
  local want="$1" prefix="$2" tree
  [[ -e "$RESULTS" ]] || { awk -F'\t' -v p="$prefix" '{ printf "%smiss\tno-results-file\n", (p ? $1 "\t" : "") }' "$want"; return 0; }
  [[ -s "$RESULTS" ]] || { awk -F'\t' -v p="$prefix" '{ printf "%smiss\tempty-results-file\n", (p ? $1 "\t" : "") }' "$want"; return 0; }
  tree=$(tree_id) || { awk -F'\t' -v p="$prefix" '{ printf "%smiss\tno-tree-identity\n", (p ? $1 "\t" : "") }' "$want"; return 0; }
  contract
  # values go through ENVIRON, not -v: awk -v interprets backslash escapes in them
  GR_WANT="$want" GR_PREFIX="$prefix" GR_TREE="$tree" GR_RUN="$RUN_ID" GR_NOW="$(date +%s)" GR_MAXAGE="$MAX_AGE" GR_ENV="$ENV_SIG" GR_RUNNER="$RUNNER_SHA" awk -F'\t' "$AWK_WF"'
    BEGIN {
      tree = ENVIRON["GR_TREE"]; run = ENVIRON["GR_RUN"]; now = ENVIRON["GR_NOW"] + 0; maxage = ENVIRON["GR_MAXAGE"] + 0
      pre = ENVIRON["GR_PREFIX"] + 0; envsig = ENVIRON["GR_ENV"]; runner = ENVIRON["GR_RUNNER"]
      while ((getline l < ENVIRON["GR_WANT"]) > 0) { split(l, w, "\t"); nw++; wid[nw] = w[1]; key[w[1] "\t" w[2]] = nw }
    }
    NF == 0 { next }
    { seen++ }
    !wellformed() { bad = NR; next }
    ($8 + 0) > now + 300 { bad = NR; future = 1; next }
    { k = $2 "\t" $3 }
    (k in key) && $9 == tree && $10 == run && $13 == envsig && $14 == runner && now - $8 <= maxage {
      i = key[k]
      if (matched[i] && $4 != rc0[i]) conflict[i] = 1
      if (!matched[i]) rc0[i] = $4
      matched[i]++; line[i] = NR; rc[i] = $4; dur[i] = $5; sha[i] = $6; utc[i] = $7; ev[i] = $12
    }
    END {
      for (i = 1; i <= nw; i++) {
        p = pre ? wid[i] "\t" : ""
        if (bad)             { printf "%smiss\tmalformed-results-file (line %d%s)\n", p, bad, (future ? ", future-dated" : ""); continue }
        if (!seen)           { printf "%smiss\tempty-results-file\n", p; continue }
        if (!matched[i])     { printf "%smiss\tno-line-for-this-id-command-tree-run\n", p; continue }
        if (conflict[i])     { printf "%smiss\tconflicting-lines-for-this-id\n", p; continue }
        printf "%sattested\t%s\t%d\t%s\t%s\t%s\t%s\n", p, rc[i], line[i], dur[i], sha[i], utc[i], ev[i]
      }
    }' "$RESULTS"
}

# resolve <id> <canonical command>. No run id -> nothing is ever attested.
resolve() {
  [[ -n "$RUN_ID" ]] || { printf 'miss\tno-run-id\n'; return 0; }
  local w; w=$(mktemp "${TMPDIR:-/tmp}/run-once-want.XXXXXX") || return 2
  printf '%s\t%s\n' "$1" "$2" >"$w"
  resolve_core "$w" 0
  rm -f "$w"
}

# resolve-set: stdin `id<TAB>command` lines, one `id<TAB>attested|miss...` line back for each,
# the tree identity measured once.
resolve_set() {
  local w; w=$(mktemp "${TMPDIR:-/tmp}/run-once-want.XXXXXX") || return 2
  cat >"$w"
  if [[ -z "$RUN_ID" ]]; then awk -F'\t' '{ printf "%s\tmiss\tno-run-id\n", $1 }' "$w"; else resolve_core "$w" 1; fi
  rm -f "$w"
}

# counts: `<id><TAB><command><TAB><count>` for each id with exactly one outcome across its trusted
# lines, a zero exit, and a count. A malformed file, or no run id, yields nothing.
counts() {
  [[ -s "$RESULTS" && -n "$RUN_ID" ]] || return 0
  local tree; tree=$(tree_id) || return 0
  contract
  GR_TREE="$tree" GR_RUN="$RUN_ID" GR_NOW="$(date +%s)" GR_MAXAGE="$MAX_AGE" GR_ENV="$ENV_SIG" GR_RUNNER="$RUNNER_SHA" awk -F'\t' "$AWK_WF"'
    BEGIN { tree = ENVIRON["GR_TREE"]; run = ENVIRON["GR_RUN"]; now = ENVIRON["GR_NOW"] + 0; maxage = ENVIRON["GR_MAXAGE"] + 0; envsig = ENVIRON["GR_ENV"]; runner = ENVIRON["GR_RUNNER"] }
    NF == 0 { next }
    !wellformed() { bad = 1; next }
    ($8 + 0) > now + 300 { bad = 1; next }
    $9 == tree && $10 == run && $13 == envsig && $14 == runner && now - $8 <= maxage {
      key = $2 "\t" $3
      if (key in outcome && outcome[key] != $4 "/" $11) conflict[key] = 1
      outcome[key] = $4 "/" $11; rc[key] = $4; cnt[key] = $11; id[key] = $2; cm[key] = $3
      if (!(key in order)) { order[key] = ++n; names[n] = key }
    }
    END {
      if (bad) exit
      for (i = 1; i <= n; i++) { k = names[i]; if ((k in conflict) || rc[k] != 0 || cnt[k] == "") continue; print id[k] "\t" cm[k] "\t" cnt[k] }
    }' "$RESULTS"
}

# report-unstable LABEL=FILE...: DIAGNOSTICS ONLY (never a verdict). Each FILE is a `<results>.unstable` side file (`id<TAB>paths`)
# that run-once wrote when a suite dirtied the checkout; LABEL names where it came from (a CI shard). Prints one block, and one
# GitHub ::error annotation per suite (first 3 paths) when GITHUB_ACTIONS is set. Nothing at all when no file has a line.
report_unstable() {
  local a lab f id paths first any=0 gh=${GITHUB_ACTIONS-}
  for a in "$@"; do
    lab=${a%%=*}; f=${a#*=}
    [[ -s "$f" ]] || continue
    while IFS=$'\t' read -r id paths || [[ -n "$id" ]]; do
      [[ -n "$id" ]] || continue
      if (( ! any )); then any=1; echo "UNSTABLE SUITES: these suites changed the checkout while they ran, so their records are +unstable and drop their counts (mutation-trend then reports NO-COUNT):"; fi
      printf '  suite %s (%s) dirtied: %s\n' "$id" "$lab" "$paths" # MUT:reportunstable
      first=$(printf '%s' "$paths" | awk -F', ' '{ for (i = 1; i <= NF && i <= 3; i++) printf "%s%s", (i > 1 ? ", " : ""), $i }')
      [[ "$gh" != "true" ]] || printf '::error title=suite %s dirtied the checkout (%s)::%s\n' "$id" "$lab" "$first"
    done <"$f"
  done
  return 0
}

run_mode() {
  local quiet=0 want_count=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --quiet) quiet=1; shift ;;
      --count) want_count=1; shift ;;
      --as) echo "run-once: --as is gone: the recorded command is always the argv that runs" >&2; exit 2 ;;
      *) break ;;
    esac
  done
  local id="${1:-}"; shift || true
  [[ "$id" =~ ^[A-Za-z0-9_:./-]+$ && "$id" != -* ]] || { echo "run-once: bad or missing id '$id'" >&2; exit 2; }
  [[ "${1:-}" == "--" ]] || { echo "run-once: usage: run-once.sh [opts] <id> -- <command...>" >&2; exit 2; }
  shift
  (( $# > 0 )) || { echo "run-once: no command after --" >&2; exit 2; }
  if make_dry_run; then
    echo "run-once: refusing to run or record '$id' under a make dry run / question / touch (MAKEFLAGS='${MAKEFLAGS:-}' MFLAGS='${MFLAGS:-}')" >&2
    exit 2
  fi
  local record=0
  if [[ -n "$RUN_ID" ]]; then
    [[ "$RUN_ID" =~ ^[A-Za-z0-9_.:-]+$ ]] || { echo "run-once: EVIDENCE_RUN_ID has characters outside [A-Za-z0-9_.:-]" >&2; exit 2; }
    record=1
  fi
  local cmd; cmd=$(canon "$@")
  # ONE APPEND PER RECORD: concurrent invocations (the recorder's selftest pool) append to one results file, which is safe only
  # while a record leaves the shell in a single write(2) on an O_APPEND descriptor. bash's printf flushes its stdio buffer once, at the end
  # of the builtin, so that holds below the buffer size (4096 on Linux and macOS). Every column but the id, the command and the
  # run id is bounded (about 560 bytes with the 200-character evidence), so the unbounded three are capped here, BEFORE the gate
  # runs: a record that could be written in pieces is refused instead of risking two interleaved lines.
  if (( record )) && (( ${#id} + ${#cmd} + ${#RUN_ID} > 3000 )); then # MUT:reclen
    echo "run-once: id, command and run id are $(( ${#id} + ${#cmd} + ${#RUN_ID} )) characters (limit 3000): one record would not be a single append to the results file -- refusing, nothing was run" >&2
    exit 2
  fi
  build_env
  # THE GATE MARKER: every gate, recorded or not, gets EVIDENCE_IN_GATE=1, whatever the caller exported (env applies the last
  # assignment, so a caller's value, even an empty one, cannot clear it). A recorder nested in a gate refuses the suite cache.
  CENV+=("EVIDENCE_IN_GATE=1") # MUT:gatemarker
  # NO BYTECODE IN THE TREE: python writes __pycache__/ next to every module it imports, which changes tree_id under a running
  # suite and marks it, and every pool sibling running at the same time, +unstable (counts() then drops them). Forced, like the marker.
  CENV+=("PYTHONDONTWRITEBYTECODE=1") # MUT:nobytecode

  local tmp t0 t1 rc tree_a="" porc_a="" porc_b changed tree_b tree cnt="" ev osha now
  tmp=$(mktemp "${TMPDIR:-/tmp}/run-once.XXXXXX") || exit 2
  if (( record )); then tree_a=$(tree_id) || { rm -f "$tmp"; exit 2; }; porc_a=$(dirty_list); contract; fi
  local cpu_f="$tmp.times" cpu_a="0 0" cpu_b="0 0"
  if (( record )); then cpu_snap "$cpu_f"; cpu_a=$CPU_MS; fi # MUT:cpusnap
  t0=$(now_ms)
  # THE EXECUTION: the one place a gate runs, in the allowlisted environment and nowhere else.
  if (( quiet )); then /usr/bin/env -i ${CENV[@]+"${CENV[@]}"} "$@" </dev/null >"$tmp" 2>&1; rc=$?
  else /usr/bin/env -i ${CENV[@]+"${CENV[@]}"} "$@" </dev/null 2>&1 | tee "$tmp"; rc=${PIPESTATUS[0]}; fi
  t1=$(now_ms)
  if (( record )); then cpu_snap "$cpu_f"; cpu_b=$CPU_MS; rm -f "$cpu_f"; fi # MUT:cpusnap2
  if (( record )); then
    tree_b=$(tree_id) || tree_b="gone"
    if [[ "$tree_a" == "$tree_b" ]]; then tree="$tree_a"; else
      tree="${tree_a%%+*}+unstable"
      # NAME THE CAUSE: the status lines that differ before/after (capped at 20), to stderr and to a side file next to the results
      porc_b=$(dirty_list)
      changed=$(diff <(printf '%s\n' "$porc_a") <(printf '%s\n' "$porc_b") | sed -n 's/^[<>] //p' | awk 'NF && !s[$0]++' | head -n 20 | tr '\n' ',' | sed 's/,$//; s/,/, /g')
      [[ -n "$changed" ]] || changed="(content of already-dirty paths changed)"
      printf 'run-once: %s +unstable, dirtied: %s\n' "$id" "$changed" >&2
      case "$RESULTS" in */*) mkdir -p "${RESULTS%/*}" || exit 2 ;; esac
      printf '%s\t%s\n' "$id" "$changed" >>"$RESULTS.unstable"
    fi
    (( want_count )) && { cnt=$(count_of <"$tmp") || cnt=""; }
    ev=$(clean_field "$(summary_of "$rc" <"$tmp")")
    osha=$(sha256 <"$tmp")
    case "$RESULTS" in */*) mkdir -p "${RESULTS%/*}" || exit 2 ;; esac
    now=$(date -u '+%Y-%m-%dT%H:%M:%SZ %s')  # one process for the two time columns
    printf 'v3\t%s\t%s\t%d\t%d\t%s\t%s\t%d\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$id" "$cmd" "$rc" "$((t1 - t0))" "$osha" "${now% *}" "${now#* }" "$tree" "$RUN_ID" "$cnt" "$ev" "$ENV_SIG" "$RUNNER_SHA" >>"$RESULTS"
    # THE CPU SIDECAR (v1, 9 columns, beside the results file; joins to the v3 line on id+run+epoch). A separate file: the v3 line is
    # exactly 14 columns for seven strict readers. A failed write here never changes a verdict.
    local cu cs nproc_n
    cu=$(( ${cpu_b% *} - ${cpu_a% *} )); cs=$(( ${cpu_b#* } - ${cpu_a#* } ))
    nproc_n=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 0)
    case "$RESULTS" in */*) cpu_out="${RESULTS%/*}/cpu.tsv" ;; *) cpu_out=cpu.tsv ;; esac # MUT:cpufile
    printf 'v1\t%s\t%s\t%s\t%d\t%d\t%d\t%s\t%s\n' "$id" "$RUN_ID" "${now#* }" "$((t1 - t0))" "$cu" "$cs" "$nproc_n" "${SELFTEST_JOBS:-}" >>"$cpu_out" 2>/dev/null || true
  fi
  # A quiet counted PASS says its count on stdout, ONE line, so a caller that caches the run (scripts/gate-run-cached.sh)
  # stores the count with the verdict and a later HIT can hand it to the trend gate without executing the suite.
  if (( quiet && want_count && rc == 0 )); then
    [[ -n "$cnt" ]] || { cnt=$(count_of <"$tmp") || cnt=""; }
    [[ -z "$cnt" ]] || printf 'gate-count: %s\n' "$cnt"
    # the run's MUTATION-RED line count (scripts/mutred-record.sh, the ONE counter), beside the case count: the gate cache stores it, evidence-record.sh writes the record
    if [[ -r "$(dirname "${BASH_SOURCE[0]}")/mutred-record.sh" ]]; then . "$(dirname "${BASH_SOURCE[0]}")/mutred-record.sh"; printf 'gate-mutred: %s\n' "$(mutred_count "$tmp")"; fi
  fi
  if (( quiet && rc != 0 )); then
    # every FAIL line first (a long suite's failing case is rarely in the last 20 lines), then the tail
    # pattern: a failing case at column 0 or indented, "FAIL " or "FAIL:" (the same text is in the Makefile
    # `invariants` recipe; run-once-fail-lines-selftest.sh asserts the two are identical)
    awk '/^[ \t]*FAIL[ :]/ { n++; if (n <= 50) print } END { if (n > 50) printf "... %d more FAIL line(s) omitted\n", n - 50 }' "$tmp" || true
    tail -n 20 "$tmp"
  fi
  rm -f "$tmp"
  exit "$rc"
}

# sourced (by evidence-record.sh): the functions above are the whole point, nothing runs
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then return 0; fi

case "${1:-}" in
  canon)   shift; canon "$@" ;;
  tree-id) tree_id ;;
  count)   count_of ;;
  summary) summary_of "${2:-0}" ;;
  resolve) [[ $# -eq 3 ]] || { echo "run-once: resolve <id> <cmd>" >&2; exit 2; }; resolve "$2" "$3" ;;
  resolve-set) resolve_set ;;
  counts)  counts ;;
  report-unstable) shift; report_unstable "$@" ;;
  -h|--help) sed -n '2,/^# ---- end of header/p' "${BASH_SOURCE[0]}" | sed '$d' ;;
  *)       run_mode "$@" ;;
esac
