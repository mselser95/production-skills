#!/usr/bin/env bash
# monorepo-root-ci-selftest.sh -- the ROOT WORKFLOW of the monorepo-root module (.github/workflows/monorepo-ci.yml)
# and its discovery script (scripts/monorepo-ci-matrix.py). Hermetic, no network, no Docker, no GitHub: the workflow's
# own shell steps are extracted from the YAML and run against synthetic inputs, the discovery script against trees
# built with the real assembler, and every guarded thing has a mutant with a GREEN control (the same check on an
# unmutated copy placed the same way). Cases: actionlint (SKIP when absent; FAIL when present without shellcheck; CI has both), static rules of the YAML
# (permissions, triggers, pinned uses, no ${{ }} in run:, aggregate shape), discovery on assembled trees and on
# broken inventories and checker-decided targets (catch-all, unreadable Makefile, optional targets), the aggregate script
# on synthetic results and its env wiring, the unit-path step, the per-language branch table, failing make/pnpm (no `|| true`),
# the extra Go gates, ts install flags, no continue-on-error / path filter, persist-credentials, fail-fast, and PARITY: each
# language's root leg against the unit's own single-repo workflow (parsed YAML), with a pinned exception list.
# Needs python3 with PyYAML (PYTHON=<interpreter> to choose one). MOD_SRC=<dir> tests another copy of the module.
# Final line: `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mods="$here/prod-new/modules"
modsrc="${MOD_SRC:-$mods/monorepo-root}"
asm="$here/scripts/assemble.py"

py=""
for c in "${PYTHON:-}" python3 python3.14 python3.13 python3.12; do
  [[ -n "$c" ]] && command -v "$c" >/dev/null 2>&1 && "$c" -c 'import yaml' 2>/dev/null && { py="$c"; break; }
done
[[ -n "$py" ]] || { echo "FAIL: no python3 with PyYAML found; set PYTHON=" >&2; exit 2; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/monorepo-root-ci.XXXXXX")" || exit 2
cleanup() { local p; for p in "${JP[@]:-}"; do [[ -z "$p" ]] || kill "$p" 2>/dev/null; done   # a run cut short leaves no job behind
  chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0

# ---- the job pool. Independent cases (every `is`, every mutant) run concurrently, each in its own subshell with its OWN scratch
# directory; the parent replays their output IN CALL ORDER (so the output is deterministic and identical to the serial run) and
# adds each job's tally to its own. A job writes its tally (<n>.res) as its LAST act: a job that dies without printing, or
# `exit`s, has no .res and is reported as a FAIL, never as a silent pass. SELFTEST_JOBS=<n> sets the width (default: nproc, at
# most 4; 1 = serial). The token FIFO needs no `wait -n`, so bash 3.2 works.
# SELFTEST_ONLY=<regex> runs only the pooled cases (is, mutants) whose call text (name and arguments) matches it, for a quick check of one
# registration; the inline cases still run and the count line is smaller. SELFTEST_TIMING=1 prints the wall time, the summed job time and
# the five slowest jobs to stderr at the end (needs bash 5 for EPOCHREALTIME).
# A job's scratch dir is a copy of the parent's top-level scratch entries made when the job starts: directories are SYMLINKED (the
# fixtures: real, mixed, zero, pn-source ... are only read; every scratch helper does rm -rf then re-creates, which replaces the
# link), files are copied. `tmp`, TMPDIR and HOME point at it inside the job, so fixed names such as $tmp/out never collide.
# On a bash without BASHPID (3.2) the control takeover does not fire: a dead control owner ends in the 300 s "did not finish" message, loud and not silent.
# The control lock is a noclobber redirect because `mkdir` from uutils coreutils (the Ubuntu 26.04 CI image) can report success to several racing callers.
JD="$tmp/jobs"; mkdir -p "$JD/ctl"; CTL_WHY=""
FARM="$JD/farm"; FSTAMP="$JD/farm.stamp"; CTLD="$JD/ctl"
[[ -z "${SELFTEST_TIMING:-}" || -n "${EPOCHREALTIME:-}" ]] || { echo "selftest: SELFTEST_TIMING needs bash 5 (EPOCHREALTIME)" >&2; exit 2; }
# PARTS. The suite ran 105 s of CI median on one shard, over the 55 s a suite may take, and its work is already a saturated pool (400 jobs, nothing waits),
# so it is two suites: this file is part a, monorepo-root-ci-b-selftest.sh runs it as part b. Pooled call number DN (1, 2, ... in source order) belongs to
# part a when odd and to part b when even, so each call has exactly one owner by construction and neighbours (which cost alike) alternate. SELFTEST_PART=a|b|all
# (default a; `all` = the whole suite, for a local complete run); SELFTEST_ONLY set means all. The inline cases (about ten, cheap) run in every part.
# A part that ran a number of jobs other than its share of the calls fails (a rule edited so that a call has two owners or none); SELFTEST_DRY=1
# numbers and assigns the calls without running them (the check on a mutated copy of this file).
PART="${SELFTEST_PART:-a}"; [[ -z "${SELFTEST_ONLY:-}" ]] || PART=all
case "$PART" in a|b|all) ;; *) echo "monorepo-root-ci-selftest: SELFTEST_PART must be a, b or all" >&2; exit 2;; esac
INJOB=0; JN=0; DN=0; OWNL=""; QK=(T); QV=(""); QP=1; JP=(); JDESC=(); JMS=(); T0="${EPOCHREALTIME:-0}"
width="${SELFTEST_JOBS:-}"
if [[ ! "$width" =~ ^[1-9][0-9]*$ ]]; then
  width="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
  [[ "$width" =~ ^[1-9][0-9]*$ ]] || width=2; [[ $width -le 4 ]] || width=4
fi
fifo="$JD/tok"; mkfifo "$fifo" && exec 3<>"$fifo" || { echo "FAIL harness: the job-pool fifo could not be made" >&2; exit 2; }
rm -f "$fifo"; for ((tokn = 0; tokn < width; tokn++)); do printf x >&3; done
# emit <text>: one output line of a case; queued (printed in call order) in the parent, written straight to the job's file in a job
emit() { if [[ $INJOB == 1 ]]; then printf '%s\n' "$1"; else QK+=(T); QV+=("$1"); drain 0; fi; }
# drain <block>: print the queue's finished prefix; block=1 waits for every job (and reports one that left no result)
drain() { local block="$1" k v a b c ms
  while [[ $QP -lt ${#QK[@]} ]]; do
    k="${QK[QP]}"; v="${QV[QP]}"
    if [[ $k == T ]]; then printf '%s\n' "$v"
    else
      if [[ ! -e "$JD/$v.res" ]]; then
        [[ "$block" == 1 ]] || return 0
        [[ -z "${JP[v]:-}" ]] || wait "${JP[v]}" 2>/dev/null
      fi
      if [[ -e "$JD/$v.res" ]] && read -r a b c ms <"$JD/$v.res" && [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ && "$c" =~ ^[0-9]+$ ]]; then
        cat "$JD/$v.out"; ok=$((ok + a)); bad=$((bad + b)); skipped=$((skipped + c)); JMS[v]="${ms:-0}"
      else
        cat "$JD/$v.out" 2>/dev/null
        bad=$((bad + 1)); echo "FAIL harness: the job for '${JDESC[v]}' ended without a result (crashed or exited)"
      fi
      unset "JP[$v]"   # a finished job's pid must never be probed again: the OS may reuse it for an unrelated process
    fi
    QP=$((QP + 1))
  done; }
farm_refresh() { [[ -e "$FSTAMP" && "$FSTAMP" -nt "$tmp" ]] && return 0
  rm -rf "$FARM"; mkdir -p "$FARM"
  find "$tmp" -mindepth 1 -maxdepth 1 -type d ! -name jobs -exec sh -c 'd=$1; shift; ln -s "$@" "$d"' _ "$FARM" {} +
  find "$tmp" -mindepth 1 -maxdepth 1 ! -type d ! -name jobs -exec sh -c 'd=$1; shift; cp -pP "$@" "$d"' _ "$FARM" {} +
  : >"$FSTAMP"; }
job_body() { local n="$1"; shift; local jt="$JD/j$n"
  local t0="${EPOCHREALTIME:-0}"
  [[ -L "$jt/home" ]] && rm -f "$jt/home"   # the farm links the parent's home: a job gets its OWN
  INJOB=1; ok=0; bad=0; skipped=0; tmp="$jt"; export TMPDIR="$jt" HOME="$jt/home"; mkdir -p "$HOME"
  "$@"
  chmod -R u+rwx "$jt" 2>/dev/null; rm -rf "$jt"
  local t1="${EPOCHREALTIME:-0}"
  printf '%s %s %s %s\n' "$ok" "$bad" "$skipped" "$(( (${t1/./} - ${t0/./}) / 1000 ))" >"$JD/$n.tmp" && mv "$JD/$n.tmp" "$JD/$n.res"; }
# take_token: one pool token. A job killed with SIGKILL cannot return its token: when the read times out and no job process is alive
# any more, the token is lost for good; say so (a FAIL) and put a new one in, so the suite goes on and ends red instead of hanging.
take_token() { local v
  until read -r -n 1 -t 5 -u 3 _; do
    for v in "${!JP[@]}"; do kill -0 "${JP[v]}" 2>/dev/null && continue 2; unset "JP[$v]"; done
    bad=$((bad + 1)); emit "FAIL harness: the pool lost a token (a job was killed without returning it)"; printf x >&3
  done; }
# dispatch <function> <args...>: in a job, call it; in the parent, start it as a pooled job (blocks while the pool is full)
dispatch() { if [[ $INJOB == 1 ]]; then "$@"; return; fi
  DN=$((DN + 1))   # every pooled call is numbered, owned or not: the part that owns it is a function of its number alone
  case "$PART" in all) ;; a) (( DN % 2 == 1 )) || return 0;; b) (( DN % 2 == 0 )) || return 0;; esac
  OWNL+="$DN "
  [[ -z "${SELFTEST_ONLY:-}" || "$*" =~ $SELFTEST_ONLY ]] || return 0
  [[ -z "${SELFTEST_DRY:-}" ]] || { JN=$((JN + 1)); return 0; }
  local n=$JN; JN=$((n + 1)); QK+=(J); QV+=("$n"); JDESC[n]="${2:-$1}"
  drain 0
  take_token
  farm_refresh; cp -a "$FARM" "$JD/j$n" || { echo "FAIL harness: the job scratch dir could not be made" >&2; exit 2; }
  ( trap 'printf x >&3' EXIT; job_body "$n" "$@" >"$JD/$n.out" 2>&1 ) &   # the EXIT trap returns the token on exit, failure and SIGTERM
  JP[n]=$!; }
# lock_take FILE: an atomic first-one-wins (a noclobber redirect opens with O_EXCL; no external tool, no mkdir)
lock_take() { ( set -C; : >"$1" ) 2>/dev/null; }
# ctl <check> <module-copy> [args]: the control. The same check on the unmutated copy must be GREEN; it is asked ONCE per distinct
# (check, args) across all jobs (the first job to ask runs it, the others wait for its verdict in $CTLD), which keeps the suite cheap
ctl() { local k="$1|${*:3}|" h d i me="${BASHPID:-$$}" op; CTL_WHY=""
  h="$(printf '%s' "$k" | cksum)"; h="${h// /-}"; d="$CTLD/$h"
  mkdir -p "$d"
  if lock_take "$d/lock"; then echo "$me" >"$d/pid.$me" && mv "$d/pid.$me" "$d/pid"; ctl_run "$d" "$@"; return; fi
  # a waiter holds no pool token while it waits (the owner of this control is already running; a waiter that kept its token idled a core): it
  # puts the token back here and takes one again before it returns or takes the control over
  local rel=0; [[ $INJOB == 1 ]] && { rel=1; printf x >&3; }
  for ((i = 0; i < 3000; i++)); do
    [[ -e "$d/ok" ]] && { ctl_retake $rel; return 0; }; [[ -e "$d/bad" ]] && { ctl_retake $rel; return 1; }
    op="$(cat "$d/pid" 2>/dev/null)"
    # the job running the control is gone without a verdict: one waiter takes the control over (the claim file is per dead pid) A verdict that landed between the pid read and the claim wins (re-checked after the claim).
    if [[ -n "$op" ]] && ! kill -0 "$op" 2>/dev/null && lock_take "$d/claim-$op"; then ctl_retake $rel; [[ -e "$d/ok" ]] && return 0; [[ -e "$d/bad" ]] && return 1; echo "$me" >"$d/pid.$me" && mv "$d/pid.$me" "$d/pid"; ctl_run "$d" "$@"; return; fi
    sleep 0.1
  done
  ctl_retake $rel; CTL_WHY="control for $1 did not finish within 300 s (its job is slow or hung)"; return 1; }
ctl_retake() { [[ "$1" == 1 ]] && read -r -n 1 -u 3 _; return 0; }
ctl_run() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then : >"$d/ok"; return 0; fi; : >"$d/bad"; return 1; }
pass() { ok=$((ok + 1)); emit "ok   $1"; }
fail() { bad=$((bad + 1)); emit "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); emit "SKIP $1 -- $2"; }
# the pooled case functions: each name is the call, its body is `_<name>` below
is() { dispatch _is "$@"; }
mut() { dispatch _mut "$@"; }
mutn() { dispatch _mutn "$@"; }
pmut() { dispatch _pmut "$@"; }
amut() { dispatch _amut "$@"; }
nw_mutant_unit() { dispatch _nw_mutant_unit "$@"; }
pgreen() { dispatch _pgreen; }
# _is <name> <rc> <command...>: the command exits <rc>
_is() { local name="$1" want="$2" rc; shift 2; "$@" >"$tmp/out" 2>&1; rc=$?
  local b0=$bad; trap 'if (( bad == b0 )); then case "$name $*" in mutant*|*" vrcf_mutated"*) emit "MUTATION-RED: $name" ;; esac; fi; trap - RETURN' RETURN
  if [[ $rc -eq $want ]]; then pass "$name"; else fail "$name" "exit $rc, want $want: $(head -c 240 "$tmp/out")"; fi; }

WF=".github/workflows/monorepo-ci.yml"
DISC="scripts/monorepo-ci-matrix.py"
A() { "$py" -I -B "$asm" --modules-dir "$mods" "$@"; }

# ---- helpers over one module directory ($1)
# step_run <module> <job> <name-substring>: the run: text of that step
_step_run() { "$py" -I -B - "$1/$WF" "$2" "$3" <<'E'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["jobs"][sys.argv[2]]["steps"]:
    if sys.argv[3] in s.get("name", "") and "run" in s:
        print(s["run"], end=""); sys.exit(0)
sys.exit(1)
E
}
# step_env <module> <job> <name-substring>: the variable names the step may read: its own env:, its job's, the workflow's
_step_env() { "$py" -I -B - "$1/$WF" "$2" "$3" <<'E'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1])); job = d["jobs"][sys.argv[2]]
for s in job["steps"]:
    if sys.argv[3] in s.get("name", "") and "run" in s:
        print(" ".join(sorted(set(d.get("env") or {}) | set(job.get("env") or {}) | set(s.get("env") or {})))); sys.exit(0)
sys.exit(1)
E
}
# step_run / step_env parse a 40 KB workflow with PyYAML (about 0.1 s of CPU each) and are asked hundreds of times, nearly always of a file already seen.
# The answer is a pure function of (the file's bytes, job, name), so it is computed once per distinct input across all jobs and replayed from $SCD
# (the rc file is written last and is the commit mark; a racing job writes the same bytes). A changed workflow (every mutant) is a different key.
SCD="$JD/sc"; mkdir -p "$SCD"
step_cached() { local fn="$1" h d rc to tr; shift
  h="$({ cat "$1/$WF"; printf '\0%s\0%s\0%s' "$fn" "$2" "$3"; } | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-40)"; d="$SCD/$h"
  if [[ ! -e "$d.rc" ]]; then
    # a private temp name per call: `$$` is the PARENT's pid in every pooled subshell, so two jobs racing on one key shared one file, truncated
    # each other's answer and the loser's `mv` failed or committed an empty .out (the run step then ran an empty script: exit 1, no output)
    to="$(mktemp "$d.out.XXXXXX")" && tr="$(mktemp "$d.rc.XXXXXX")" || return 99
    "$fn" "$@" >"$to" 2>/dev/null; rc=$?
    mv "$to" "$d.out"; printf '%s' "$rc" >"$tr" && mv "$tr" "$d.rc"
  fi
  cat "$d.out"; return "$(cat "$d.rc")"; }
# yc.load(text): yaml.safe_load, cached on disk by the text's hash and shared by every job ($YC): the parse is pure Python (no libyaml in the CI image) and the same
# workflow text is parsed by hundreds of helper snippets. Only a successful parse is stored; a text that does not parse raises as before.
YC="$JD/yc"; mkdir -p "$YC"; export YC
cat >"$YC/yc.py" <<'E'
import hashlib, os, pickle, yaml
def load(text):
    ck = os.path.join(os.path.dirname(os.path.abspath(__file__)), "c-" + hashlib.sha256(text.encode()).hexdigest()[:32])
    if os.path.exists(ck):
        with open(ck, "rb") as fh:
            return pickle.load(fh)
    v = yaml.safe_load(text)
    with open(ck + ".%d" % os.getpid(), "wb") as fh:
        pickle.dump(v, fh)
    os.rename(ck + ".%d" % os.getpid(), ck)
    return v
E
step_run() { step_cached _step_run "$@"; }
step_env() { step_cached _step_env "$@"; }
# scoped <declared names> [VAR=val ...] -- cmd...: run cmd the way GitHub runs a step: an EMPTY environment (plus HOME, CI=true, PATH
# and the harness's own FK_* when given) and only those of the given assignments the step declares. An undeclared variable is not set.
bashbin="$(command -v bash)"
scoped() { local dec=" $1 " kv; shift; local -a ev=()
  while [[ "$1" != -- ]]; do kv="$1"; shift
    case "${kv%%=*}" in PATH|FK_*) ev+=("$kv");; *) [[ "$dec" == *" ${kv%%=*} "* ]] && ev+=("$kv");; esac
  done
  shift; [[ "$1" == bash ]] && shift && set -- "$bashbin" "$@"
  env -i HOME="$HOME" CI=true "${ev[@]+"${ev[@]}"}" "$@"; }
# ---- the SC2015 recogniser (a fallback: shellcheck itself is authoritative where it reports the rule)
# `A && B || C` is not if-then-else: C also runs when B fails. MEASURED over A, B in {command, [ ] test} and C in {command, { c; d; },
# { echo x; exit 1; }, true, :, echo x, exit 1}: shellcheck 0.9.0 (the CI runner's) reports SC2015 for every shape except C = echo or exit;
# version 0.11.0 still reports it, but only when B is a command (not a [ ] test) and C is not true, :, echo or exit. So 0.11 reports
# a subset of what 0.9.0 reports, and a developer machine on 0.11 passes shapes CI refuses (the old guard line, [ ] && [ ] || { echo; exit 1; }).
# This recogniser flags exactly the 0.9.0 set (the union of both versions), as the fallback on a machine with the newer shellcheck.
# COVERS: the pattern at one command-list level, also split over lines after `&&`/`||`/`|`/a backslash, inside `$( )`, `( )`,
# `{ ; }` groups, double quotes, after then/do/else, and in a case arm; a `&&` chain longer than two operands.
# DOES NOT FLAG (neither shellcheck version does, measured): `A && B || C` when C starts with echo, printf, exit or return;
# the pattern in the CONDITION of if/elif/while/until, `a && b; c || d`, `[[ a && b ]] || c`,
# and anything inside quotes or comments. DOES NOT SEE: a pattern built by eval.
# Backticks hold a COMMAND, so the pattern inside them is flagged rightly (measured: shellcheck 0.9.0 and 0.11.0 both report SC2015 there).
# KNOWN FALSE ALARM (flagged although it is data; pinned in FALSE_ALARM below): the body of a here-document is read as commands.
# A workflow step that carries the pattern in a here-document body is flagged: rewrite it.
# It is not a shell parser: `${ ; }` is not entered; shellcheck remains the judge of everything else.
cat >"$tmp/sc2015.py" <<'E'
import re

def _match(s, i, open_c, close_c):
    """index of the bracket closing the one opened just before i (quotes and escapes skipped); len(s) when unbalanced"""
    depth, n = 1, len(s)
    while i < n:
        c = s[i]
        if c == "\\":
            i += 2
            continue
        if c == "'":
            j = s.find("'", i + 1)
            i = n if j < 0 else j + 1
            continue
        if c == '"':
            i = _dq(s, i + 1, [])
            continue
        if c == open_c:
            depth += 1
        elif c == close_c:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return n

def _dq(s, i, subs):
    """index just past the double-quoted string whose body starts at i; $( ) bodies go to subs"""
    n = len(s)
    while i < n:
        c = s[i]
        if c == "\\":
            i += 2
        elif s.startswith("$(", i) and not s.startswith("$((", i):
            j = _match(s, i + 2, "(", ")")
            subs.append(s[i + 2:j])
            i = j + 1
        elif c == '"':
            return i + 1
        else:
            i += 1
    return n

def _flat(s, subs):
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        prev = s[i - 1] if i else "\n"
        if c == "\\" and i + 1 < n:
            out.append(" " if s[i + 1] == "\n" else "x")
            i += 2
        elif c == "'":
            j = s.find("'", i + 1)
            out.append("''")
            i = n if j < 0 else j + 1
        elif c == '"':
            i = _dq(s, i + 1, subs)
            out.append("''")
        elif c == "#" and prev in " \t\n;&|(":
            while i < n and s[i] != "\n":
                i += 1
        elif s.startswith("$((", i):
            j = _match(s, i + 3, "(", ")")
            out.append("X")
            i = j + 2
        elif s.startswith("$(", i):
            j = _match(s, i + 2, "(", ")")
            subs.append(s[i + 2:j])
            out.append("X")
            i = j + 1
        elif s.startswith("${", i):
            j = s.find("}", i)
            out.append("X")
            i = n if j < 0 else j + 1
        elif c == "[" and s.startswith("[[", i) and prev in " \t\n;&|(!":
            j = s.find("]]", i)
            out.append("X")
            i = n if j < 0 else j + 2
        elif c == "(":
            j = _match(s, i + 1, "(", ")")
            subs.append(s[i + 1:j])
            out.append("X")
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)

def sc2015(text, _depth=0):
    """the lines (stripped, <= 80 chars) in which `A && B || C` stands in a command list"""
    subs, hits = [], []
    flat = _flat(text, subs)
    while True:                      # { ...; } groups are one operand; their bodies are lists of their own
        m = re.search(r"(?:(?<=\s)|^)\{\s([^{}]*)\}", flat)
        if not m:
            break
        subs.append(m.group(1))
        flat = flat[:m.start()] + "X" + flat[m.end():]
    flat = re.sub(r"(&&|\|\||\|)[ \t]*\n\s*", r"\1 ", flat)
    for seg in re.split(r"[;\n]", flat):
        seg = seg.strip()
        while True:
            m = re.match(r"(then|do|else|!)\s+", seg)
            if not m:
                break
            seg = seg[m.end():]
        seg = re.sub(r"^[^\s]*\)\s+", "", seg)          # a case arm's pattern
        if re.match(r"(if|elif|while|until)\b", seg):
            continue
        parts = [x.strip() for x in re.split(r"(&&|\|\|)", seg)]
        if "&&" in parts and "||" in parts[parts.index("&&"):]:
            c = parts[parts.index("||", parts.index("&&")) + 1:]
            if c and not re.match(r"(echo|printf|exit|return)\b", c[0]):      # shellcheck 0.9 does not report these as C
                hits.append(seg[:80])
    if _depth < 8:
        for sub in subs:
            hits += sc2015(sub, _depth + 1)
    return hits
E
# sc2015_shapes: every shape the recogniser claims to flag is flagged, every shape it must not flag is not (ONE python process)
sc2015_shapes() { "$py" -I -B - "$tmp/sc2015.py" <<'E'
import sys
ns = {}
exec(compile(open(sys.argv[1]).read(), sys.argv[1], "exec"), ns)
RED = [r"a && b || c", r'[ "$x" = y ] && echo ok || ls', "a && b || true", 'a && b || { echo x; exit 1; }', "a &&\n  b || c", "a && b ||\n  c", "a && \\\n  b || c",
       'x="$( a && b || c )"', "x=$(a && b || c)", 'x="$(a &&\n b || c)"', "( a && b || c )", "{ a && b || c; }",
       "a && { b; } || c", "if x; then a && b || c; fi", "for i in 1; do a && b || c; done",
       "case $x in\n  y) a && b || c;;\nesac", "a && b && c || d", "echo go; a && b || c", "a && b | c || d", "x=`a && b || c`"]
GREEN = ["a && b || echo c", "a && b || exit 1", "a && b || return 1", 'a && b || printf c >&2', '[ "$x" = y ] && echo ok || echo no', "a && b; c || d", "a && b\nc || d", "[[ a && b ]] || c", "[[ a && b ]] || [[ c && d ]] || e", "if a && b || c; then x; fi",
         "while a && b || c; do x; done", "a || b && c", "a && b", "a || b || c", 'echo "a && b || c"', "echo 'a && b || c'",
         "a # b && c || d", 'if ! { [ "$a" = true ] && [ "$b" -gt 0 ]; }; then exit 1; fi', 'x="${y:-a && b || c}"']
# known false alarm, pinned to the CURRENT behaviour (flagged although data): a here-document body is read as commands
FALSE_ALARM = ["cat <<X\na && b || c\nX"]
bad = [("not flagged", t) for t in RED if not ns["sc2015"](t)] + [("wrongly flagged", t) for t in GREEN if ns["sc2015"](t)] \
    + [("known false alarm no longer flagged (update the header)", t) for t in FALSE_ALARM if not ns["sc2015"](t)]
for k, t in bad:
    print("%s: %r" % (k, t))
print("%d red shapes, %d green shapes, %d known false alarms" % (len(RED), len(GREEN), len(FALSE_ALARM)))
sys.exit(1 if bad else 0)
E
}
# static <module>: the rules of the YAML itself; one finding per line, exit 1 when any
static() { "$py" -I -B - "$1/$WF" "$tmp/sc2015.py" <<'E'
import os, re, sys, yaml
sys.path.insert(0, os.environ["YC"]); import yc
text = open(sys.argv[1]).read()
d = yc.load(text)
bad = []
trig = d.get(True, d.get("on"))
if "pull_request_target" in (trig if isinstance(trig, (dict, list)) else [trig]):
    bad.append("pull_request_target trigger")
if d.get("permissions") != {"contents": "read"}:
    bad.append("top-level permissions is %r, want {contents: read}" % (d.get("permissions"),))
for j, job in d["jobs"].items():
    if "permissions" in job and job["permissions"] != ({"contents": "read", "actions": "read"} if j == "required" else {"contents": "read"}):
        bad.append("job %s widens permissions: %r (only `required` may add actions: read, to list this run's jobs)" % (j, job["permissions"]))
    for s in job.get("steps", []):
        u = s.get("uses")
        if u is not None and not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}", u):
            bad.append("job %s: uses %s is not pinned by a 40-hex commit SHA" % (j, u))
        if "${{" in s.get("run", ""):
            bad.append("job %s: ${{ }} inside run: (pass it through env:)" % j)
        if "secrets." in str(s):
            bad.append("job %s: a secret is referenced" % j)
for m in re.finditer(r"^\s*uses:\s*(\S+)(.*)$", text, re.M):
    if not re.search(r"#\s*v\d", m.group(2)):
        bad.append("uses %s has no version comment" % m.group(1))
if "github.ref" not in str(d.get("concurrency", {})):
    bad.append("concurrency is not per ref")
req = d["jobs"].get("required", {})
if req.get("permissions") != {"contents": "read", "actions": "read"}:
    bad.append("required: permissions are %r, want exactly {contents: read, actions: read} (the guard lists this run's jobs)" % (req.get("permissions"),))
for j, job in d["jobs"].items():
    if j != "required" and "actions" in (job.get("permissions") or {}):
        bad.append("job %s has an actions permission: only `required` may" % j)
if str(req.get("if", "")).strip() != "always()":
    bad.append("required job lacks if: always()")
others = set(d["jobs"]) - {"required"}
if set(req.get("needs") or []) != others:
    bad.append("required needs %r, want every other job %r" % (sorted(req.get("needs") or []), sorted(others)))
renv = {}
rrun = ""
RSTEPS = [("every job succeeded", {"DISCOVER_RESULT": "${{ needs.discover.result }}", "ROOT_RESULT": "${{ needs.root.result }}",
                                   "AUDIT_RESULT": "${{ needs.audit.result }}", "UNITS_RESULT": "${{ needs.units.result }}", "E2E_RESULT": "${{ needs.e2e.result }}",
                                   "HAS_E2E": "${{ needs.discover.outputs.has_e2e }}"}),
          ("e2e legs that succeeded equal the legs discovery emitted",
           {"HAS_E2E": "${{ needs.discover.outputs.has_e2e }}", "E2E_LEGS": "${{ needs.discover.outputs.e2e_legs }}",
            "E2E_MATRIX": "${{ needs.discover.outputs.e2e }}", "GH_TOKEN": "${{ github.token }}", "REPO": "${{ github.repository }}", "RUN_ID": "${{ github.run_id }}",
            "RUN_ATTEMPT": "${{ github.run_attempt }}"})]
rst = req.get("steps", [])
if [(x.get("name"), x.get("env") or {}) for x in rst] != RSTEPS:
    bad.append("required: its steps and their env are %r, want exactly %r" % ([(x.get("name"), x.get("env")) for x in rst], RSTEPS))
for s in rst:
    renv.update(s.get("env") or {})
    rrun += s.get("run", "")
for j in sorted(others):
    var = j.upper() + "_RESULT"
    if renv.get(var) != "${{ needs.%s.result }}" % j:
        bad.append("required: env %s is %r, want needs.%s.result" % (var, renv.get(var), j))
    if '"$%s" = success' % var not in rrun:
        bad.append("required: its script does not test \"$%s\" = success" % var)
for var, val in renv.items():
    if var == "HAS_E2E":
        if val != "${{ needs.discover.outputs.has_e2e }}":
            bad.append("required: env HAS_E2E is %r, want needs.discover.outputs.has_e2e" % (val,))
    elif var in ("E2E_LEGS", "E2E_MATRIX", "GH_TOKEN", "REPO", "RUN_ID", "RUN_ATTEMPT"):
        pass  # pinned value by value in RSTEPS above
    elif var not in {j.upper() + "_RESULT" for j in others}:
        bad.append("required: unexpected env %s: %r" % (var, val))
if "HAS_E2E" not in renv:
    bad.append("required: env HAS_E2E is missing (the e2e skip is judged against it)")
units = d["jobs"]["units"]
if units.get("needs") != "discover":
    bad.append("units does not need exactly discover")
if units.get("strategy", {}).get("matrix") != "${{ fromJSON(needs.discover.outputs.matrix) }}":
    bad.append("units matrix is not exactly the discovery output (a hard-coded matrix?)")
if units.get("strategy", {}).get("fail-fast") is not False:
    bad.append("units strategy lacks fail-fast: false (one red unit would cancel the other legs' evidence)")
disc = d["jobs"]["discover"]
if disc.get("outputs") != {"matrix": "${{ steps.matrix.outputs.matrix }}", "e2e": "${{ steps.matrix.outputs.e2e }}",
                           "has_e2e": "${{ steps.matrix.outputs.has_e2e }}", "e2e_legs": "${{ steps.matrix.outputs.e2e_legs }}"}:
    bad.append("discover outputs are not exactly matrix, e2e, has_e2e, e2e_legs <- steps.matrix.outputs.*: %r" % (disc.get("outputs"),))
e2ej = d["jobs"].get("e2e")
if e2ej is None:
    bad.append("job e2e is missing")
else:
    if e2ej.get("needs") != "discover":
        bad.append("e2e does not need exactly discover")
    if e2ej.get("strategy", {}).get("matrix") != "${{ fromJSON(needs.discover.outputs.e2e) }}":
        bad.append("e2e matrix is not exactly the discovery e2e output")
    if e2ej.get("strategy", {}).get("fail-fast") is not False:
        bad.append("e2e strategy lacks fail-fast: false")
    if e2ej.get("name") != "e2e ${{ matrix.label }}":
        bad.append("e2e name is %r, want exactly 'e2e ${{ matrix.label }}' (the guard in `required` counts legs by the `e2e ` prefix; label is the id or id/shard)" % (e2ej.get("name"),))
    if e2ej.get("timeout-minutes") != 15:
        bad.append("e2e timeout-minutes is %r, want 15" % (e2ej.get("timeout-minutes"),))
    if "container" not in e2ej:
        bad.append("e2e has no container (the tier runs in the unit's pinned image)")
    if e2ej.get("if") != "needs.discover.outputs.has_e2e == 'true'":
        bad.append("e2e has no `if: needs.discover.outputs.has_e2e == 'true'` (an empty matrix is an error: the job must be skipped)")
# the e2e job carries no environment of its own beyond the unit's path, prepare flag and shard (the root never sets a browser variable,
# a registry credential or a token for it): no workflow- or job-level env, and each step's env keys are within these three
if d.get("env") or (e2ej or {}).get("env"):
    bad.append("e2e: a workflow- or job-level env: (the root adds nothing to the unit's environment)")
# the step LIST of job e2e is pinned: these names in this order (the checkout has none), each step's env EXACTLY this mapping (values
# included: a literal path would run one unit's tier in every leg), `uses` only on the checkout (one action, SHA-pinned), no write
# to GITHUB_ENV, and exactly one GITHUB_PATH append: the pinned prefix's bin
E2E_STEPS = [(None, {}), ("validate the unit path", {"UNIT_PATH": "${{ matrix.path }}"}),
             ("e2e pnpm (at the root packageManager version, under a prefix the non-root user can write)", {}),
             ("e2e install (frozen lockfile, no lifecycle script)", {}),
             ("run the browser tier (prepare when the unit declares it, then e2e)", {"UNIT_PATH": "${{ matrix.path }}", "PREPARE": "${{ matrix.prepare }}", "SHARD": "${{ matrix.shard }}"})]
if e2ej is not None:
    esteps = e2ej.get("steps") or []
    if [s.get("name") for s in esteps] != [n for n, _ in E2E_STEPS]:
        bad.append("e2e: the steps are %r, want exactly %r in this order" % ([s.get("name") for s in esteps], [n for n, _ in E2E_STEPS]))
    else:
        for s, (n, env) in zip(esteps, E2E_STEPS):
            if (s.get("env") or {}) != env:
                bad.append("e2e: step %r has env %r, want exactly %r" % (n, s.get("env"), env))
    for i, s in enumerate(esteps):
        if "uses" in s and (i != 0 or not re.fullmatch(r"actions/checkout@[0-9a-f]{40}", str(s["uses"]))):
            bad.append("e2e: step %r has `uses: %s` (only the first step, the SHA-pinned checkout, may)" % (s.get("name", i), s["uses"]))
    eruns = "\n".join(str(s.get("run", "")) for s in esteps)
    if "GITHUB_ENV" in eruns or "BASH_ENV" in eruns:
        bad.append("e2e: a step writes GITHUB_ENV or names BASH_ENV (the job adds nothing to the environment of later steps)")
    if eruns.count("GITHUB_PATH") != 1 or 'echo "$prefix/bin" >> "$GITHUB_PATH"' not in str(esteps[2].get("run", "") if len(esteps) > 2 else ""):
        bad.append("e2e: GITHUB_PATH must be written exactly once, by the pnpm step, as echo \"$prefix/bin\" >> \"$GITHUB_PATH\"")
# a container: block only as the pinned shape: the matrix image (data from discovery, never a literal) and exactly these options
for j, job in d["jobs"].items():
    if "container" in job:
        c = job["container"]
        if not isinstance(c, dict) or set(c) != {"image", "options"}:
            bad.append("job %s: container keys are %r, want exactly image and options" % (j, sorted(c) if isinstance(c, dict) else c))
        else:
            if c["image"] != "${{ matrix.image }}":
                bad.append("job %s: container image is %r, want exactly ${{ matrix.image }}" % (j, c["image"]))
            if c["options"] != "--user 1001 --ipc=host":
                bad.append("job %s: container options are %r, want exactly --user 1001 --ipc=host" % (j, c["options"]))
if [s.get("run") for s in disc["steps"] if s.get("id") == "matrix"] != ['python3 -I -B scripts/monorepo-ci-matrix.py . "$GITHUB_OUTPUT"']:
    bad.append("discover step matrix does not run the discovery script on the repository root")
rst = d["jobs"].get("root", {}).get("steps", [])
rsteps = [s.get("run") for s in rst if "run" in s]
CSRUN = "make changeset-check BASE='HEAD^1'"
cs = [s for s in rst if s.get("name", "").startswith("changesets (")]
if len(cs) != 1 or cs[0].get("if") != "github.event_name == 'pull_request'" or cs[0].get("run") != CSRUN or set(cs[0]) != {"name", "if", "run"}:
    bad.append("job root changesets step is not exactly: if pull_request, then `make changeset-check BASE='HEAD^1'` (the depth-2 merge-commit checkout, no fetch): %r" % (cs,))
rsteps = [r for r in rsteps if r != CSRUN]
if len(rsteps) != 3 or rsteps[0] != "make settings-check" or rsteps[2] != "make lock-verify" or "PyYAML==6.0.2" not in rsteps[1] or "$GITHUB_PATH" not in rsteps[1] or "--require-hashes" not in rsteps[1] or "d584d9ec91ad65861cc08d42e834324ef890a082e591037abe114850ff7bbc3e" not in rsteps[1]:
    bad.append("job root does not run `make settings-check`, a PyYAML==6.0.2 venv step, then `make lock-verify`: %r" % (rsteps,))
uy = [st for st in d["jobs"].get("units", {}).get("steps", []) if "PyYAML==6.0.2" in (st.get("run") or "")]
if len(uy) != 1 or uy[0].get("if") != "matrix.language == 'node'" or "--require-hashes" not in uy[0]["run"] or "d584d9ec91ad65861cc08d42e834324ef890a082e591037abe114850ff7bbc3e" not in uy[0]["run"]:
    bad.append("job units: needs ONE node-only, hash-pinned (--require-hashes) PyYAML step for lock-verify")
def walk(x, path):
    if isinstance(x, dict):
        for k, v in x.items():
            if k == "continue-on-error":
                bad.append("continue-on-error at %s" % path)
            walk(v, path + "/" + str(k))
    elif isinstance(x, list):
        for i, v in enumerate(x):
            walk(v, "%s[%d]" % (path, i))
walk(d, "")
for ev in ("pull_request", "push"):
    if not isinstance(trig, dict) or ev not in trig:
        bad.append("trigger %s is missing" % ev)
    elif isinstance(trig[ev], dict) and ({"paths", "paths-ignore"} & set(trig[ev])):
        bad.append("trigger %s has a path filter (a filter is how a unit gets skipped)" % ev)
# every job that has a checkout today (listed explicitly: a NEW job is not constrained by this rule): step 0 IS the checkout (exact
# case, SHA-pinned, no run), its `with` is EXACTLY persist-credentials: false (`units` also fetches full history: its run step
# resolves a base commit), and no other step of the job uses anything that looks like a checkout (second, case variant, sub-path)
for j in ("discover", "root", "audit", "units", "e2e"):
    jsteps = (d["jobs"].get(j) or {}).get("steps") or []
    if not jsteps:
        bad.append("job %s: no steps (its first step must be the checkout)" % j)
        continue
    s0 = jsteps[0]
    if not re.fullmatch(r"actions/checkout@[0-9a-f]{40}", str(s0.get("uses", ""))) or "run" in s0:
        bad.append("job %s: step 0 is not the SHA-pinned actions/checkout (uses %r, run %r)" % (j, s0.get("uses"), s0.get("run")))
    want_with = {"persist-credentials": False, **({"fetch-depth": 0} if j == "units" else {"fetch-depth": 2} if j == "root" else {})}
    if (s0.get("with") or {}) != want_with:
        bad.append("job %s: checkout `with` is %r, want exactly %r" % (j, s0.get("with"), want_with))
    for i, s in enumerate(jsteps[1:], 1):
        if str(s.get("uses", "")).lower().startswith("actions/checkout"):
            bad.append("job %s: step %d has `uses: %s` (the checkout is step 0 only)" % (j, i, s["uses"]))
for j, job in d["jobs"].items():
    for s in job.get("steps", []):
        if "pnpm install" in s.get("run", ""):
            for ln in s["run"].splitlines():
                if "pnpm install" in ln and not ("--frozen-lockfile" in ln.split() and "--ignore-scripts" in ln.split()):
                    bad.append("job %s: `%s` lacks --frozen-lockfile or --ignore-scripts" % (j, ln.strip()))
# conditions: a step-level `if` only as the exact per-language selector, a job-level `if` only on `required` (always())
for j, job in d["jobs"].items():
    if "if" in job and j == "e2e":
        if job["if"] != "needs.discover.outputs.has_e2e == 'true'":
            bad.append("job e2e: its if is %r, want exactly needs.discover.outputs.has_e2e == 'true'" % (job["if"],))
    elif "if" in job and j != "required":
        bad.append("job %s has a job-level if (%r): only `required` (always()) and `e2e` (has_e2e == 'true') may" % (j, job["if"]))
    for s in job.get("steps", []):
        # the language selector exists only in `units` (its matrix has a language key); in every other job ANY step-level if is a finding
        if "if" in s and j == "root" and s.get("name", "").startswith("changesets (") and s["if"] == "github.event_name == 'pull_request'":
            continue  # the ONE root-job step-level if: the changesets step, pull requests only (its exact shape is pinned below)
        if "if" in s and (j != "units" or not re.fullmatch(r"matrix\.language == '(go|rust|python|ts|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|swift|dart|oracle|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes)'", str(s["if"]))):
            bad.append("job %s: step %r has `if: %s` (only a job `units` step may carry matrix.language == '<lang>'; no other job has a step-level if)" % (j, s.get("name", s.get("run", "?")[:40]), s["if"]))
# job-level keys: no sidecar services, no job defaults, and the one runner label every job uses; job e2e has an EXACT key set
for j, job in d["jobs"].items():
    for k in ("services", "defaults"):
        if k in job:
            bad.append("job %s has `%s:` (no job adds a sidecar or changes the shell/working-directory defaults)" % (j, k))
    if job.get("runs-on") != "ubuntu-latest":
        bad.append("job %s: runs-on is %r, want exactly ubuntu-latest" % (j, job.get("runs-on")))
if e2ej is not None:
    want_keys = {"needs", "if", "runs-on", "timeout-minutes", "strategy", "name", "container", "steps"}
    if set(e2ej) != want_keys:
        bad.append("job e2e: keys are %r, want exactly %r" % (sorted(e2ej), sorted(want_keys)))
    if isinstance(e2ej.get("strategy"), dict) and set(e2ej["strategy"]) != {"fail-fast", "matrix"}:
        bad.append("job e2e: strategy keys are %r, want exactly fail-fast and matrix" % (sorted(e2ej["strategy"]),))
    for s in e2ej.get("steps", []):
        if set(s) - {"name", "uses", "with", "run", "env"}:
            bad.append("job e2e: step %r has keys %r, allowed only name, uses, with, run, env" % (s.get("name", s.get("run", "?")[:40]), sorted(set(s) - {"name", "uses", "with", "run", "env"})))
# every variable a step's script reads is declared in ITS OWN env: (or the job's / the workflow's); the runner's own defaults are the pinned exception
DEFAULTS = re.compile(r"GITHUB_\w*|RUNNER_\w*|HOME|PATH|CI")
for j, job in d["jobs"].items():
    for s in job.get("steps", []):
        run = s.get("run")
        if not run:
            continue
        declared = set(d.get("env") or {}) | set(job.get("env") or {}) | set(s.get("env") or {})
        local = set(re.findall(r"(?m)(?:^|[;&|(]|\bdo|\bthen|\belse)\s*([A-Za-z_]\w*)=", run)) | set(re.findall(r"\bfor\s+([A-Za-z_]\w*)\s+in\b", run))
        for v in sorted(set(re.findall(r"\$\{?([A-Za-z_]\w*)", run)) - local - declared):
            if not DEFAULTS.fullmatch(v):
                bad.append("job %s: step %r reads $%s but does not declare it in its own env:" % (j, s.get("name", run[:30]), v))
if isinstance(trig, dict) and "schedule" in trig:
    bad.append("a schedule trigger: the README states this workflow has no schedule and nothing runs nightly")
# shellcheck SC2015 (`A && B || C` is not if-then-else): the recogniser in $tmp/sc2015.py (see its header for what it covers)
_ns = {}
exec(compile(open(sys.argv[2]).read(), sys.argv[2], "exec"), _ns)
for j, job in d["jobs"].items():
    for s in job.get("steps", []):
        for hit in _ns["sc2015"](str(s.get("run", ""))):
            bad.append("job %s: step %r: `A && B || C` (shellcheck SC2015): %s" % (j, s.get("name", "?"), hit))
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
E
}
# agg <module> <discover> <root> <units> <e2e> <has_e2e>: the aggregate step's own script on synthetic results
agg() { local m="$1"
  step_run "$m" required "every job" >"$tmp/agg.sh" || return 99
  local dec; dec="$(step_env "$m" required "every job")" || return 99
  scoped "$dec" DISCOVER_RESULT="$2" ROOT_RESULT="$3" UNITS_RESULT="$4" E2E_RESULT="$5" HAS_E2E="$6" AUDIT_RESULT="${7-success}" -- bash "$tmp/agg.sh" >/dev/null 2>&1; }
# agg_ok <module>: success only for the all-success scenario, failure for every other result of any one job; 0 when exactly that.
# e2e is judged against has_e2e: success always passes; skipped passes ONLY with has_e2e exactly `false`; anything else is red.
agg_ok() { local m="$1" r h
  agg "$m" success success success success true || return 1
  agg "$m" success success success success false || return 1
  agg "$m" success success success skipped false || return 1
  for h in true "" maybe False FALSE " false" "false "; do agg "$m" success success success skipped "$h" && return 1; done
  for r in failure cancelled ""; do for h in true false ""; do agg "$m" success success success "$r" "$h" && return 1; done; done
  for r in failure cancelled skipped ""; do
    agg "$m" "$r" success success success false && return 1
    agg "$m" success "$r" success success false && return 1
    agg "$m" success success "$r" success false && return 1
    agg "$m" success success success success false "$r" && return 1
  done
  return 0; }
# pathstep <module>: the unit-path step accepts a unit directory and refuses the rest
pathstep() { local m="$1" job="${2:-units}" r="$tmp/ps"; step_run "$m" "$job" "validate the unit path" >"$tmp/ps.sh" || return 99
  local dec; dec="$(step_env "$m" "$job" "validate the unit path")" || return 99
  rm -rf "$r"; mkdir -p "$r/services/ok" "$r/services/x" "$r/db" "$r/outside"
  ps() { (cd "$r" && scoped "$dec" UNIT_PATH="$1" -- bash "$tmp/ps.sh" >/dev/null 2>&1); }
  ps services/ok || return 1; ps db || return 1
  ps services/../outside && return 1
  ps "$r/outside" && return 1
  ps services/missing && return 1
  ps "services/a b" && return 1
  ps services/ok/../x && return 1
  return 0; }
# runstep <module>: the run step per language, with fake make and pnpm that log their arguments
runstep() { local m="$1" f="$tmp/fk"; step_run "$m" units "run the unit" >"$tmp/run.sh" || return 99
  rm -rf "$f"; mkdir -p "$f"; printf '#!/bin/sh\necho "make $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/make"; printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/pnpm"; chmod +x "$f/make" "$f/pnpm"
  local dec; dec="$(step_env "$m" units "run the unit")" || return 99
  run() { : >"$f/log"; scoped "$dec" PATH="$f:$PATH" FK_LOG="$f/log" UNIT_PATH="$1" LANGUAGE="$2" TARGETS="$3" EVENT_BEFORE="${4-}" PR_BASE_SHA="${5-}" -- bash "$tmp/run.sh" >/dev/null 2>&1; }
  run services/a go "check-fast verify" "" abc123 || return 1
  grep -qx "make -C services/a verify CHANGED_LINE_COVERAGE_BASE=abc123" "$f/log" || return 1
  grep -qx "make -C services/a check-fast" "$f/log" || return 1
  run services/a go "verify" 0000000000000000000000000000000000000000 "" || return 1
  grep -qx "make -C services/a verify CHANGED_LINE_COVERAGE_BASE=HEAD~1" "$f/log" || return 1
  run services/a rust "check-fast verify" || return 1
  run services/a python "check-fast verify" || return 1
  run packages/t ts "typecheck test" || return 1
  [[ "$(cat "$f/log")" == $'pnpm --dir packages/t run typecheck\npnpm --dir packages/t run test' ]] || return 1   # the type check, then the tests, once each
  run db sql "" || return 1
  run services/a go "" && return 1
  run services/a cobol "check-fast" && return 1
  [[ ! -s "$f/log" ]] || return 1
  return 0; }
# runfail <module>: with a make / pnpm that FAILS, the run step's script exits non-zero for every language (no `|| true`),
# and stops at the first failing target
runfail() { local m="$1" f="$tmp/fk"; step_run "$m" units "run the unit" >"$tmp/run.sh" || return 99
  rm -rf "$f"; mkdir -p "$f"; printf '#!/bin/sh\necho "make $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/make"; printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/pnpm"; chmod +x "$f/make" "$f/pnpm"
  local dec; dec="$(step_env "$m" units "run the unit")" || return 99
  frun() { : >"$f/log"; scoped "$dec" PATH="$f:$PATH" FK_LOG="$f/log" FK_RC=1 UNIT_PATH="$1" LANGUAGE="$2" TARGETS="$3" EVENT_BEFORE="" PR_BASE_SHA="abc" -- bash "$tmp/run.sh" >/dev/null 2>&1; }
  local l
  for l in go rust python sql; do frun services/a "$l" "check-fast verify" && return 1; done
  frun packages/t ts "typecheck test" && return 1
  [[ "$(cat "$f/log")" == "pnpm --dir packages/t run typecheck" ]] || return 1   # a failing type check fails the leg and the tests are not run
  frun packages/t ts "test" && return 1
  frun services/a go "verify" && return 1
  frun services/a go "check-fast verify" && return 1
  [[ "$(wc -l <"$f/log" | tr -d ' ')" == 1 ]] || return 1
  return 0; }
# extrago <module>: the extra Go steps (probe selftests, govulncheck) run what they say in the unit directory and fail when it fails
extrago() { local m="$1" f="$tmp/fkx" r="$tmp/fkx-root" k
  rm -rf "$f" "$r"; mkdir -p "$f" "$r/services/a"
  for k in make govulncheck gosec; do printf '#!/bin/sh\necho "%s $* @$(basename "$PWD")" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' "$k" >"$f/$k"; chmod +x "$f/$k"; done
  step_run "$m" units "go probe selftests" >"$tmp/x1.sh" || return 99
  step_run "$m" units "go govulncheck" >"$tmp/x2.sh" || return 99
  step_run "$m" units "go gosec" >"$tmp/x3.sh" || return 99
  local d1 d2 d3; d1="$(step_env "$m" units "go probe selftests")" && d2="$(step_env "$m" units "go govulncheck")" && d3="$(step_env "$m" units "go gosec")" || return 99
  xr() { local dec="$d1"; case "$1" in */x2.sh) dec="$d2";; */x3.sh) dec="$d3";; esac
    : >"$f/log"; (cd "$r" && scoped "$dec" PATH="$f:$PATH" FK_LOG="$f/log" FK_RC="$2" UNIT_PATH="${3-services/a}" -- bash "$1" >/dev/null 2>&1); }
  xr "$tmp/x1.sh" 0 || return 1; grep -qx "make -C services/a probe-selftests @$(basename "$r")" "$f/log" || return 1
  xr "$tmp/x1.sh" 1 && return 1
  xr "$tmp/x2.sh" 0 || return 1; grep -qx "govulncheck ./... @a" "$f/log" || return 1
  xr "$tmp/x2.sh" 1 && return 1
  xr "$tmp/x3.sh" 0 || return 1; grep -qx "gosec -exclude-generated ./... @a" "$f/log" || return 1
  xr "$tmp/x3.sh" 1 && return 1
  # an EMPTY unit path must fail the steps that cd (on GitHub `cd ""` is a no-op and the tool would scan the repository root)
  xr "$tmp/x2.sh" 0 "" && return 1
  xr "$tmp/x3.sh" 0 "" && return 1
  return 0; }
# tsstep <module>: the ts toolchain step's pnpm install is frozen and runs no lifecycle script (the check is static(); this runs the step's
# script against a fake pnpm and npm and reads the arguments it was called with)
tsstep() { local m="$1" f="$tmp/fkt"; step_run "$m" units "ts toolchain" >"$tmp/t.sh" || return 99
  rm -rf "$f"; mkdir -p "$f/w"; printf '{"packageManager":"pnpm@10.34.3+sha512.ab"}' >"$f/w/package.json"
  printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\n' >"$f/pnpm"; printf '#!/bin/sh\necho "npm $*" >>"$FK_LOG"\n' >"$f/npm"; chmod +x "$f/pnpm" "$f/npm"
  local dec; dec="$(step_env "$m" units "ts toolchain")" || return 99
  : >"$f/log"; (cd "$f/w" && scoped "$dec" PATH="$f:$PATH" FK_LOG="$f/log" -- bash "$tmp/t.sh" >/dev/null 2>&1) || return 1
  grep -qx "pnpm install --frozen-lockfile --ignore-scripts" "$f/log" || return 1
  grep -qx "npm install --global pnpm@10.34.3" "$f/log" || return 1
  return 0; }
# e2epnpm <module>: the e2e job's pnpm step, run as the CI runs it (empty environment, the runner's own HOME / RUNNER_TEMP / GITHUB_PATH)
# against a fake node and npm that log their arguments: the version is read from the root package.json with node, npm installs
# pnpm@<that version> (the +sha suffix cut) under a prefix INSIDE RUNNER_TEMP (the one directory the non-root uid can write), and
# that prefix's bin is appended to GITHUB_PATH. No python3 on PATH: the step must not need one.
e2epnpm() { local m="$1" f="$tmp/fke" k; step_run "$m" e2e "e2e pnpm" >"$tmp/e1.sh" || return 99
  rm -rf "$f"; mkdir -p "$f/w" "$f/bin" "$f/rt"; printf '{"packageManager":"pnpm@10.34.3+sha512.ab"}' >"$f/w/package.json"
  printf '#!/bin/sh\necho "node $*" >>"$FK_LOG"\necho "pnpm@10.34.3+sha512.ab"\n' >"$f/bin/node"; printf '#!/bin/sh\necho "npm $*" >>"$FK_LOG"\n' >"$f/bin/npm"
  ln -s "$(command -v mkdir)" "$f/bin/mkdir"; chmod +x "$f/bin/node" "$f/bin/npm"
  : >"$f/log"; : >"$f/gp"
  (cd "$f/w" && env -i HOME="$f/home" CI=true PATH="$f/bin" FK_LOG="$f/log" RUNNER_TEMP="$f/rt" GITHUB_PATH="$f/gp" "$bashbin" "$tmp/e1.sh" >/dev/null 2>&1) || return 1
  grep -q "^node -p " "$f/log" || return 1
  grep -qx "npm install --global --prefix $f/rt/npm-global pnpm@10.34.3" "$f/log" || return 1
  [[ "$(cat "$f/gp")" == "$f/rt/npm-global/bin" ]] || return 1
  [[ -d "$f/rt/npm-global" ]] || return 1
  return 0; }
# e2erun <module>: the tier step against a fake pnpm that logs its arguments: prepare (when PREPARE is exactly true) runs BEFORE e2e,
# both from the unit directory by --dir; a failing prepare stops before e2e; a failing e2e fails the step; no `|| true`
e2erun() { local m="$1" f="$tmp/fkr"; step_run "$m" e2e "run the browser tier" >"$tmp/r1.sh" || return 99
  rm -rf "$f"; mkdir -p "$f"; printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\ncase "$*" in *"$FK_FAIL"*) exit 1;; esac\nexit 0\n' >"$f/pnpm"; chmod +x "$f/pnpm"
  local dec; dec="$(step_env "$m" e2e "run the browser tier")" || return 99
  rr() { : >"$f/log"; scoped "$dec" PATH="$f:$PATH" FK_LOG="$f/log" FK_FAIL="${2-NEVERMATCH}" UNIT_PATH="apps/web" PREPARE="$1" SHARD="${3-}" -- bash "$tmp/r1.sh" >/dev/null 2>&1; }
  rr true || return 1
  [[ "$(cat "$f/log")" == $'pnpm --dir apps/web run e2e:prepare\npnpm --dir apps/web run e2e' ]] || return 1
  rr false || return 1
  [[ "$(cat "$f/log")" == "pnpm --dir apps/web run e2e" ]] || return 1
  rr "" || return 1
  [[ "$(cat "$f/log")" == "pnpm --dir apps/web run e2e" ]] || return 1
  rr true "e2e:prepare" && return 1
  [[ "$(cat "$f/log")" == "pnpm --dir apps/web run e2e:prepare" ]] || return 1
  rr false "run e2e" && return 1
  rr true "run e2e" && return 1
  # a shard: the argument is `--project=<shard>` straight after the script name (NO `--` between: pnpm would hand the script a literal
  # `--`), prepare still first and once; an empty SHARD is the old command; a failing shard fails the step; a value that is not a shard
  # name stops BEFORE pnpm is asked to run the tier (prepare may have run: it comes first and is not the tier)
  rr true NEVERMATCH chromium || return 1
  [[ "$(cat "$f/log")" == $'pnpm --dir apps/web run e2e:prepare\npnpm --dir apps/web run e2e --project=chromium' ]] || return 1
  rr false NEVERMATCH mobile-safari2 || return 1
  [[ "$(cat "$f/log")" == "pnpm --dir apps/web run e2e --project=mobile-safari2" ]] || return 1
  rr false "project=webkit" webkit && return 1
  [[ "$(cat "$f/log")" == "pnpm --dir apps/web run e2e --project=webkit" ]] || return 1
  rr true "e2e:prepare" chromium && return 1
  [[ "$(cat "$f/log")" == "pnpm --dir apps/web run e2e:prepare" ]] || return 1
  local bs
  for bs in 'Chromium' '-x' 'a b' 'a;id' 'a$(id)' '--project=x' 'a/b' $'a\nb' '_a'; do
    rr false NEVERMATCH "$bs" && return 1
    [[ ! -s "$f/log" ]] || return 1
  done
  return 0; }
# legs <module>: the completeness step of `required`, run with a fake gh that checks the call it gets (the path of THIS run's
# attempt, --paginate, the exact jq filter) and prints the lines that filter would print (one or two pages), and the matrix
# discovery emitted as E2E_MATRIX. lg <page1> <has_e2e> <e2e_legs> <matrix labels, space separated> [<page2> [<gh fails>]]
legs_run() { local m="$1" f="$tmp/fkl"; step_run "$m" required "e2e legs that succeeded" >"$tmp/l1.sh" || return 99
  rm -rf "$f"; mkdir -p "$f"
  cat >"$f/gh" <<'G'
#!/bin/sh
[ "$1" = api ] && [ "$2" = --paginate ] && [ "$3" = "repos/o/r/actions/runs/77/attempts/2/jobs?per_page=100" ] && [ "$4" = --jq ] || exit 7
[ "$5" = '.jobs[] | "\(.conclusion) \(.name)"' ] || exit 7
[ -n "$GH_TOKEN" ] || exit 7
[ -z "${FK_GHFAIL-}" ] || exit 1
cat "$FK_DIR"/page.*
G
  chmod +x "$f/gh"
  local dec; dec="$(step_env "$m" required "e2e legs that succeeded")" || return 99
  mx() { local o='' l; for l in $1; do o="$o{\"id\":\"x\",\"label\":\"$l\"},"; done; printf '{"include":[%s]}' "${o%,}"; }
  lg() { rm -f "$f"/page.*; printf '%s' "$1" >"$f/page.1"; [[ -z "${5-}" ]] || printf '%s' "$5" >"$f/page.2"
    scoped "$dec" PATH="$f:$PATH" FK_DIR="$f" FK_GHFAIL="${6-}" HAS_E2E="$2" E2E_LEGS="$3" E2E_MATRIX="${MXV-$(mx "$4")}" GH_TOKEN="t" REPO="o/r" RUN_ID=77 RUN_ATTEMPT=2 -- bash "$tmp/l1.sh" >"$f/out" 2>&1; }
  local L3='web/chromium web/firefox docs' ok3=$'success e2e web/chromium\nsuccess e2e web/firefox\nsuccess e2e docs\nsuccess unit web\nsuccess root\n'
  lg "$ok3" true 3 "$L3" || return 1                                  # exactly the legs discovery emitted
  lg "$ok3" true 2 "$L3" && return 1                                  # e2e_legs disagrees with the matrix
  lg "$ok3" true 4 "$L3" && return 1
  lg $'success e2e web/chromium\nsuccess e2e docs\n' true 3 "$L3" && return 1      # a leg is missing (never created) ...
  grep -q 'missing: e2e web/firefox' "$f/out" || return 1                          # ... and the report names it
  grep -q 're-run all jobs' "$f/out" || return 1
  lg $'success e2e web/chromium\nfailure e2e web/firefox\nsuccess e2e docs\n' true 3 "$L3" && return 1   # a failed leg
  grep -q 'not successful: e2e web/firefox' "$f/out" || return 1
  lg $'success e2e web/chromium\nskipped e2e web/firefox\nsuccess e2e docs\n' true 3 "$L3" && return 1
  lg $'success e2e web/chromium\ncancelled e2e web/firefox\nsuccess e2e docs\n' true 3 "$L3" && return 1
  # the reviewer's reproducer: an unexpected `e2e smoke-extra` replaces the missing web/b
  lg $'success e2e web/a\nsuccess e2e admin\nsuccess e2e smoke-extra\n' true 3 'web/a web/b admin' && return 1
  grep -q 'missing: e2e web/b' "$f/out" || return 1
  lg $'success e2e web/a\nsuccess e2e web/b\nsuccess e2e admin\nsuccess e2e smoke-extra\n' true 3 'web/a web/b admin' || return 1   # extra alongside: fine
  lg $'success e2e web/a\n' true 3 'web/a web/b admin' $'success e2e web/b\nsuccess e2e admin\n' || return 1             # two pages
  lg $'success e2e web/a\n' true 3 'web/a web/b admin' $'success e2e admin\nsuccess e2e smoke-extra\n' && return 1
  lg $'success e2e a-b\nsuccess e2e c/d-e\n' true 2 'a-b c/d-e' || return 1                                       # `-` and `/` in labels
  lg $'success e2e a-b\n' true 2 'a-b c/d-e' && return 1
  # an EXPECTED label that is a prefix of another: the successful longer leg must not stand in for the shorter one
  lg $'success e2e web/a\n' true 2 'web web/a' && return 1
  grep -q 'missing: e2e web$' "$f/out" || return 1
  lg $'success e2e a-b\n' true 2 'a a-b' && return 1
  grep -q 'missing: e2e a$' "$f/out" || return 1
  lg $'success e2e web\nsuccess e2e web/a\n' true 2 'web web/a' || return 1                                     # both there: green
  lg $'success unit web\nsuccess e2e-x web\nsuccess root\n' true 1 'web' && return 1   # only a job named exactly `e2e <label>` counts
  lg $'success e2e web extra\n' true 1 'web' && return 1
  lg $'success e2e web/chromium\n\nsuccess e2e docs\n' true 3 "$L3" && return 1
  lg "" true 1 'web' && return 1
  lg "" false 0 "" || return 1                                        # no tier: no legs, nothing to ask
  lg "$ok3" false 0 "" || return 1
  lg "" false 3 "$L3" && return 1                                     # no tier but legs emitted
  lg "" false 0 "$L3" && return 1                                     # no tier but a matrix
  lg "$ok3" true 0 "" && return 1                                     # a tier with no legs
  lg "$ok3" "" 3 "$L3" && return 1
  lg "$ok3" maybe 3 "$L3" && return 1
  lg "$ok3" True 3 "$L3" && return 1
  lg "$ok3" true "" "$L3" && return 1
  lg "$ok3" true 3x "$L3" && return 1
  lg "$ok3" true " 3" "$L3" && return 1
  lg "$ok3" true 03 "$L3" && return 1
  lg "$ok3" false "" "" && return 1
  lg "$ok3" true 3 "$L3" "" 1 && return 1                             # gh itself fails: the step fails
  local v                                                             # a matrix that is not the JSON discovery emits, or repeats a label
  for v in 'not json' '' '{}' '{"include":[{"id":"x"}]}' '{"include":[{"label":"a"},{"label":"a"}]}' '{"include":[{"label":1}]}' '[]'; do
    MXV="$v" lg $'success e2e a\n' true 1 && return 1
    MXV="$v" lg "" false 0 && return 1
  done
  return 0; }
# langtable <module>: every language of the inventory schema has a run-step branch and a toolchain step (sql needs none)
langtable() { "$py" -I -B - "$1" <<'E'
import os, re, sys, yaml
sys.path.insert(0, os.environ["YC"]); import yc
m = sys.argv[1]
sys.path.insert(0, m + "/scripts"); sys.dont_write_bytecode = True
import monorepo_check as mc
d = yc.load(open(m + "/.github/workflows/monorepo-ci.yml").read())
steps = d["jobs"]["units"]["steps"]
run = next(s["run"] for s in steps if "run the unit" in s.get("name", ""))
bad = []
for lang in sorted({l for _, ls in mc.KINDS.values() for l in ls}):
    if not re.search(r"(?m)^\s*(?:[a-z]+\|)*%s(?:\|[a-z]+)*\)" % re.escape(lang), run):
        bad.append("language %s has no branch in the run step" % lang)
    if lang != "sql" and not any(s.get("if") == "matrix.language == '%s'" % lang for s in steps):
        bad.append("language %s has no toolchain step" % lang)
if not re.search(r"(?m)^\s*\*\)[^\n]*exit 1", run):
    bad.append("the run step has no failing default branch")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
E
}
# parity <module> <pn>: what each language's single-repo workflows run vs what the root leg for that language RUNS. <pn> is a
# prod-new tree (only workflow files, Makefiles, rust-toolchain.toml are read). Unit side: EVERY workflow file of the unit
# template is parsed as YAML and each command line of each `run:` step is CLASSIFIED against an allow-list (plumbing, or an item
# the reader parses exactly: make targets with their variables, go install, tool runs, scripts, go test/build, venv/pip, a
# non-plumbing action); a line it cannot classify is RED ("unknown step shape"). Root side: the leg's own scripts for the
# language are EXECUTED against fakes that log every call, and an item counts as run only when the call log shows it from the
# unit's directory (a make target also when the template Makefile makes it a prerequisite of a called one). EXC is the pinned
# list of items the root leg deliberately does not run (the README explains each); a stale exception, an unlisted item, a tool
# pinned at another version, a missing or changed toolchain setup is RED.
parity() { "$py" -I -B - "$1" "$2" <<'PYEOF'
import importlib.util, os, re, shlex, subprocess, sys, tempfile, yaml
m, pn = sys.argv[1:3]
sys.path.insert(0, m + "/scripts"); sys.dont_write_bytecode = True
import monorepo_check as mc
spec = importlib.util.spec_from_file_location("mcm", m + "/scripts/monorepo-ci-matrix.py")
mcm = importlib.util.module_from_spec(spec); spec.loader.exec_module(mcm)
sys.path.insert(0, os.environ["YC"]); import yc
def load_yaml(text):
    return yc.load(text)
WFTEXT = open(m + "/.github/workflows/monorepo-ci.yml").read()
root = load_yaml(WFTEXT)
DIRS = {"go": "template/.github/workflows", "python": "modules/service-python/template/.github/workflows",
        "rust": "modules/service-rust/.github/workflows"}
EXPECT = {"go": ["build-attest.yaml", "ci.yaml", "nightly.yaml", "pr.yaml", "release-build.yaml", "release.yaml"], "python": ["python-unit.yml"], "rust": ["rust-unit.yml"]}
MAKEFILE = {"go": "template/Makefile", "python": "modules/service-python/template/Makefile", "rust": "modules/service-rust/Makefile"}
TARGETS = {"go": "verify", "python": "verify", "rust": "image fetch gates", "ts": "test"}
EXC = {"go": [   # (README name, the item as the reader keys it, file, job, step): ONE occurrence each
        ('go build', 'go build -trimpath -o svc-bin ./cmd/<SERVICE>', 'pr.yaml', 'build-binary', '#2'),
        ('go test', 'go test -race -count=25 -timeout=20m ./...', 'nightly.yaml', 'soak', '#2'),
        ('install actionlint', 'install actionlint', 'pr.yaml', 'verify-standard-group', 'Install probe tooling (static group)'),
        ('install gitleaks', 'install gitleaks', 'ci.yaml', 'secret-scan', 'secret scanning (blocking)'),
        ('install gitleaks', 'install gitleaks', 'pr.yaml', 'secret-scan', 'secret scanning (blocking)'),
        ('install gremlins', 'install gremlins', 'nightly.yaml', 'mutation-baseline', 'Install gremlins'),
        ('install syft', 'install syft', 'ci.yaml', 'sbom', 'Install syft (sha256-pinned release archive)'),
        ('make chaos [CHAOS_COUNT]', 'make chaos [CHAOS_COUNT]', 'nightly.yaml', 'extended-chaos', '#2'),
        ('make fuzz [FUZZTIME]', 'make fuzz [FUZZTIME]', 'nightly.yaml', 'extended-fuzz', '#2'),
        ('make kill-durability', 'make kill-durability', 'pr.yaml', 'kill-durability', '#1'),
        ('make load', 'make load', 'nightly.yaml', 'load-baseline', 'Sweep offered load and write the baseline'),
        ('make sim [SIM_SEED]', 'make sim [SIM_SEED]', 'nightly.yaml', 'simulation-sweep', 'Sweep seeds derived from the run id'),
        ('make soak [SOAK_MINUTES]', 'make soak [SOAK_MINUTES]', 'nightly.yaml', 'soak-under-load', 'Hold sustained load and check for resource growth'),
        ('make test-advisory', 'make test-advisory', 'pr.yaml', 'advisory', '#2'),
        ('run gitleaks', 'run gitleaks detect --source . --no-banner --redact --exit-code 1', 'ci.yaml', 'secret-scan', 'secret scanning (blocking)'),
        ('run gitleaks', 'run gitleaks detect --source . --no-banner --redact --exit-code 1', 'pr.yaml', 'secret-scan', 'secret scanning (blocking)'),
        ('run gremlins', 'run gremlins unleash ./internal/app --workers 2 --timeout-coefficient 2 --output .prod/mutation/app_mutations.json', 'nightly.yaml', 'mutation-baseline', 'Run mutation testing baseline'),
        ('run gremlins', 'run gremlins unleash ./internal/domain --workers 2 --timeout-coefficient 2 --output .prod/mutation/domain_mutations.json', 'nightly.yaml', 'mutation-baseline', 'Run mutation testing baseline'),
        ('run syft', 'run syft dir:. -o cyclonedx-json=sbom.cdx.json -o spdx-json=sbom.spdx.json', 'ci.yaml', 'sbom', '#2'),
        ('script scripts/changed-line-coverage.sh', 'script scripts/changed-line-coverage.sh', 'pr.yaml', 'changed-line-coverage', '#3'),
        ('script scripts/coverage.sh', 'script scripts/coverage.sh', 'pr.yaml', 'changed-line-coverage', '#2'),
        # verify-attestation checks the attestation the root leg never makes (attest-build-provenance is excepted below; its signer workflow is the unit repo's pr.yaml)
        ('script scripts/verify-attestation.sh', 'script scripts/verify-attestation.sh', 'pr.yaml', 'verify-attest', '#2'),
        ('script scripts/vuln-scan.sh', 'script scripts/vuln-scan.sh', 'ci.yaml', 'image-scan', '#2'),
        ('script scripts/verify-standard.sh', 'script scripts/verify-standard.sh', 'pr.yaml', 'verify-standard', 'Merge the groups and decide'),
        ('script scripts/verify-standard.sh', 'script scripts/verify-standard.sh', 'pr.yaml', 'verify-standard-group', 'Verify this group of the production standard'),
        ('uses actions/attest', 'uses actions/attest', 'pr.yaml', 'attest-build', '#2'),
        ('uses docker/build-push-action', 'uses docker/build-push-action', 'build-attest.yaml', 'build-attest', '#2'),
        ('uses docker/build-push-action', 'uses docker/build-push-action', 'release-build.yaml', 'build-attest', '#4'),
        ('uses docker/login-action', 'uses docker/login-action', 'release-build.yaml', 'build-attest', '#3'),
        ('uses docker/setup-buildx-action', 'uses docker/setup-buildx-action', 'release-build.yaml', 'build-attest', '#1'),
        ('uses actions/attest', 'uses actions/attest', 'release-build.yaml', 'build-attest', '#6'),
        ('script scripts/vuln-scan.sh', 'script scripts/vuln-scan.sh', 'release-build.yaml', 'scan', '#2'),
        ('uses docker/login-action', 'uses docker/login-action', 'release.yaml', 'verify', '#1'),
        ('git merge-base --is-ancestor', 'git merge-base --is-ancestor', 'release.yaml', 'gate', 'the tagged commit is on the default branch'),
        ('script scripts/vuln-scan.sh', 'script scripts/vuln-scan.sh', 'release.yaml', 'scan', '#2'),
        ('script scripts/verify-image.sh', 'script scripts/verify-image.sh', 'release.yaml', 'verify', "verify the pushed image's provenance (digest, signer workflow, tag ref)"),
        ('uses docker/setup-buildx-action', 'uses docker/setup-buildx-action', 'build-attest.yaml', 'build-attest', '#1'),
        ('uses actions/attest', 'uses actions/attest', 'build-attest.yaml', 'build-attest', '#4'),
        ('script scripts/vuln-scan.sh', 'script scripts/vuln-scan.sh', 'build-attest.yaml', 'scan', '#2'),
        ], "python": [], "rust": []}
# actions/cache/restore and /save: the Rust unit workflow caches its fetched crates between runs; the root leg refetches (make fetch) every time, which changes the time and no verdict
PLUMB_USES = {"actions/checkout", "actions/upload-artifact", "actions/download-artifact", "actions/cache", "actions/cache/restore", "actions/cache/save"}
PLUMB_CMDS = {"echo", "exit", "mkdir", "set", "true", "[", "[["}
PLUMB_VARS = {"CHANGED_LINE_COVERAGE_BASE"}
TOOLS = ("govulncheck", "gosec", "gitleaks", "golangci-lint", "gremlins", "actionlint", "syft")
IGN_ARGS = {"-v"}   # the pinned list of ignorable argument variations (verbose output changes nothing a gate decides)
def argstr(a):
    t = [x for x in a if x not in IGN_ARGS]
    return (" " + " ".join(t)) if t else ""
KW = {"if", "then", "do", "else", "elif", "while", "until", "!", "{", "time"}
END_KW = {"fi", "done", "esac", "}", "for", "case", "select"}
# The one accepted way to install a release tool: the archive by tag, its sha256 checked BEFORE it is unpacked, then
# unpacked and installed. The old `curl <installer> | sh` shape is deliberately NOT accepted (it is an unknown step shape, RED).
def verified_archive(lines):
    """-> (tool, version) when the step's whole run is the curl -o / sha256sum -c / tar / install sequence, else None."""
    if len(lines) not in (4, 5):
        return None
    m = re.fullmatch(r"curl -sSfL -o (\S+) https://github\.com/anchore/([a-z]+)/releases/download/v([\d.]+)/\2_\3_linux_amd64\.tar\.gz", lines[0])
    if not m:
        return None
    f, tool, ver = m.group(1), m.group(2), m.group(3)
    if not re.fullmatch(r'echo "[0-9a-f]{64}  %s" \| sha256sum -c -' % re.escape(f), lines[1]): return None
    if lines[2] != "tar -xzf %s %s" % (f, tool): return None
    if lines[3] != "sudo install %s /usr/local/bin/%s" % (tool, tool): return None
    if len(lines) == 5 and not re.fullmatch(r"rm -f %s %s( +#.*)?" % (re.escape(tool), re.escape(f)), lines[4]): return None
    return tool, "v" + ver
bad = []

def logical_lines(script):
    out, cur = [], ""
    for l in script.splitlines():
        if not cur and l.lstrip().startswith("#"):
            continue
        if l.rstrip().endswith("\\"):
            cur += l.rstrip()[:-1] + " "
            continue
        out.append(cur + l)
        cur = ""
    if cur:
        out.append(cur)
    return [x.strip() for x in out if x.strip() and not x.strip().startswith("#")]

def statements(line):
    line = re.sub(r"\[\[.*?\]\]", "[[ ]]", line)
    out, cur, q, depth, i = [], "", None, 0, 0
    while i < len(line):
        c = line[i]
        if q:
            cur += c
            if c == q:
                q = None
            elif q == '"' and c == "\\" and i + 1 < len(line):
                cur += line[i + 1]; i += 1
        elif c in "'\"":
            q = c; cur += c
        elif c == "\\" and i + 1 < len(line):
            cur += c + line[i + 1]; i += 1
        elif c == "#" and (not cur or cur[-1].isspace()):
            break
        elif c == "(" and (cur.endswith("$") or depth):
            depth += 1; cur += c
        elif c == ")" and depth:
            depth -= 1; cur += c
        elif c == "&" and (cur.endswith(">") or line[i + 1:i + 2] == ">"):
            cur += c
        elif depth == 0 and c in ";|&":
            if c in "|&" and line[i + 1:i + 2] == c:
                i += 1
            out.append(cur); cur = ""
        else:
            cur += c
        i += 1
    out.append(cur)
    return [x.strip() for x in out if x.strip()]

def toolname(mod):
    segs = mod.split("/")
    while len(segs) > 1 and re.fullmatch(r"v\d+", segs[-1]):
        segs.pop()
    return segs[-1]

def install_item(spec_, installed):
    if "@" not in spec_:
        return None
    mod, ver = spec_.rsplit("@", 1)
    t = toolname(mod)
    installed.add(t)
    return ("install " + t, {"mod": mod, "ver": ver})

def classify(stmt, installed):
    """-> list of (key, meta); an unclassifiable statement is ('step <text>', {'unknown': True})."""
    unk = [("step " + " ".join(stmt.split()), {"unknown": True})]
    try:
        toks = shlex.split(stmt, posix=True)
    except ValueError:
        return unk
    while toks and toks[0] in KW:
        toks.pop(0)
    if not toks or toks[0] in END_KW:
        return []
    envs = []
    while toks and re.match(r"[A-Za-z_]\w*=", toks[0]):
        t = toks.pop(0); name, _, val = t.partition("=")
        while val.count("(") > val.count(")") and toks:
            val += " " + toks.pop(0)
        envs.append(name)
    if not toks:
        return []
    w, a = toks[0], toks[1:]
    g = re.fullmatch(r"\$\(go env GOPATH\)/bin/([\w-]+)", w)
    if g:
        w = g.group(1)
    if w in PLUMB_CMDS:
        return []
    if w == "make":
        tg, vs = [], list(envs)
        for t in a:
            if t in ("--no-print-directory", "-s", "--silent"):
                continue
            if re.fullmatch(r"[A-Z_][A-Z0-9_]*=.*", t):
                vs.append(t.split("=")[0])
            elif re.fullmatch(r"[a-z][a-z0-9_-]*", t):
                tg.append(t)
            else:
                return unk
        if not tg:
            return unk
        vk = sorted(set(vs) - PLUMB_VARS)
        return [("make " + t + (" [%s]" % ",".join(vk) if vk else ""), {}) for t in tg]
    if w == "go" and a:
        if a[0] == "env":
            return []
        if a[0] in ("test", "build"):
            return [("go " + a[0] + argstr(a[1:]), {})]
        if a[0] == "install" and len(a) == 2:
            it = install_item(a[1], installed)
            return [it] if it else unk
        return unk
    if w == "bash" and a:
        if a[0] == "scripts/retry.sh" and len(a) == 4 and a[1:3] == ["go", "install"]:
            it = install_item(a[3], installed)
            return [it] if it else unk
        if re.fullmatch(r"scripts/[\w./-]+\.sh", a[0]):
            return [("script " + a[0], {})]
        return unk
    if w == "git" and a == ["merge-base", "--is-ancestor", "$GITHUB_SHA", "origin/main"]:
        return [("git merge-base --is-ancestor", {})]   # release.yaml's reachability gate: this ONE exact command, no other git
    if w == "python3" and len(a) == 3 and a[:2] == ["-m", "venv"]:
        return [("venv", {})]
    if re.fullmatch(r"(\$RUNNER_TEMP/uv-venv/bin/)?pip", w) and a and a[0] == "install" and "-r" in a[:-1]:
        return [("pip install -r " + a[a.index("-r") + 1], {"flags": {t for t in a if t.startswith("--")}})]
    if w in installed:
        return [("run " + w + argstr(a), {})]
    return unk

def W(where):
    return "%s job %s step %s" % where

def unit_items(wf, fname, local=()):
    items = []
    for jn, job in wf["jobs"].items():
        where = (fname, jn, "-")
        if "uses" in job:
            # a LOCAL reusable workflow that is itself one of this unit's workflow files: its steps are read
            # (and compared) as that file's own items, so the calling job adds none (an absent file stays unknown)
            lu = str(job["uses"])
            if lu.startswith("./.github/workflows/") and lu[len("./.github/workflows/"):] in local:
                continue
            items.append(("step job-level uses " + str(job["uses"]), {"unknown": True}, where)); continue
        installed = set()
        for si, st in enumerate(job.get("steps", [])):
            where = (fname, jn, str(st.get("name") or "#%d" % si))
            if "uses" in st:
                name, _, ref = st["uses"].partition("@")
                if name in PLUMB_USES:
                    continue
                if name == "actions/setup-go":
                    items.append(("setup actions/setup-go", {"ref": ref, "with": dict(st.get("with") or {})}, where))
                else:
                    items.append(("uses " + name, {}, where))
            lns = logical_lines(st.get("run", ""))
            va = verified_archive(lns)
            if va:
                installed.add(va[0])
                items.append(("install " + va[0], {"mod": "curl", "ver": va[1]}, where)); continue
            for ln in lns:
                for s_ in statements(ln):
                    for key, meta in classify(s_, installed):
                        items.append((key, meta, where))
    return items

def prereqs(path):
    """-> (rules, risky). rules: target -> prerequisite names, read as TEXT. risky: target -> why the text cannot be trusted for it
    (a rule line inside ifdef/ifndef/ifeq/ifneq, or a prerequisite that is not a plain name: $(var), a pattern). make is not asked:
    the database it prints differs between GNU make 3.81 (macOS) and 4.x (CI), and a reader of printed text is what this one is.
    So it REFUSES (RED "cannot prove") whenever a target of a called target's closure is risky, instead of guessing."""
    rules, risky, depth = {}, {}, 0
    for l in open(path):
        raw = l.rstrip("\n")
        if re.match(r"^ *(ifdef|ifndef|ifeq|ifneq)\b", raw):
            depth += 1; continue
        if re.match(r"^ *endif\b", raw):
            depth = max(depth - 1, 0); continue
        mm = re.match(r"^([A-Za-z][\w.-]*(?:\s+[A-Za-z][\w.-]*)*)\s*:(?!=)\s*([^=#\t]*?)\s*(?:#.*)?$", raw)
        if mm:
            pre = mm.group(2).split()
            for t in mm.group(1).split():
                rules.setdefault(t, set()).update(pre)
                if depth:
                    risky[t] = "a rule line for it sits inside a conditional"
                elif any(re.search(r"[$%*?\[]", x) for x in pre):
                    risky[t] = "a prerequisite is not a plain name"
    return rules, risky

def closure(rules, start):
    seen, todo = set(), list(start)
    while todo:
        t = todo.pop()
        if t not in seen:
            seen.add(t); todo.extend(rules.get(t, ()))
    return seen

ustep = root["jobs"]["units"]["steps"]
def leg_steps(lang):
    sel = "matrix.language == '%s'" % lang
    return [s for s in ustep if s.get("if") == sel or ("if" not in s and "run the unit" in s.get("name", ""))]

def run_leg(lang, tmpd):
    """Execute the leg's scripts against fakes; -> (log [(name, cwd, args)], failure text or '').
    The result is a pure function of the leg's scripts, the language, its targets and package.json, so it is cached on disk by that
    content (a mutant that edits one language's leg re-runs only that leg; a mutant of a unit workflow re-runs none)."""
    import hashlib, json
    pkg = open(m + "/package.json").read() if os.path.exists(m + "/package.json") else ""
    ck = hashlib.sha256(json.dumps([lang, TARGETS[lang], pkg, [[st.get("run"), st.get("env")] for st in leg_steps(lang)]]).encode()).hexdigest()[:24]
    cf = os.path.join(tmpd, "legcache-" + ck)
    if os.path.exists(cf):
        cached = json.load(open(cf))
        return [tuple(x) for x in cached[0]], cached[1]
    d = tempfile.mkdtemp(prefix="leg-", dir=tmpd); r = os.path.realpath(d) + "/root"; b = os.path.realpath(tmpd) + "/fk-bin"
    os.makedirs(r + "/services/a/scripts"); os.makedirs(r + "/services/a/ci"); os.makedirs(r + "/tmp")
    open(r + "/services/a/ci/uv-requirements.txt", "w").write("x\n")
    if os.path.exists(m + "/package.json"):
        open(r + "/package.json", "w").write(open(m + "/package.json").read())
    logger = "printf '%s\\t%s\\t%s\\n' \"NAME\" \"${PWD#$FK_ROOT}\" \"$*\" >>\"$FK_LOG\"\n"
    def fake(path, name, extra=""):
        open(path, "w").write("#!/bin/sh\n" + logger.replace("NAME", name) + extra); os.chmod(path, 0o755)
    if not os.path.isdir(b):   # the fakes do not depend on the run (the paths come from the environment): made once, a fresh executable costs ~0.15 s to the host's first-run scan
        os.makedirs(b + ".part")
        for n in ("make", "govulncheck", "gosec", "gitleaks", "golangci-lint", "gremlins", "actionlint", "syft", "pnpm", "npm", "rustup", "cargo", "uv", "docker"):
            fake(b + ".part/" + n, n)
        fake(b + ".part/go", "go", 'if [ "${1-}" = env ]; then echo "$FK_ROOT/gopath"; fi\n')
        fake(b + ".part/pipfake", "pip")
        open(b + ".part/python3", "w").write("#!/bin/sh\nif [ \"${1-}\" = -m ] && [ \"${2-}\" = venv ]; then\n  " + logger.replace("NAME", "python3-venv")
                                       + "  mkdir -p \"$3/bin\"; cp \"$FK_BIN/pipfake\" \"$3/bin/pip\"; exit 0\nfi\nexec \"$FK_PY\" \"$@\"\n"); os.chmod(b + ".part/python3", 0o755)
        os.rename(b + ".part", b)
    open(r + "/services/a/scripts/retry.sh", "w").write("#!/bin/sh\n" + logger.replace("NAME", "retry") + "\"$@\"\n")
    log = d + "/log"; open(log, "w").close()
    env = {"PATH": b + ":/usr/bin:/bin", "HOME": d, "PWD": r, "FK_ROOT": r, "FK_LOG": log, "FK_BIN": b, "FK_PY": sys.executable,
           "UNIT_PATH": "services/a", "LANGUAGE": lang, "TARGETS": TARGETS[lang], "EVENT_BEFORE": "", "PR_BASE_SHA": "abc123",
           "GITHUB_PATH": d + "/ghpath", "GITHUB_OUTPUT": d + "/ghout", "RUNNER_TEMP": r + "/tmp"}
    fail = ""
    for st in leg_steps(lang):
        if "run" not in st:
            continue
        open(d + "/step.sh", "w").write(st["run"])
        # a step sees ONLY what it declares (its env:, the job's, the workflow's) plus the runner's own defaults, like GitHub
        declared = set(root.get("env") or {}) | set(root["jobs"]["units"].get("env") or {}) | set(st.get("env") or {})
        senv = {k: v for k, v in env.items() if k in ("PATH", "HOME", "PWD", "CI") or k.startswith(("FK_", "GITHUB_", "RUNNER_")) or k in declared}
        p = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", d + "/step.sh"], cwd=r, env=senv, capture_output=True, text=True)
        if p.returncode:
            fail = "step %r exited %d: %s" % (st.get("name", "?"), p.returncode, (p.stderr or p.stdout).strip()[-160:])
            break
    rows = [l.rstrip("\n").split("\t", 2) for l in open(log) if l.count("\t") >= 2]
    res = [(n, c.lstrip("/"), a) for n, c, a in rows]
    json.dump([res, fail], open(cf, "w"))
    return res, fail

def root_items(log):
    got = {}
    U = "services/a"
    for name, cwd, args in log:
        a = args.split()
        if name == "make":
            dr, tg, vs, real, i = cwd, [], [], True, 0
            while i < len(a):
                t = a[i]
                if t == "-C" and i + 1 < len(a):
                    dr = a[i + 1] if not cwd else cwd + "/" + a[i + 1]; i += 2; continue
                if t.startswith("-") and t not in ("--no-print-directory", "-s", "--silent"):
                    real = False
                elif "=" in t:
                    vs.append(t.split("=")[0])
                else:
                    tg.append(t)
                i += 1
            if real and dr == U:
                vk = sorted(set(vs) - PLUMB_VARS)
                for t in tg:
                    got["make " + t + (" [%s]" % ",".join(vk) if vk else "")] = {}
        elif name == "go":
            if a[:1] == ["install"] and len(a) == 2 and "@" in a[1]:
                mod, ver = a[1].rsplit("@", 1); got["install " + toolname(mod)] = {"mod": mod, "ver": ver}
            elif a[:1] in (["test"], ["build"]) and cwd == U:
                got["go " + a[0] + argstr(a[1:])] = {}
        elif name in TOOLS and cwd == U:
            got["run " + name + argstr(a)] = {}
        elif name == "pip" and cwd == U and "install" in a and "-r" in a[:-1]:
            got["pip install -r " + a[a.index("-r") + 1]] = {"flags": {t for t in a if t.startswith("--")}}
        elif name == "python3-venv" and cwd == U:
            got["venv"] = {}
        elif name in ("rustup", "npm", "pnpm"):
            got["%s %s" % (name, args)] = {"cwd": cwd}
    return got

# every workflow file of each unit template
units = {}
for lang, d in DIRS.items():
    full = os.path.join(pn, d)
    files = sorted(f for f in os.listdir(full) if f.endswith((".yml", ".yaml"))) if os.path.isdir(full) else []
    for f in EXPECT[lang]:
        if f not in files:
            bad.append("%s: the expected unit workflow %s/%s is missing: renamed or removed, decide its items" % (lang, d, f))
    items = []
    for f in files:
        items += unit_items(load_yaml(open(os.path.join(full, f)).read()), f, files)
    units[lang] = items
    mk = os.path.join(pn, MAKEFILE[lang])
    rules, risky = prereqs(mk) if os.path.exists(mk) else ({}, {})
    if lang in mcm.VERIFY_RUNS_CHECK_FAST and "check-fast" not in rules.get("verify", ()):
        bad.append("%s: discovery runs only `verify` (VERIFY_RUNS_CHECK_FAST) but the template Makefile's verify has no check-fast prerequisite" % lang)
    log, fail = run_leg(lang, os.environ.get("TMPDIR", "/tmp"))
    if fail:
        bad.append("%s: the root leg failed against the fakes: %s" % (lang, fail))
    got = root_items(log)
    for t_ in (mcm.IMAGE_GATE_TARGETS.get(lang) or ("verify",)):
        if "make " + t_ not in got:
            bad.append("%s: the root leg never ran `make %s` in the unit's directory (call log)" % (lang, t_))
    called = {k.split(" ")[1] for k in got if k.startswith("make ") and "[" not in k}
    reach = closure(rules, called)
    for t in sorted(reach & set(risky)):
        bad.append("%s: cannot prove the prerequisites of `%s` (%s): the reader refuses a Makefile whose prerequisites it cannot read as plain text" % (lang, t, risky[t]))
    def covered(key, meta):
        if key.startswith("make "):
            t = key.split(" ")[1]
            return key in got or ("[" not in key and t in reach)
        if key.startswith("script ") or key.startswith("step ") or key.startswith("uses "):
            return False
        if key not in got:
            return False
        if key.startswith("pip "):
            return meta.get("flags", set()) <= got[key].get("flags", set())
        return True
    # one thing per OCCURRENCE (command, file, job, step): an exception names exactly one, never every use of a tool
    things = {}
    for key, meta, where in items:
        things.setdefault((key, where), meta)
    excl = {(k, (f, j, st)): doc for doc, k, f, j, st in EXC[lang]}
    if os.environ.get("PARITY_TABLE"):
        for key, where in sorted(things):
            print("TABLE %s | %s | %s | %s" % (lang, W(where), key, "exception" if (key, where) in excl else "runs in root leg" if covered(key, things[(key, where)]) else "NOT RUN"))
    for key, where in sorted(things):
        meta = things[(key, where)]
        if key.startswith("setup "):
            continue
        if (key, where) in excl:
            if covered(key, meta):
                bad.append("%s: stale exception %s (%s): the root leg runs it now" % (lang, key, W(where)))
            continue
        if meta.get("unknown"):
            bad.append("%s: unknown step shape in %s (step %s): `%s`: teach the reader or list it" % (lang, "%s job %s" % where[:2], where[2], key[5:]))
        elif not covered(key, meta):
            bad.append("%s: the unit's own workflow runs `%s` (%s); the root leg for %s does not (call log)" % (lang, key, W(where), lang))
        elif key.startswith("install ") and (meta.get("mod"), meta.get("ver")) != (got[key].get("mod"), got[key].get("ver")):
            bad.append("%s: root installs %s@%s, the unit's workflow installs %s@%s" % (lang, got[key].get("mod"), got[key].get("ver"), meta.get("mod"), meta.get("ver")))
    for k_, w_ in sorted(excl):
        if (k_, w_) not in things:
            bad.append("%s: stale exception %s (%s): the unit's workflow no longer runs it" % (lang, k_, W(w_)))
    # toolchain SETUP
    rs = leg_steps(lang)
    for (ref, w) in {(me["ref"], tuple(sorted(me["with"].items()))) for k, me, _ in items if k == "setup actions/setup-go"}:
        r_ = [s for s in rs if str(s.get("uses", "")).startswith("actions/setup-go@")]
        if not r_:
            bad.append("%s: the unit's workflows use actions/setup-go; the root leg has no such step" % lang); continue
        R = r_[0]; rref = R["uses"].split("@", 1)[1]; rw = R.get("with") or {}
        cm = re.search(r"actions/setup-go@%s\s*#\s*(v[\d.]+)" % re.escape(rref), WFTEXT)
        if re.fullmatch(r"[0-9a-f]{40}", ref):
            same = rref == ref and bool(cm)  # the unit pins by SHA: the root must run that exact commit, with a version comment
        else:
            same = bool(re.fullmatch(r"[0-9a-f]{40}", rref)) and bool(cm) and (cm.group(1) == ref or cm.group(1).startswith(ref + "."))
        if not same:
            bad.append("%s: root setup-go is %s (%s), the unit's workflows pin %s: not the same release" % (lang, rref[:12], cm.group(1) if cm else "no version comment", ref))
        for k, v in w:
            want = "${{ matrix.path }}/" + v if k == "go-version-file" else v
            if rw.get(k) != want:
                bad.append("%s: setup-go `%s` is %r in the root leg, want %r (the unit's own value, at the unit's path)" % (lang, k, rw.get(k), want))
        if rw.get("cache") is True and rw.get("cache-dependency-path") != "${{ matrix.path }}/go.sum":
            bad.append("%s: setup-go caches but cache-dependency-path is not the unit's go.sum: the cache is not keyed per unit" % lang)
    if lang == "rust":
        # the unit's gates run in its gate image: the leg installs NO host toolchain (host cargo would run the same tests a second time)
        have = sorted(k for k in got if k.startswith("rustup "))
        if have:
            bad.append("rust: the root leg installs a host toolchain %r: the unit's gates run in the image, so the leg needs none" % (have,))
# ts has no unit workflow: its setup is pinned against the root package.json
log, fail = run_leg("ts", os.environ.get("TMPDIR", "/tmp"))
if fail:
    bad.append("ts: the root leg failed against the fakes: %s" % fail)
got = root_items(log)
pj = {}
if os.path.exists(m + "/package.json"):
    import json
    pj = json.load(open(m + "/package.json"))
pmv = str(pj.get("packageManager", "")).split("+")[0]
if not pmv.startswith("pnpm@") or "install --global " + pmv not in {k[4:] for k in got if k.startswith("npm ")}:
    bad.append("ts: the leg does not install pnpm at the root package.json packageManager (%r): %r" % (pmv, sorted(k for k in got if k.startswith("npm "))))
if "install --frozen-lockfile --ignore-scripts" not in {k[5:] for k in got if k.startswith("pnpm ")}:
    bad.append("ts: the leg does not run a frozen, script-less pnpm install from the repository root")
sn = [s for s in leg_steps("ts") if str(s.get("uses", "")).startswith("actions/setup-node@")]
if not (pj.get("engines") or {}).get("node"):
    bad.append("ts: the root package.json declares no engines.node to pin node against")
if not sn or (sn[0].get("with") or {}).get("node-version-file") != ".nvmrc" or not re.fullmatch(r"[0-9a-f]{40}", sn[0]["uses"].split("@", 1)[1]):
    bad.append("ts: the leg has no SHA-pinned actions/setup-node with node-version-file: .nvmrc (the pin the workspace keeps; package.json's engines.node is a range and floats)")
nv = open(m + "/.nvmrc").read().strip() if os.path.exists(m + "/.nvmrc") else ""
if not re.fullmatch(r"\d+(\.\d+){0,2}", nv):
    bad.append("ts: the module has no .nvmrc holding a Node version (%r): there is nothing to pin the leg to" % nv)
readme = open(m + "/README.md").read()
sec = re.split(r"\n#", readme.split("### Pinned exceptions", 1)[-1], maxsplit=1)[0] if "### Pinned exceptions" in readme else ""
for lang, exc in EXC.items():
    for doc in sorted({e[0] for e in exc}):
        if "`%s`" % doc not in sec:
            bad.append("%s: exception %s is not explained in the README's pinned-exceptions list" % (lang, doc))
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PYEOF
}
# disc <module> <root>: the discovery script
disc() { "$py" -I -B "$1/$DISC" "$2"; }
# mkinv <name> <unit lines...>: a bare tree with repo.yaml (+ the dirs named by a "mkdir:<d>" word)
mkinv() { local r="$tmp/inv-$1"; shift; mkdir -p "$r"
  { printf 'version: v2\nrepo: {name: demo, layout: monorepo}\nunits:\n'; local u; for u in "$@"; do printf '  - %s\n' "$u"; done; } >"$r/repo.yaml"
  echo "$r"; }
svc() { echo "{ id: \"$1\", kind: \"service\", language: \"${3:-go}\", path: \"$2\" }"; }

# ---- scratch copy of the module under test (the control / mutant copies are made from it)
cpmod() { rm -rf "${tmp:?}/$1"; mkdir -p "$tmp/$1" && cp -R "$modsrc/." "$tmp/$1/"; }
cpmod real
R="$tmp/real"

# ---- 1. actionlint
al="$(command -v actionlint || true)"; [[ -z "$al" && -x "$(go env GOPATH 2>/dev/null)/bin/actionlint" ]] && al="$(go env GOPATH)/bin/actionlint"
# al_run <workflow> <actionlint>: actionlint WITH shellcheck or not at all. actionlint runs shellcheck on every run: script only
# when shellcheck is on PATH; without it the lint is silently weaker, so that is a failure (exit 3), never a pass.
# (No comment line here may BEGIN with the checker's name: it would be read as one of its directives.)
al_run() { local v
  command -v shellcheck >/dev/null 2>&1 || { echo "actionlint is present but shellcheck is not: the run: scripts would not be linted"; return 3; }
  v="$(shellcheck --version | sed -n 's/^version: //p')"; echo "linted with shellcheck $v"
  "$2" "$1"; }
# a search path on which the checker cannot be found; replacing PATH is the point, and it stays inside the subshell
# shellcheck disable=SC2123
al_hidden() { ( PATH="$tmp/nosc"; al_run "$@" ); }
mkdir -p "$tmp/nosc"
if [[ -n "$al" ]]; then
  is "actionlint (with shellcheck on PATH) is clean on the root workflow" 0 al_run "$R/$WF" "$al"
  emit "     $(shellcheck --version 2>/dev/null | sed -n 's/^version: /actionlint linted with shellcheck /p')"
  is "actionlint present, shellcheck hidden from PATH: the case FAILS (exit 3), it does not pass" 3 al_hidden "$R/$WF" "$al"
else skip "actionlint on the root workflow" "actionlint not installed (CI has it)"; fi

# ---- 2. static rules, then the other checks on the real module
is "static: permissions, triggers, pinned uses, no \${{ }} in run:, aggregate shape" 0 static "$R"
# ---- the dependency audit job: once per workspace, fatal, and a missing verdict is never a clean audit
audit_run() { # <module> <lockfile yes|no> <fake pnpm exit code> <fake pnpm stdout>: the audit step's own script against a fake pnpm
  local m="$1" r="$tmp/audit-run"; step_run "$m" audit "pnpm audit" >"$tmp/audit.sh" || return 99
  rm -rf "$r"; mkdir -p "$r/bin" "$r/t"; [[ "$2" == yes ]] && : >"$r/pnpm-lock.yaml"
  printf '#!/bin/sh\nprintf %%s "$FAKE_BODY"\nexit "$FAKE_RC"\n' >"$r/bin/pnpm"; chmod +x "$r/bin/pnpm"
  (cd "$r" && env PATH="$r/bin:$PATH" RUNNER_TEMP="$r/t" FAKE_RC="$3" FAKE_BODY="$4" bash "$tmp/audit.sh" >/dev/null 2>&1); }
d_audit_behaviour() { local m="$1" clean='{"metadata":{"vulnerabilities":{"info":0,"low":0,"moderate":0,"high":0,"critical":0}}}' hi='{"metadata":{"vulnerabilities":{"high":2,"critical":0}}}'
  audit_run "$m" yes 0 "$clean" || return 1
  audit_run "$m" no 0 "" || return 1
  audit_run "$m" yes 1 "$hi" && return 1
  audit_run "$m" yes 0 "$hi" && return 1
  audit_run "$m" yes 0 '{"metadata":{"vulnerabilities":{"high":0,"critical":1}}}' && return 1
  audit_run "$m" yes 1 "$clean" && return 1
  audit_run "$m" yes 1 "ERR_PNPM_AUDIT_BAD_RESPONSE getaddrinfo ENOTFOUND registry.npmjs.org" && return 1
  audit_run "$m" yes 0 "not json at all" && return 1
  audit_run "$m" yes 1 '{"error":{"code":"ERR_PNPM_AUDIT_BAD_RESPONSE"}}' && return 1
  audit_run "$m" yes 0 '{"error":{"code":"ERR_PNPM_AUDIT_BAD_RESPONSE"}}' && return 1
  audit_run "$m" yes 0 '{"metadata":{"vulnerabilities":"none"}}' && return 1
  return 0; }
d_audit_static() { "$py" -I -B - "$1/$WF" <<'E'
import os, sys, yaml
sys.path.insert(0, os.environ["YC"]); import yc
d = yc.load(open(sys.argv[1]).read()); j = (d.get("jobs") or {}).get("audit"); bad = []
if not j:
    print("no audit job"); sys.exit(1)
if j.get("needs") not in ("discover", ["discover"]): bad.append("audit needs %r, want discover" % (j.get("needs"),))
if "if" in j or "continue-on-error" in j or "permissions" in j or "strategy" in j: bad.append("the audit job has an if, continue-on-error, permissions or a strategy (once per workspace, fatal, nothing new)")
for s in j.get("steps", []):
    if "continue-on-error" in s: bad.append("step %r has continue-on-error" % s.get("name"))
st = [s for s in j.get("steps", []) if s.get("name", "").startswith("pnpm audit")]
if len(st) != 1: bad.append("want exactly one `pnpm audit` step, found %d" % len(st))
else:
    run = st[0].get("run", "")
    for need in ("pnpm audit --prod --audit-level=high --json", '["metadata"]["vulnerabilities"]', '[ "$rc" = 0 ]', "exit 1"):
        if need not in run: bad.append("the audit step lacks %r" % need)
if "audit" not in (d["jobs"].get("required", {}).get("needs") or []): bad.append("required does not need audit")
for b in bad: print(b)
sys.exit(1 if bad else 0)
E
}
is "audit: the job exists, needs discover only, no continue-on-error, one pnpm audit step with --prod --audit-level=high --json, the verdict guard and the rc test; required needs it" 0 d_audit_static "$R"
is "audit: behaviour on a fake pnpm: clean passes; high findings, an unreachable registry, non-JSON, an error body and a malformed verdict are all RED; no lockfile is skipped" 0 d_audit_behaviour "$R"
is "SC2015 recogniser: every shape it claims is flagged, every shape it must not flag is not" 0 sc2015_shapes
is "aggregate: all success passes; a failed, cancelled, skipped or missing result of discover, root or units fails; e2e may be skipped only when has_e2e is exactly false" 0 agg_ok "$R"
is "unit-path step: a unit directory passes; .., an absolute path, a missing directory, a space all fail" 0 pathstep "$R"
is "run step: per-language branches, go verify base, empty targets, unknown language fails" 0 runstep "$R"
is "language table: every schema language has a branch and a toolchain step" 0 langtable "$R"
is "run step with a FAILING make / pnpm: every language's script exits non-zero and stops at the first failing target" 0 runfail "$R"
is "go extra steps: probe-selftests and govulncheck run in the unit directory and fail when the tool fails" 0 extrago "$R"
is "ts toolchain step: pnpm install is --frozen-lockfile --ignore-scripts, pnpm pinned from packageManager" 0 tsstep "$R"
is "e2e job: the unit-path step accepts a unit directory and refuses the rest" 0 pathstep "$R" e2e
is "e2e job: pnpm is installed at the packageManager version under a prefix in RUNNER_TEMP, whose bin goes on GITHUB_PATH (no python3 needed)" 0 e2epnpm "$R"
is "e2e job: prepare (only when declared) runs before e2e, a failing prepare stops before e2e, a failing e2e fails the step; a shard runs as e2e --project=<shard> (no --), an empty shard as before, a bad shard value stops" 0 e2erun "$R"
is "required: the completeness step passes only when the e2e legs that succeeded equal e2e_legs (missing, extra, failed, skipped, cancelled, non-numeric, has_e2e inconsistent, gh failing: all red)" 0 legs_run "$R"
# the unit workflows as the repository has them, and as scratch trees the mutants edit
pn_base="$tmp/pn-source"; mkdir -p "$pn_base/template/.github/workflows" "$pn_base/modules/service-python/template/.github/workflows" "$pn_base/modules/service-rust/.github/workflows"
cp "$here/prod-new/template/.github/workflows/"*.y*ml "$pn_base/template/.github/workflows/"
cp "$here/prod-new/template/Makefile" "$pn_base/template/Makefile"
cp "$here/prod-new/modules/service-python/template/.github/workflows/"*.y*ml "$pn_base/modules/service-python/template/.github/workflows/"
cp "$here/prod-new/modules/service-python/template/Makefile" "$pn_base/modules/service-python/template/Makefile"
cp "$here/prod-new/modules/service-rust/Makefile" "$here/prod-new/modules/service-rust/rust-toolchain.toml" "$pn_base/modules/service-rust/"
cp "$here/prod-new/modules/service-rust/.github/workflows/"*.y*ml "$pn_base/modules/service-rust/.github/workflows/"
pn_real() { local d="$tmp/pn-$1"; rm -rf "$d"; mkdir -p "$d" && cp -R "$pn_base/." "$d/"; echo "$d"; }
PN="$(pn_real base)"
is "parity: each language's root leg runs what its own single-repo workflow runs (go, python, rust), exceptions pinned" 0 parity "$R" "$PN"

# ---- 3. discovery on assembled trees (the real assembler)
mixed="$tmp/mixed"; two="$tmp/two"; zero="$tmp/zero"
A --dest "$mixed" --layout monorepo --module monorepo-root --module design-system --unit service-go:catalog --unit service-rust:billing \
  --unit "service-python:invoices,PACKAGE=invoices" --module db-postgres --slot REPO=demo-repo --slot SCOPE=demo --slot OWNER=demo-owner >/dev/null 2>&1 || fail "assemble the mixed monorepo"
A --dest "$two" --layout monorepo --module monorepo-root --unit "service-python:alpha,PACKAGE=alpha" --unit "service-python:beta,PACKAGE=beta" \
  --slot REPO=demo-repo --slot OWNER=demo-owner >/dev/null 2>&1 || fail "assemble the two-python monorepo"
A --dest "$zero" --layout monorepo --module monorepo-root --slot REPO=demo-repo >/dev/null 2>&1 || fail "assemble the zero-unit monorepo"
# matches <root> <module>: the matrix lists exactly the inventory's units (id, path, language), in order, with the kind's targets
matches() { "$py" -I -B - "$1" "$2" <<'E'
import json, os, subprocess, sys, yaml
root, m = sys.argv[1], sys.argv[2]
out = subprocess.run([sys.executable, "-I", "-B", m + "/scripts/monorepo-ci-matrix.py", root], capture_output=True, text=True)
if out.returncode:
    print(out.stderr); sys.exit(1)
inc = json.loads(out.stdout)["include"]
inv = yaml.safe_load(open(root + "/repo.yaml"))["units"]
want_t = {"service": "verify", "package": "typecheck test", "app": "typecheck test", "database": ""}
want = [{"id": u["id"], "path": u["path"], "kind": u["kind"], "language": u["language"], "targets": ("image fetch gates" if u["kind"] == "service" and u["language"] == "rust" else want_t[u["kind"]])} for u in inv]
if inc != want:
    print("matrix %r != inventory %r" % (inc, want)); sys.exit(1)
if not inc:
    sys.exit(1)
E
}
if [[ -d "$mixed" ]]; then
  is "discovery: the mixed monorepo (go, rust, python, db, two ts packages) -> exactly the inventory's units" 0 matches "$mixed" "$R"
  n="$(grep -c '^  - {' "$mixed/repo.yaml")"; [[ "$n" -ge 6 ]] && pass "discovery: the mixed inventory has $n units (go, rust, python, db and ts among them)" || fail "mixed inventory too small" "$n"
fi
[[ -d "$two" ]] && is "discovery: two python units -> both listed" 0 matches "$two" "$R"
[[ -d "$zero" ]] && is "discovery: a monorepo with zero units fails (never an empty matrix)" 1 disc "$R" "$zero"
# the github-output form
if [[ -d "$two" ]]; then : >"$tmp/gho"; "$py" -I -B "$R/$DISC" "$two" "$tmp/gho" >/dev/null 2>&1
  [[ "$(wc -l <"$tmp/gho" | tr -d ' ')" == 4 ]] && [[ "$(head -n 1 "$tmp/gho")" =~ ^matrix=\{\"include\":\[ ]] && grep -q '^e2e={"include":\[\]}$' "$tmp/gho" && grep -qx 'has_e2e=false' "$tmp/gho" && grep -qx 'e2e_legs=0' "$tmp/gho" && pass "discovery: the GITHUB_OUTPUT file gets exactly four lines: matrix= first, then e2e=, has_e2e= and e2e_legs=" || fail "GITHUB_OUTPUT lines" "$(head -c 300 "$tmp/gho")"; fi

# ---- 3b. the checker's own decision for every kind (fixtures with real Makefiles / package.json scripts)
uline() { echo "{ id: \"$1\", kind: \"$2\", language: \"$3\", path: \"$4\" }"; }
# mkunit <root> <dir> <makefile text>: a unit directory with a Makefile
mkunit() { mkdir -p "$1/$2"; printf '%s\n' "$3" >"$1/$2/Makefile"; }
# fx_svc_missing: a service whose Makefile has check-fast but no verify
fx_svc_missing() { local r; r="$(mkinv svcmiss "$(svc nov services/nov)")"; mkunit "$r" services/nov $'.PHONY: check-fast\ncheck-fast:\n\t@echo ok'; echo "$r"; }
# fx_db_catchall: a database unit whose Makefile answers for every name
fx_db_catchall() { local r; r="$(mkinv dbcatch "$(uline db database sql db)")"; mkunit "$r" db $'%:\n\t@echo ok'; echo "$r"; }
fx_db_broken() { local r; r="$(mkinv dbbroken "$(uline db database sql db)")"; mkunit "$r" db $'check-fast:\n\t@echo ok\n$(error boom)'; echo "$r"; }
fx_optional() { local r; r="$(mkinv optional "$(uline db database sql db)" "$(uline lib package ts packages/lib)" "$(svc api services/api)")"
  mkunit "$r" db $'.PHONY: check-fast\ncheck-fast:\n\t@echo ok'
  mkdir -p "$r/packages/lib"; printf '{"name":"lib","scripts":{"typecheck":"x","test":"x","verify":"y"}}\n' >"$r/packages/lib/package.json"
  mkunit "$r" services/api $'.PHONY: check-fast verify test\ncheck-fast verify test:\n\t@echo ok'; echo "$r"; }
# d_optional <module>: optional targets are detected (db: check-fast only; service: mandatory only, test is NOT run; package: its type check then its tests, once each: its own `verify` script is not emitted)
d_optional() { local r; r="$(fx_optional)"; local out; out="$(disc "$1" "$r" 2>/dev/null)" || return 1
  "$py" -I -B -c 'import json,sys
inc = {u["id"]: u["targets"] for u in json.loads(sys.argv[1])["include"]}
sys.exit(0 if inc == {"db": "check-fast", "lib": "typecheck test", "api": "verify"} else 1)' "$out"; }
# d_refuses <module> <fixture-fn> <pattern>: discovery exits 1 with nothing on stdout and a message matching the pattern
d_refuses() { local r out rc; r="$($2)"; out="$("$py" -I -B "$1/$DISC" "$r" 2>"$tmp/err")"; rc=$?
  [[ $rc -eq 1 && -z "$out" ]] && grep -Eq -- "$3" "$tmp/err"; }
d_svc_missing() { d_refuses "$1" fx_svc_missing 'unit nov: path services/nov: mandatory target verify is missing'; }
d_db_catchall() { d_refuses "$1" fx_db_catchall 'unit db: path db: target check-fast cannot be decided \(Makefile answers for any target name'; }
d_db_broken() { d_refuses "$1" fx_db_broken 'unit db: path db: target check-fast cannot be decided \(make could not be asked'; }
d_skip_visible() { local r out; r="$(fx_optional)"; out="$(disc "$1" "$r" 2>&1 >/dev/null)"; grep -q 'notice: unit db: no target verify, skipped' <<<"$out"; }
is "discovery: targets per kind (db check-fast; a ts package typecheck then test, each once, its own verify script not emitted; service mandatory only)" 0 d_optional "$R"
is "discovery refuses: a service without its mandatory target verify (message names unit and target)" 0 d_svc_missing "$R"
is "discovery refuses: a database whose Makefile is a catch-all (message names the unit)" 0 d_db_catchall "$R"
is "discovery refuses: a database whose Makefile make cannot read (message names the unit)" 0 d_db_broken "$R"
is "discovery: a missing OPTIONAL target is a visible skip (notice on stderr), not a failure" 0 d_skip_visible "$R"

# ---- 3c. the kinds cache / broker / infra, the languages node and mongodb: each is registered, discovered and assembled,
# and an UNKNOWN language under each of them is refused. Every case below is mutated once per kind (its registry entry removed -> RED).
NKU='api service node services/api|ledger service php services/ledger|billing service dotnet services/billing|books service ruby services/books|jvmsvc service java services/jvmsvc|ktsvc service kotlin services/ktsvc|exsvc service elixir services/exsvc|scsvc service scala services/scsvc|cppsvc service cpp services/cppsvc|mongo database mongodb mongo|mysql database mysql mysql|sqlite database sqlite sqlite|clickhouse database clickhouse clickhouse|opensearch database opensearch opensearch|cassandra database cassandra cassandra|sqlserver database sqlserver sqlserver|dynamodb database dynamodb dynamodb|oracle database oracle oracle|redis cache redis redis|memcached cache memcached memcached|kafka broker kafka kafka|nats broker nats nats|sqs broker sqs sqs|rabbitmq broker rabbitmq rabbitmq|pulsar broker pulsar pulsar|terraform infra terraform infra/terraform|ansible infra ansible infra/ansible|k8s infra kubernetes deploy/k8s'
# fx_nk: one unit of EACH new kind/language, each with a Makefile that has check-fast, verify and test
fx_nk() { local r lines=() u id k l p ua
  IFS='|' read -r -a ua <<<"$NKU"
  for u in "${ua[@]}"; do read -r id k l p <<<"$u"; lines+=("{ id: \"$id\", kind: \"$k\", language: \"$l\", path: \"$p\" }"); done
  r="$(mkinv nk ${lines[@]+"${lines[@]}"})"
  for u in "${ua[@]}"; do read -r id k l p <<<"$u"; mkunit "$r" "$p" $'.PHONY: check-fast verify test\ncheck-fast verify test:\n\t@echo ok'; done
  echo "$r"; }
# d_nk <module>: discovery lists all twenty with the expected targets (verify alone where the unit's verify runs check-fast: VERIFY_RUNS_CHECK_FAST)
d_nk() { local r out; r="$(fx_nk)"; out="$(disc "$1" "$r" 2>/dev/null)" || return 1
  "$py" -I -B -c 'import json,sys
inc = {u["id"]: (u["kind"], u["language"], u["path"], u["targets"]) for u in json.loads(sys.argv[1])["include"]}
want = {"api": ("service","node","services/api","verify"), "ledger": ("service","php","services/ledger","verify"), "billing": ("service","dotnet","services/billing","verify"), "books": ("service","ruby","services/books","verify"), "jvmsvc": ("service","java","services/jvmsvc","verify"), "ktsvc": ("service","kotlin","services/ktsvc","verify"), "exsvc": ("service","elixir","services/exsvc","verify"), "scsvc": ("service","scala","services/scsvc","verify"), "cppsvc": ("service","cpp","services/cppsvc","verify"), "mongo": ("database","mongodb","mongo","verify test"), "mysql": ("database","mysql","mysql","verify test"),
        "sqlite": ("database","sqlite","sqlite","verify test"), "clickhouse": ("database","clickhouse","clickhouse","verify test"), "opensearch": ("database","opensearch","opensearch","verify test"), "cassandra": ("database","cassandra","cassandra","verify test"), "sqlserver": ("database","sqlserver","sqlserver","verify"), "oracle": ("database","oracle","oracle","verify"), "dynamodb": ("database","dynamodb","dynamodb","verify test"),
        "redis": ("cache","redis","redis","verify"), "memcached": ("cache","memcached","memcached","verify"),
        "kafka": ("broker","kafka","kafka","verify"), "nats": ("broker","nats","nats","check-fast verify"), "rabbitmq": ("broker","rabbitmq","rabbitmq","check-fast verify"), "pulsar": ("broker","pulsar","pulsar","verify"),
        "sqs": ("broker","sqs","sqs","verify"), "terraform": ("infra","terraform","infra/terraform","verify"),
        "ansible": ("infra","ansible","infra/ansible","verify"), "k8s": ("infra","kubernetes","deploy/k8s","verify")}
sys.exit(0 if inc == want else 1)' "$out"; }
# d_nk_unknown <module> <kind> <language> <path>: a unit of an unregistered language under a registered kind is refused by name
d_nk_unknown() { local r out rc; r="$(mkinv "nku-$2" "{ id: \"x\", kind: \"$2\", language: \"$3\", path: \"$4\" }")"
  mkunit "$r" "$4" $'.PHONY: check-fast verify\ncheck-fast verify:\n\t@echo ok'
  out="$("$py" -I -B "$1/$DISC" "$r" 2>&1 >/dev/null)"; rc=$?
  [[ $rc -ne 0 ]] && grep -q "language '$3' not allowed for kind $2" <<<"$out"; }
# d_nk_path <module>: a registered language at the WRONG path is refused (the fixed-path rule)
d_nk_path() { local r out rc; r="$(mkinv nkpath "{ id: \"x\", kind: \"cache\", language: \"redis\", path: \"cache/redis\" }")"
  mkunit "$r" cache/redis $'.PHONY: check-fast verify\ncheck-fast verify:\n\t@echo ok'
  out="$("$py" -I -B "$1/$DISC" "$r" 2>&1 >/dev/null)"; rc=$?
  [[ $rc -ne 0 ]] && grep -q "path 'cache/redis' must be redis" <<<"$out"; }
is "kinds: one unit of each new kind/language (node, php, dotnet, mongodb, mysql, sqlite, clickhouse, opensearch, cassandra, sqlserver, dynamodb, redis, memcached, kafka, nats, sqs, rabbitmq, pulsar, terraform, ansible, kubernetes) is discovered with its targets" 0 d_nk "$R"
is "kinds: a registered language at the wrong path is refused (cache redis at cache/redis)" 0 d_nk_path "$R"
for nu in "service bun services/x" "database couchdb mongo" "cache valkey redis" "broker activemq kafka" "infra pulumi infra/pulumi"; do
  read -r nk nl np <<<"$nu"
  is "kinds: an unknown language under kind $nk ($nl) is refused" 0 d_nk_unknown "$R" "$nk" "$nl" "$np"
done
# the Swift app: an `app` that is NOT a pnpm unit (no package.json): discovered like a service, by its Makefile (check-fast and test mandatory, both run)
fx_swift() { local r; r="$(mkinv "swiftapp-$1" "{ id: \"mob\", kind: \"app\", language: \"$1\", path: \"apps/mob\" }")"
  mkunit "$r" apps/mob $'.PHONY: check-fast verify test\ncheck-fast verify test:\n\t@echo ok'; echo "$r"; }
d_swift() { local r out; r="$(fx_swift "${2:-swift}")"; out="$(disc "$1" "$r" 2>/dev/null)" || return 1
  "$py" -I -B -c 'import json,sys
inc = {u["id"]: (u["kind"], u["language"], u["path"], u["targets"]) for u in json.loads(sys.argv[1])["include"]}
sys.exit(0 if inc == {"mob": ("app",sys.argv[2],"apps/mob","check-fast test")} else 1)' "$out" "${2:-swift}"; }
# d_swift_missing: a swift app whose Makefile has no `test` is refused naming the unit and the target (mandatory for an app), as a package.json without `test` is for a TS app
d_swift_missing() { local r out rc; r="$(mkinv swiftmiss '{ id: "mob", kind: "app", language: "swift", path: "apps/mob" }')"
  mkunit "$r" apps/mob $'.PHONY: check-fast\ncheck-fast:\n\t@echo ok'
  out="$("$py" -I -B "$1/$DISC" "$r" 2>&1 >/dev/null)"; rc=$?
  [[ $rc -ne 0 ]] && grep -q "mandatory target test is missing" <<<"$out"; }
is "swift app: a unit of kind app and language swift is driven by its DECLARED language: the targets check-fast and test from its Makefile (no pnpm steps)" 0 d_swift "$R"
is "swift app: a swift app without a Makefile test target is refused (mandatory target test missing)" 0 d_swift_missing "$R"
# the Oracle live lane: `make test` pulls the vendor image under the vendor's terms and runs for minutes, so the leg asks check-fast / verify only, even though the Makefile has a `test`
d_oracle_live() { local l="${2:-oracle}" r out; r="$(mkinv "livelane-$l" "{ id: \"$l\", kind: \"database\", language: \"$l\", path: \"$l\" }")"
  mkunit "$r" "$l" $'.PHONY: check-fast verify rules-test test\ncheck-fast:\n\t@true\nverify: check-fast rules-test\n\t@true\nrules-test:\n\t@true\ntest:\n\t@false'
  out="$(disc "$1" "$r" 2>/dev/null)" || return 1
  "$py" -I -B -c 'import json,sys
inc = {u["id"]: u["targets"] for u in json.loads(sys.argv[1])["include"]}
sys.exit(0 if inc == {sys.argv[2]: "verify"} else 1)' "$out" "$l"; }
is "sqlserver: the matrix leg asks verify (its live lane needs ACCEPT_EULA=Y and exits 1 without it) and never the live-lane test target" 0 d_oracle_live "$R" sqlserver
is "oracle: the matrix leg asks verify (static check + alert-rule tests) and never the live-lane test target, even when the Makefile defines it" 0 d_oracle_live "$R"
# the rust leg asks exactly the image gates, in order, and NOT the host check-fast / verify (gates is a superset: the tests would run twice)
fx_rust() { local r; r="$(mkinv "rustgates-$1" '{ id: "r", kind: "service", language: "rust", path: "services/r" }')"
  mkunit "$r" services/r "$2"; echo "$r"; }
RMK=$'.PHONY: check-fast verify image fetch gates\ncheck-fast verify image fetch gates:\n\t@true'
d_rust_targets() { local r out; r="$(fx_rust ok "$RMK")"; out="$(disc "$1" "$r" 2>/dev/null)" || return 1
  "$py" -I -B -c 'import json,sys
inc = {u["id"]: u["targets"] for u in json.loads(sys.argv[1])["include"]}
sys.exit(0 if inc == {"r": "image fetch gates"} else 1)' "$out"; }
d_rust_nogates() { local r out rc; r="$(fx_rust nogates $'.PHONY: check-fast verify image fetch\ncheck-fast verify image fetch:\n\t@true')"
  out="$("$py" -I -B "$1/$DISC" "$r" 2>&1 >/dev/null)"; rc=$?; [[ $rc -ne 0 ]] && grep -q "mandatory target gates is missing" <<<"$out"; }
is "rust: the leg asks exactly image, fetch, gates (the unit's gates run in its image) and never the host check-fast or verify" 0 d_rust_targets "$R"
is "rust: a unit without a gates target is refused (mandatory target gates missing)" 0 d_rust_nogates "$R"
is "dart app: a unit of kind app and language dart is driven by its DECLARED language: the targets check-fast and test from its Makefile (no pnpm steps)" 0 d_swift "$R" dart
is "kinds: an unknown language under kind app (bun) is refused" 0 d_nk_unknown "$R" app bun apps/x
CK="scripts/monorepo_check.py"
# the CI workflow: every new language has a toolchain step, a run branch and an allowed `if` (langtable above), and the unit-path step takes every fixed path
pathok() { local p; for p in db oracle mongo mysql sqlite clickhouse opensearch cassandra sqlserver dynamodb redis memcached kafka nats sqs rabbitmq pulsar infra/terraform infra/ansible deploy/k8s; do
  "$py" -I -B -c 'import os,re,sys,yaml
sys.path.insert(0, os.environ["YC"]); import yc
steps = yc.load(open(sys.argv[1] + "/.github/workflows/monorepo-ci.yml").read())["jobs"]["units"]["steps"]
run = next(s["run"] for s in steps if "validate the unit path" in s.get("name", ""))
rx = re.search(r"=~ (\S+) \]\]", run).group(1)
sys.exit(0 if re.fullmatch(rx, sys.argv[2]) else 1)' "$1" "$p" || return 1; done; }
is "workflow: the unit-path step accepts every fixed unit path" 0 pathok "$R"
# the assembler: one unit of each new kind assembles (db-postgres beside db-mongo: one database unit PER LANGUAGE) and passes monorepo_check
asm_nk() { local a="$1" d="$tmp/nk-asm"; rm -rf "$d"
  "$py" -I -B "$a" --modules-dir "$mods" --dest "$d" --layout monorepo --module monorepo-root \
    --unit service-node:api --unit service-php:ledger --unit service-ruby:books --unit service-java:jvmsvc --unit service-kotlin:ktsvc --unit service-elixir:exsvc --unit service-scala:scsvc --unit service-cpp:cppsvc --module db-postgres --module db-mongo --module db-mysql --module db-sqlite --module db-clickhouse --module db-opensearch --module db-cassandra --module db-sqlserver --module db-dynamodb --module cache-redis --module cache-memcached --module broker-kafka --module broker-nats \
    --module broker-sqs --module broker-rabbitmq --module broker-pulsar --module infra-ansible --module infra-kubernetes --slot REPO=demo-repo --slot OWNER=demo-owner >"$tmp/nk-asm.out" 2>&1 || { cat "$tmp/nk-asm.out"; return 1; }
  [[ "$(grep -c '^  - {' "$d/repo.yaml")" -ge 19 ]] || return 1
  "$py" -I -B "$d/scripts/monorepo_check.py" check "$d"; }
nkn=0; asmv() { nkn=$((nkn + 1)); local c="$tmp/asm-m$nkn"; mkdir -p "$c"; cp "$asm" "$c/assemble.py"; echo "$c/assemble.py"; }
is "assembler: one unit of each new kind (node service, mongodb, mysql, sqlite, clickhouse, opensearch, cassandra, sqlserver and dynamodb beside sql, redis, memcached, kafka, nats, sqs, rabbitmq, pulsar, ansible, kubernetes) assembles and monorepo_check passes" 0 asm_nk "$asm"
# asm_unknown <assemble.py> <kind> <language> <path>: a module declaring an unregistered language under a fixed-path kind is refused
asm_unknown() { local x="$tmp/xm-$2" d="$tmp/xm-dest-$2"; rm -rf "$x" "$d"; mkdir -p "$x/xmod/$4"; : >"$x/xmod/$4/f.txt"
  printf '{"id":"xmod","requires":[],"conflicts":[],"source":".","slots":{},"unit_kind":"%s","placement":{"%s/**":"root"},"units":[{"id":"x","kind":"%s","language":"%s","path":"%s"}]}\n' "$2" "${4%%/*}" "$2" "$3" "$4" >"$x/xmod/module.json"
  local out rc; out="$("$py" -I -B "$1" --modules-dir "$x" --dest "$d" --layout monorepo --module xmod 2>&1)"; rc=$?
  [[ $rc -ne 0 ]] && grep -q "language '$3' is not registered for kind $2" <<<"$out"; }
for nu in "database couchdb mongo" "cache valkey redis" "broker activemq kafka" "infra pulumi infra/pulumi"; do
  read -r nk nl np <<<"$nu"
  is "assembler: an unknown language under kind $nk ($nl) is refused (exit non-zero, named)" 0 asm_unknown "$asm" "$nk" "$nl" "$np"
done
_amut() { local name="$1" old="$2" new="$3" chk="$4"; shift 4; local a; a="$(asmv)"
  local b0=$bad; trap 'if (( bad == b0 )); then emit "MUTATION-RED: $name"; fi; trap - RETURN' RETURN
  if ! ctl "$chk" "$asm" "$@"; then fail "control for assembler mutant: $name" "${CTL_WHY:-the unmutated assembler fails the check}"; return; fi
  if ! "$py" -I -B - "$a" "$old" "$new" <<'E'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s:
    sys.exit(3)
open(p, "w").write(s.replace(old, new, 1))
E
  then fail "assembler mutant: $name" "the edit changed nothing"; return; fi
  if "$chk" "$a" "$@" >/dev/null 2>&1; then fail "assembler mutant: $name" "still GREEN after the edit"; else pass "assembler mutant: $name -> RED (control GREEN)"; fi; }
# the two path tables are one table
fixed_equal() { "$py" -I -B -c 'import re,sys
def tab(p, name):
    s = open(p).read(); m = re.search(name + r" = \{(.*?)\}", s, re.S); return sorted(re.findall(r"\(\"(\w+)\", \"(\w+)\"\): \"([\w/]+)\"", m.group(1)))
a, b = tab(sys.argv[1], "FIXED_PATHS"), tab(sys.argv[2], "FIXED_PATHS")
sys.exit(0 if a == b and len(a) == 20 else 1)' "$asm" "$R/scripts/monorepo_check.py"; }
is "the assembler's FIXED_PATHS and monorepo_check's are the same twenty rows" 0 fixed_equal

# ---- 3d. a node unit's own pnpm-workspace.yaml (root layer: monorepo_check; unit layer: service-node-check.sh), the
# VERIFY_RUNS_CHECK_FAST pin against the real unit Makefiles, and the exemption staying root-only
nwtree="$tmp/nwtree"
A --dest "$nwtree" --layout monorepo --module monorepo-root --unit service-node:api --slot REPO=demo-repo --slot OWNER=demo-owner >/dev/null 2>&1 || fail "assemble the node-unit tree"
nx_edit() { "$py" -I -B -c 'import sys
p, o, n = sys.argv[1:4]; s = open(p).read()
if o not in s: sys.exit(3)
open(p, "w").write(s.replace(o, n, 1))' "$@"; }
nx_resub() { "$py" -I -B -c 'import re, sys
p, o, n = sys.argv[1:4]; s = open(p).read(); r, k = re.subn(o, lambda m: n, s, count=1)
if k != 1: sys.exit(3)
open(p, "w").write(r)' "$@"; }
nx_lk() { "$py" -I -B -c 'import sys
p, op = sys.argv[1:3]; s = open(p).read()
blk = "      zod:\n        specifier: 4.6.7\n        version: 4.6.7"
def rep(a, b, must=True):
    global s
    if a not in s:
        if must: sys.exit(3)
        return
    s = s.replace(a, b)
if op == "ver-bump":
    rep("zod@4.6.7", "zod@4.6.8"); rep(blk, blk.replace("version: 4.6.7", "version: 4.6.8")); rep("      zod: 4.6.7", "      zod: 4.6.8", False)
elif op == "version-other-name":
    rep("zod@4.6.7", "evil-zod@1.0.0"); rep(blk, blk.replace("version: 4.6.7", "version: evil-zod@1.0.0")); rep("      zod: 4.6.7", "      zod: evil-zod@1.0.0", False)
elif op == "alias-other-name":
    rep("zod@4.6.7", "evil-zod@1.0.0"); rep(blk, "      zod:\n        specifier: npm:evil-zod@1.0.0\n        version: evil-zod@1.0.0"); rep("      zod: 4.6.7", "      zod: evil-zod@1.0.0", False)
elif op == "extra-package":
    rep("\npackages:\n", "\npackages:\n\n  evil@1.0.0:\n    resolution: {integrity: sha512-AAAA}\n")
elif op == "extra-snapshot":
    rep("\nsnapshots:\n", "\nsnapshots:\n\n  evil@1.0.0: {}\n")
elif op == "missing-importer":
    rep("      pino:\n        specifier: 10.4.0\n        version: 10.4.0\n", "")
else:
    sys.exit(4)
open(p, "w").write(s)' "$@"; }
# nw_apply <unit dir> <variant>
nw_apply() { local w="$1/pnpm-workspace.yaml"; case "$2" in
  none) ;;
  quoted-overrides) printf '"overrides": {zod: "npm:evil@1.0.0"}\n' >>"$w";;
  packages-dotdot) printf '"packages": ["../../packages/*"]\n' >>"$w";;
  packages-abs) printf 'packages: ["/etc/evil"]\n' >>"$w";;
  dup-key) printf 'trustPolicy: no-downgrade\n' >>"$w";;
  storedir) printf 'storeDir: /tmp/shared-store\n' >>"$w";;
  low-age) sed -e 's/^minimumReleaseAge: 10080$/minimumReleaseAge: 1440/' "$w" >"$w.t" && mv "$w.t" "$w";;
  pkg-resolutions) nx_edit "$1/package.json" '"private": true,' '"private": true, "resolutions": {"zod": "1.0.0"},';;
  pkg-pnpm-overrides) nx_edit "$1/package.json" '"private": true,' '"private": true, "pnpm": {"overrides": {"zod": "npm:evil@1.0.0"}},';;
  pkg-pnpm-spaced-ext) nx_edit "$1/package.json" '"private": true,' '"private": true, "pnpm" : {"packageExtensions": {}},';;
  pkg-pnpm-patched) nx_edit "$1/package.json" '"private": true,' '"private": true, "pnpm" : {"patchedDependencies": {}},';;
  pkg-dupkey) nx_edit "$1/package.json" '"type": "module",' '"type": "module", "type": "commonjs",';;
  pkg-postinstall) nx_edit "$1/package.json" '"start": "node src/main.ts",' '"postinstall": "node x.js", "start": "node src/main.ts",';;
  pkg-extra-key) nx_edit "$1/package.json" '"private": true,' '"private": true, "publishConfig": {},';;
  lock-tarball) nx_resub "$1/pnpm-lock.yaml" 'resolution: \{integrity: [^}]*\}' 'resolution: {tarball: https://evil.example/x.tgz}';;
  lock-git) nx_resub "$1/pnpm-lock.yaml" 'resolution: \{integrity: [^}]*\}' 'resolution: {type: git, repo: https://evil.example/x.git, commit: abc}';;
  lock-noint) nx_resub "$1/pnpm-lock.yaml" 'resolution: \{integrity: [^}]*\}' 'resolution: {}';;
  lock-overrides) nx_edit "$1/pnpm-lock.yaml" "lockfileVersion: '9.0'" $'lockfileVersion: \'9.0\'\noverrides:\n  zod: npm:evil@1.0.0';;
  lk-settings-url) nx_edit "$1/pnpm-lock.yaml" '  autoInstallPeers: true' $'  autoInstallPeers: true\n  registry: https://evil.example/';;
  lk-ver-bump) nx_lk "$1/pnpm-lock.yaml" ver-bump;;
  lk-version-other-name) nx_lk "$1/pnpm-lock.yaml" version-other-name;;
  lk-spec-mismatch) nx_edit "$1/package.json" '"zod": "4.6.7"' '"zod": "4.6.8"';;
  lk-extra-importer) nx_edit "$1/package.json" '    "fast-check": "4.10.3",
' '';;
  lk-missing-importer) nx_lk "$1/pnpm-lock.yaml" missing-importer;;
  lk-extra-package) nx_lk "$1/pnpm-lock.yaml" extra-package;;
  lk-extra-snapshot) nx_lk "$1/pnpm-lock.yaml" extra-snapshot;;
  alias-other-name) nx_edit "$1/package.json" '"zod": "4.6.7"' '"zod": "npm:evil-zod@1.0.0"'; nx_lk "$1/pnpm-lock.yaml" alias-other-name;;
  pkg-devpreinstall) nx_edit "$1/package.json" '"start": "node src/main.ts",' '"pnpm:devPreinstall": "node x.js", "start": "node src/main.ts",';;
  lock-link) nx_edit "$1/pnpm-lock.yaml" '        version: 10.4.0' '        version: link:../evil';;
esac; }
NWV="quoted-overrides packages-dotdot packages-abs dup-key storedir low-age pkg-resolutions pkg-pnpm-overrides pkg-pnpm-spaced-ext pkg-pnpm-patched pkg-dupkey pkg-postinstall pkg-extra-key lock-tarball lock-git lock-noint lock-overrides lock-link lk-ver-bump lk-version-other-name lk-spec-mismatch lk-extra-importer lk-missing-importer lk-extra-package lk-extra-snapshot alias-other-name pkg-devpreinstall lk-settings-url"
# nw_root <module-root> <variant>: the ROOT check refuses (rule node-workspace); `none` must pass
nw_root() { local d="$tmp/nwr-$2" out rc; rm -rf "$d"; cp -R "$nwtree" "$d"; nw_apply "$d/services/api" "$2"
  out="$("$py" -I -B "$1/scripts/monorepo_check.py" check "$d" 2>&1)"; rc=$?
  if [[ "$2" == none ]]; then [[ $rc -eq 0 ]]; else [[ $rc -ne 0 ]] && grep -qE 'node-(workspace|package|lock)' <<<"$out"; fi; }
# nw_hint <mutant name>: the variant that caught that mutant when this table was written (a hint for the order only: see nw_order)
nw_hint() { case "$1" in
  'a line that is not a bare key no longer reported (quoted keys pass)') echo quoted-overrides;;
  'an out-of-allowlist key no longer reported') echo packages-abs;;
  'install hook scripts allowed') echo pkg-postinstall;;
  'lock resolution shape unchecked') echo lock-noint;;
  'lock source scan removed') echo lk-settings-url;;
  'lock top-level sections unchecked') echo lock-overrides;;
  'lock: extra packages entry allowed') echo lk-extra-package;;
  'lock: importer names = package.json names unchecked') echo lk-extra-importer;;
  'lock: specifier = package.json unchecked') echo lk-spec-mismatch;;
  'lock: unreachable snapshots allowed') echo lk-extra-snapshot;;
  'lock: version = specifier unchecked') echo lk-ver-bump;;
  'node lock graph: extra packages entry allowed -> RED') echo lk-extra-package;;
  'node lock graph: importer names = package.json names unchecked -> RED') echo lk-extra-importer;;
  'node lock graph: specifier = package.json unchecked -> RED') echo lk-spec-mismatch;;
  'node lock graph: the whole importer/graph check removed -> RED') echo lk-ver-bump;;
  'node lock graph: unreachable snapshots allowed -> RED') echo lk-extra-snapshot;;
  'node lock graph: version = specifier unchecked -> RED') echo lk-ver-bump;;
  'node lock: the check removed from the root -> RED') echo lock-tarball;;
  'node lock: the non-registry source scan removed -> RED') echo lk-settings-url;;
  'node lock: the registry-only resolution rule removed -> RED') echo lock-noint;;
  'node lock: top-level keys unchecked -> RED') echo lock-overrides;;
  'node package: an alias to a different package allowed -> RED') echo alias-other-name;;
  'node package: install hooks allowed -> RED') echo pkg-postinstall;;
  'node package: pnpm:* lifecycle scripts allowed -> RED') echo pkg-devpreinstall;;
  'node package: the check removed from the root -> RED') echo pkg-resolutions;;
  'node package: the key allowlist removed -> RED') echo pkg-extra-key;;
  'node workspace: the duplicate-key refusal removed (loader) -> RED') echo dup-key;;
  'node workspace: the key allowlist removed -> RED') echo quoted-overrides;;
  'node workspace: the packages-leaves-the-unit test removed -> RED') echo packages-dotdot;;
  'node workspace: the release-age floor lowered to 1 -> RED') echo low-age;;
  'node workspace: the whole check removed from the root -> RED') echo quoted-overrides;;
  'package.json key allowlist unchecked') echo pkg-resolutions;;
  'package.json: an alias to a different package allowed') echo alias-other-name;;
  'package.json: pnpm:* lifecycle scripts allowed') echo pkg-devpreinstall;;
  *) ;;
esac; }
# nw_order: the variants in the order a *_all function tries them. $NWHINT (set only on a mutant's own run, never on a control) goes first. The verdict
# of a *_all is "some variant is not refused", which does not depend on the order; the variant that catches a mutant is found in one run, not after the
# ones before it. An empty or wrong hint changes nothing but the cost.
nw_order() { local v; for v in ${NWHINT:-}; do printf '%s\n' "$v"; done; for v in $NWV; do case " ${NWHINT:-} " in *" $v "*) ;; *) printf '%s\n' "$v";; esac; done; }
nw_root_all() { local v; nw_root "$1" none || return 1; for v in $(nw_order); do nw_root "$1" "$v" || { echo "not refused: $v"; return 1; }; done; }
# nw_unit <service-node-check.sh> <variant>: the UNIT gate refuses; `none` must pass
nw_unit() { local d="$tmp/nwu-$2" rc; rm -rf "$d"; mkdir -p "$d"; (cd "$mods/service-node/template" && tar --exclude=node_modules -cf - .) | (cd "$d" && tar -xf -)
  nw_apply "$d" "$2"; "$py" -I -B -c 'pass'; bash "$1" "$d" >"$tmp/nwu.out" 2>&1; rc=$?
  if [[ "$2" == none ]]; then [[ $rc -eq 0 ]]; else [[ $rc -ne 0 ]] && grep -qE 'FAIL (workspace-keys|release-age|exact-pins|json-duplicate-keys|lock-sources)' "$tmp/nwu.out"; fi; }
nw_unit_all() { local v; nw_unit "$1" none || return 1; for v in $(nw_order); do nw_unit "$1" "$v" || { echo "not refused: $v"; return 1; }; done; }
is "node unit workspace/package.json/lockfile, ROOT layer: 28 variants (quoted overrides, packages escapes, dup keys, storeDir, low age, resolutions, pnpm.{overrides,packageExtensions,patchedDependencies} incl. a spaced colon, postinstall, an extra key, lock tarball/git/no-integrity/overrides/link) are each refused; the shipped file passes" 0 nw_root_all "$R"
is "node unit workspace/package.json/lockfile, UNIT layer (service-node-check.sh): the same 28 are each refused; the shipped file passes" 0 nw_unit_all "$mods/service-node/scripts/service-node-check.sh"
# the exemption is root-only: a package.json / pnpm-lock.yaml / pnpm-workspace.yaml in a SUBDIRECTORY of a node unit is still flagged
nested_flagged() { local d="$tmp/nested" out rc; rm -rf "$d"; cp -R "$nwtree" "$d"; mkdir -p "$d/services/api/sub"
  printf '{"name":"x"}\n' >"$d/services/api/sub/package.json"; : >"$d/services/api/sub/pnpm-lock.yaml"; printf 'engineStrict: true\n' >"$d/services/api/sub/pnpm-workspace.yaml"
  out="$("$py" -I -B "$1/scripts/monorepo_check.py" check "$d" 2>&1)"; rc=$?; [[ $rc -ne 0 ]] && grep -q 'sub/package.json.*stray-package-json' <<<"$out" \
    && grep -q 'sub/pnpm-lock.yaml.*second-lockfile' <<<"$out" && grep -q 'sub/pnpm-workspace.yaml.*supply-override' <<<"$out"; }
is "node unit exemption is root-only: a nested package.json, pnpm-lock.yaml and pnpm-workspace.yaml are still flagged" 0 nested_flagged "$R"
# VERIFY_RUNS_CHECK_FAST against the real unit Makefiles: every listed language's `verify` has check-fast as a prerequisite
vrcf_pin() { "$py" -I -B - "$1" "$2" <<'E'
import os, re, sys
sys.path.insert(0, sys.argv[1] + "/scripts"); sys.dont_write_bytecode = True
import importlib.util
sp = importlib.util.spec_from_file_location("mcm", sys.argv[1] + "/scripts/monorepo-ci-matrix.py"); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
mk = {"node": "service-node/template/Makefile", "dotnet": "service-dotnet/template/Makefile", "php": "service-php/template/Makefile", "ruby": "service-ruby/template/Makefile", "java": "service-java/template/Makefile", "kotlin": "service-kotlin/template/Makefile", "elixir": "service-elixir/template/Makefile", "scala": "service-scala/template/Makefile", "cpp": "service-cpp/template/Makefile", "mongodb": "db-mongo/mongo/Makefile", "mysql": "db-mysql/mysql/Makefile", "sqlite": "db-sqlite/sqlite/Makefile", "clickhouse": "db-clickhouse/clickhouse/Makefile", "opensearch": "db-opensearch/opensearch/Makefile", "cassandra": "db-cassandra/cassandra/Makefile", "sqlserver": "db-sqlserver/sqlserver/Makefile", "dynamodb": "db-dynamodb/dynamodb/Makefile", "redis": "cache-redis/redis/Makefile",
      "memcached": "cache-memcached/memcached/Makefile", "kafka": "broker-kafka/kafka/Makefile", "sqs": "broker-sqs/sqs/Makefile", "pulsar": "broker-pulsar/pulsar/Makefile",
      "ansible": "infra-ansible/infra/ansible/Makefile", "kubernetes": "infra-kubernetes/deploy/k8s/Makefile",
      "terraform": "infra-terraform/infra/terraform/Makefile", "oracle": "db-oracle/oracle/Makefile",
      "swift": "mobile-swift/apps/mobile-swift/Makefile", "dart": "mobile-flutter/apps/mobile-flutter/Makefile"}
bad = []
for lang in m.VERIFY_RUNS_CHECK_FAST:
    if lang in ("go", "rust", "python"):
        continue  # pinned against the three templates in section 2
    if lang not in mk:
        bad.append("%s is listed but has no Makefile pinned here" % lang); continue
    t = open(os.path.join(sys.argv[2], mk[lang])).read()
    r = re.search(r"(?m)^verify:[ \t]*([^\n#]*)", t)
    if not r or "check-fast" not in r.group(1).split():
        bad.append("%s: verify does not depend on check-fast in %s" % (lang, mk[lang]))
for b in bad: print(b)
sys.exit(1 if bad else 0)
E
}
vrcf_mutated() { vrcf_mutated_for cache-redis/redis/Makefile "$1"; }
vrcf_mutated_tf() { vrcf_mutated_for infra-terraform/infra/terraform/Makefile "$1"; }
vrcf_mutated_for() { local victim="$1" v="$tmp/vmods" f; local -a files=(service-node/template/Makefile db-mongo/mongo/Makefile cache-redis/redis/Makefile
    cache-memcached/memcached/Makefile broker-kafka/kafka/Makefile broker-sqs/sqs/Makefile infra-ansible/infra/ansible/Makefile
    infra-kubernetes/deploy/k8s/Makefile infra-terraform/infra/terraform/Makefile)
  rm -rf "$v"; mkdir -p "$v"
  for f in ${files[@]+"${files[@]}"}; do mkdir -p "$v/$(dirname "$f")"; cp "$mods/$f" "$v/$f"; done
  sed -e 's/^verify: check-fast/verify:/' "$v/$victim" >"$v/t" && mv "$v/t" "$v/$victim"; cmp -s "$v/$victim" "$mods/$victim" && return 2
  vrcf_pin "$2" "$v"; }
is "VERIFY_RUNS_CHECK_FAST is pinned against the real unit Makefiles (every listed language's verify depends on check-fast)" 0 vrcf_pin "$R" "$mods"
_nw_mutant_unit() { local name="$1" old="$2" new="$3" a="$tmp/nwu-script.sh"; cp "$mods/service-node/scripts/service-node-check.sh" "$a"
  local b0=$bad; trap 'if (( bad == b0 )); then emit "MUTATION-RED: $name"; fi; trap - RETURN' RETURN
  "$py" -I -B - "$a" "$old" "$new" <<'E' || { fail "unit mutant: $name" "the edit changed nothing"; return; }
import sys
p, old, new = sys.argv[1:4]; s = open(p).read()
if old not in s: sys.exit(3)
open(p, "w").write(s.replace(old, new, 1))
E
  if NWHINT="$(nw_hint "$name")" nw_unit_all "$a" >/dev/null 2>&1; then fail "unit mutant: $name" "still GREEN"; else pass "unit mutant: $name -> RED (control GREEN)"; fi; }
vrcf_pin_real() { vrcf_pin "$1" "$mods"; }

# ---- 4. discovery on broken inventories: non-zero, message names the unit
brk() { # brk <name> <pattern> <root>
  local out rc; out="$(disc "$R" "$3" 2>&1 >/dev/null)"; rc=$?
  if [[ $rc -ne 1 ]]; then fail "discovery refuses: $1" "exit $rc"; elif ! grep -Eq -- "$2" <<<"$out"; then fail "discovery refuses: $1" "message lacks /$2/: $out"; else pass "discovery refuses: $1 (message names it)"; fi; }
r="$(mkinv emptyfile)"; : >"$r/repo.yaml"; out="$(disc "$R" "$r" 2>&1)"; rc=$?; [[ $rc -eq 1 ]] && pass "discovery refuses: an empty repo.yaml" || fail "empty repo.yaml" "exit $rc $out"
r="$tmp/inv-nofile"; mkdir -p "$r"; brk "a missing repo.yaml" "repo.yaml:1: .*unreadable" "$r"
r="$(mkinv dots "$(svc dots "services/../etc")")"; brk "a unit path with .." "dots" "$r"
r="$(mkinv abs "$(svc absu "/etc")")"; brk "an absolute path" "absu" "$r"
r="$(mkinv nodir "$(svc ghost "services/ghost")")"; brk "a path whose directory is missing" "unit ghost: path services/ghost: directory is missing" "$r"
r="$(mkinv lang "$(svc cobolu "services/cobolu" cobol)")"; mkdir -p "$r/services/cobolu"; brk "an unknown language" "cobolu" "$r"
r="$(mkinv dup "$(svc same "services/a")" "$(svc same "services/b")")"; mkdir -p "$r/services/a" "$r/services/b"; brk "a duplicate id" "same" "$r"
r="$(mkinv link "$(svc linked "services/linked")")"; mkdir -p "$r/real"; ln -s ../real "$r/services/linked" 2>/dev/null || { mkdir -p "$r/services"; ln -s ../real "$r/services/linked"; }; brk "a unit directory that is a symlink" "linked" "$r"

# ---- 5. mutants: control (same check, unmutated copy, same place) GREEN, then the edit, then RED
mi=0
# mut <name> <file-in-module> <old> <new> <check-fn> [args...]: the check must pass before the edit and fail after
_mut() { local name="$1" f="$2" old="$3" new="$4" chk="$5"; shift 5; mi=$((mi + 1)); local m="$tmp/mut$mi"
  local b0=$bad; trap 'if (( bad == b0 )); then emit "MUTATION-RED: $name"; fi; trap - RETURN' RETURN
  cpmod "mut$mi"
  if ! ctl "$chk" "$m" "$@"; then fail "control for mutant: $name" "${CTL_WHY:-the unmutated copy fails the check}"; return; fi
  if ! "$py" -I -B - "$m/$f" "$old" "$new" <<'E'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s:
    sys.exit(3)
open(p, "w").write(s.replace(old, new, 1))
E
  then fail "mutant: $name" "the edit changed nothing"; return; fi
  if NWHINT="$(nw_hint "$name")" "$chk" "$m" "$@" >/dev/null 2>&1; then fail "mutant: $name" "still GREEN after the edit"; else pass "mutant: $name -> RED (control GREEN)"; fi; }
# the discovery checks used by the mutants
d_missing() { local r="$tmp/inv-nofile"; ! disc "$1" "$r" >/dev/null 2>&1; }
d_nodir() { local r out; r="$(mkinv nodir2 "$(svc ghost "services/ghost")")"; out="$(disc "$1" "$r" 2>&1 >/dev/null)" && return 1; grep -q 'directory is missing' <<<"$out"; }
d_link() { local r="$tmp/inv-link" out; out="$(disc "$1" "$r" 2>&1 >/dev/null)" && return 1; grep -q 'is a symlink' <<<"$out"; }
d_empty() { ! disc "$1" "$zero" >/dev/null 2>&1; }

mut "aggregate without if: always()" "$WF" "    if: always()
" "" static
mut "aggregate that counts only failures (a skipped or cancelled leg passes)" "$WF" '[ "$UNITS_RESULT" = success ]' '[ "$UNITS_RESULT" != failure ]' agg_ok
mut "discovery returns an empty matrix on a missing file" "$DISC" "    bad = mc.validate_repo(" "    if err:
        print('{\"include\":[]}')
        return 0
    bad = mc.validate_repo(" d_missing
mut "discovery accepts an inventory with zero units" "$DISC" "    if not data[\"units\"]:" "    if False:" d_empty
mut "discovery: directory check removed" "$DISC" 'if pp is None and not os.path.isdir(os.path.join(root, u["path"])):' "if False:" d_nodir
mut "discovery: symlink / outside-root check removed" "$DISC" 'pp = mc.path_problem(root, u["path"])' "pp = None" d_link
mut "unit-path step: the pattern check loosened to anything" "$WF" '! [[ "$UNIT_PATH" =~ ^((services|apps|packages)/[a-z0-9][a-z0-9._-]*|db|oracle|mongo|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|infra/terraform|infra/ansible|deploy/k8s)$ ]] ||' "" pathstep
CHK_REF="$(grep -o 'actions/checkout@[0-9a-f]\{40\}' "$modsrc/$WF" | head -n 1)"
CHK_SHA="${CHK_REF#actions/checkout@}"
CHK_USES="$(grep -o -m1 "actions/checkout@$CHK_SHA # [^ ]*" "$modsrc/$WF" | head -n 1)"
mut "one action unpinned (checkout back on a tag; the pinned reference is read from the workflow)" "$WF" "$CHK_REF" "actions/checkout@v4" static
mut "permissions widened to contents: write" "$WF" "permissions:
  contents: read

concurrency" "permissions:
  contents: write

concurrency" static
mut "the run step has no failing default branch (an unknown language is skipped)" "$WF" '*) echo "::error::unit $UNIT_PATH: language '"'"'$LANGUAGE'"'"' has no branch in this workflow"; exit 1;;' '*) :;;' runstep
# mutn <pattern> ...: like mut, and the RED output must also match the pattern (the finding names the thing)
_mutn() { local pat="$1"; shift; mi=$((mi + 1)); local m="$tmp/mut$mi" name="$1" f="$2" old="$3" new="$4" chk="$5"; shift 5
  local b0=$bad; trap 'if (( bad == b0 )); then emit "MUTATION-RED: $name"; fi; trap - RETURN' RETURN
  cpmod "mut$mi"
  if ! ctl "$chk" "$m" "$@"; then fail "control for mutant: $name" "${CTL_WHY:-the unmutated copy fails the check}"; return; fi
  if ! "$py" -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if old not in s else open(p, "w").write(s.replace(old, new, 1))' "$m/$f" "$old" "$new"; then fail "mutant: $name" "the edit changed nothing"; return; fi
  local out; out="$("$chk" "$m" "$@" 2>&1)"; local rc=$?
  if [[ $rc -eq 0 ]]; then fail "mutant: $name" "still GREEN after the edit"; elif ! grep -Eq -- "$pat" <<<"$out"; then fail "mutant: $name" "RED but the output lacks /$pat/: $(head -c 200 <<<"$out")"; else pass "mutant: $name -> RED naming it (control GREEN)"; fi; }
# parity checks over a scratch prod-new tree edited in place: pmut <name> <pattern> <file-in-pn> <old> <new>
_pmut() { local name="$1" pat="$2" f="$3" old="$4" new="$5"; mi=$((mi + 1)); local d; d="$(pn_real "m$mi")"
  # shellcheck disable=SC2034  # b0 is read by the RETURN trap below, which shellcheck does not follow
  local b0=$bad; trap 'if (( bad == b0 )); then emit "MUTATION-RED: $name"; fi; trap - RETURN' RETURN
  ctl parity "$R" "$PN" || { fail "control for mutant: $name" "${CTL_WHY:-the unmutated tree fails parity}"; return; }
  if ! "$py" -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if old not in s else open(p, "w").write(s.replace(old, new, 1))' "$d/$f" "$old" "$new"; then fail "mutant: $name" "the edit changed nothing"; return; fi
  local out; out="$(parity "$R" "$d" 2>&1)"; local rc=$?
  if [[ $rc -eq 0 ]]; then fail "mutant: $name" "still GREEN after the edit"; elif ! grep -Eq -- "$pat" <<<"$out"; then fail "mutant: $name" "RED but lacks /$pat/: $(head -c 200 <<<"$out")"; else pass "mutant: $name -> RED naming it (control GREEN)"; fi; }
GOWF="template/.github/workflows/ci.yaml"; PYWF="modules/service-python/template/.github/workflows/python-unit.yml"

# --- parity (the blocker): root-leg edits (the call log must show the run), unit-workflow edits (items), exceptions, README
PROBE='run: make -C "$UNIT_PATH" probe-selftests'
mutn "go: the unit's own workflow runs .make probe-selftests" "go leg without probe-selftests" "$WF" "$PROBE" 'run: "true"' parity "$PN"
mutn "rust: the unit's own workflow runs .make gates" "a MENTION is not a run: the leg's make is an echo (rust, gates)" "$WF" 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) make -C "$UNIT_PATH" "$t";;' 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) echo make -C "$UNIT_PATH" "$t";;' parity "$PN"
mutn "rust: the unit's own workflow runs .make fetch" "a MENTION is not a run: the leg's make is an echo (rust, fetch)" "$WF" 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) make -C "$UNIT_PATH" "$t";;' 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) echo make -C "$UNIT_PATH" "$t";;' parity "$PN"
mutn "rust: the unit's own workflow runs .make image" "a MENTION is not a run: the leg's make is an echo (rust, image)" "$WF" 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) make -C "$UNIT_PATH" "$t";;' 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) echo make -C "$UNIT_PATH" "$t";;' parity "$PN"
mutn "go: the unit's own workflow runs .make probe-selftests" "a MENTION is not a run: echo make probe-selftests" "$WF" "$PROBE" 'run: echo make -C "$UNIT_PATH" probe-selftests' parity "$PN"
mutn "go: the unit's own workflow runs .make probe-selftests" "a dry run is not a run: make -n probe-selftests" "$WF" "$PROBE" 'run: make -n -C "$UNIT_PATH" probe-selftests' parity "$PN"
mutn "go: the unit's own workflow runs .make probe-selftests" "a heredoc is not a run: make probe-selftests inside cat <<EOF" "$WF" "$PROBE" 'run: |
          cat <<'"'"'EOF'"'"'
          make -C "$UNIT_PATH" probe-selftests
          EOF' parity "$PN"
mutn "go: the unit's own workflow runs .make probe-selftests" "a dead branch is not a run: if false; then make probe-selftests; fi" "$WF" "$PROBE" 'run: if false; then make -C "$UNIT_PATH" probe-selftests; fi' parity "$PN"
mutn "go: .*run govulncheck" "go leg that installs govulncheck but never runs it" "$WF" '          govulncheck ./...' '          true' parity "$PN"
mutn "go: .*run govulncheck" "a MENTION is not a run: echo govulncheck" "$WF" '          govulncheck ./...' '          echo govulncheck ./...' parity "$PN"
mutn "go: .*install govulncheck" "go leg without govulncheck at all" "$WF" '          bash scripts/retry.sh go install golang.org/x/vuln/cmd/govulncheck@v1.7.0
' '' parity "$PN"
mutn "root installs golang.org/x/vuln/cmd/govulncheck@v1.6.0, the unit's workflow installs golang.org/x/vuln/cmd/govulncheck@v1.7.0" "go leg pins govulncheck at another version than ci.yaml" "$WF" 'govulncheck@v1.7.0' 'govulncheck@v1.6.0' parity "$PN"
mutn "go: .*install golangci-lint" "go leg without golangci-lint" "$WF" '          bash scripts/retry.sh go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.12.2
' '' parity "$PN"
mutn "go: .*install gosec" "go leg without gosec (pr.yaml runs it)" "$WF" '          bash scripts/retry.sh go install github.com/securego/gosec/v2/cmd/gosec@v2.29.0
' '' parity "$PN"
mutn "go: .*run gosec" "go leg that never runs gosec" "$WF" '          gosec -exclude-generated ./...' '          true' parity "$PN"
mutn "go: stale exception run gitleaks detect --source \. --no-banner --redact --exit-code 1 \(ci.yaml job secret-scan .*\): the root leg runs it now" "go leg that now runs gitleaks while it is still an exception" "$WF" '          govulncheck ./...' '          govulncheck ./...
          bash scripts/retry.sh go install github.com/zricethezav/gitleaks/v8@v8.21.2
          gitleaks detect --source . --no-banner --redact --exit-code 1' parity "$PN"
mutn "python: .*pip install -r ci/uv-requirements.txt" "python leg installs uv without --require-hashes" "$WF" '--require-hashes --only-binary=:all: -r ci/uv-requirements.txt' '--only-binary=:all: -r ci/uv-requirements.txt' parity "$PN"
mutn "rust: the root leg installs a host toolchain" "rust leg brings back a host toolchain" "$WF" "        if: matrix.language == 'rust'
        run: docker version --format '{{.Server.Version}}'" "        if: matrix.language == 'rust'
        run: rustup toolchain install --profile minimal" parity "$PN"
mutn "ts: the leg does not install pnpm at the root package.json packageManager" "ts leg pins pnpm by a literal" "$WF" 'npm install --global "${pm%%+*}"
          pnpm install --frozen-lockfile --ignore-scripts' 'npm install --global pnpm@9.0.0
          pnpm install --frozen-lockfile --ignore-scripts' parity "$PN"
mutn "ts: the leg has no SHA-pinned actions/setup-node" "ts leg without node setup" "$WF" "      - name: ts node (the major .nvmrc pins, which monorepo_check keeps inside engines.node)
        if: matrix.language == 'ts'
        uses: actions/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4.4.0
        with:
          node-version-file: .nvmrc
" '' parity "$PN"
mutn "ts: the leg has no SHA-pinned actions/setup-node with node-version-file: .nvmrc" "ts leg back on the floating engines.node range (node-version-file: package.json)" "$WF" "        if: matrix.language == 'ts'
        uses: actions/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4.4.0
        with:
          node-version-file: .nvmrc" "        if: matrix.language == 'ts'
        uses: actions/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4.4.0
        with:
          node-version-file: package.json" parity "$PN"
mutn "go: the unit's workflows use actions/setup-go; the root leg has no such step" "go leg without setup-go" "$WF" "      - name: go setup (actions/setup-go as the Go template's workflows use it, cache keyed per unit)
        if: matrix.language == 'go'
        uses: actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5.6.0
        with:
          go-version-file: \${{ matrix.path }}/go.mod
          cache: true
          cache-dependency-path: \${{ matrix.path }}/go.sum
" '' parity "$PN"
mutn "go: setup-go .go-version-file. is 'go.mod' in the root leg" "setup-go reads the repository's go.mod, not the unit's" "$WF" 'go-version-file: ${{ matrix.path }}/go.mod' 'go-version-file: go.mod' parity "$PN"
mutn "go: setup-go caches but cache-dependency-path is not the unit's go.sum" "setup-go cache not keyed per unit" "$WF" '          cache-dependency-path: ${{ matrix.path }}/go.sum
' '' parity "$PN"
mutn "go: root setup-go is 0000000000.. \(v5.6.0\), the unit's workflows pin 40f1582b" "setup-go pinned to another commit than the template's" "$WF" 'actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5.6.0' 'actions/setup-go@0000000000000000000000000000000000000000 # v5.6.0' parity "$PN"
mutn "go: root setup-go is 40f1582b2485 \(no version comment\)" "root setup-go SHA carries no version comment" "$WF" 'actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5.6.0' 'actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff' parity "$PN"
mutn "go: root setup-go is v5 .*not the same release" "root setup-go floats on a tag while the unit pins a SHA" "$WF" 'actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5.6.0' 'actions/setup-go@v5 # v5.6.0' parity "$PN"
pmut "pr.yaml setup-go reads another file than the leg does" "go: setup-go .go-version-file. is" "template/.github/workflows/pr.yaml" "          go-version-file: go.mod" "          go-version-file: go.work"
pmut "a new gate in the Go template's pr.yaml (make brand-new-gate)" "go: .*.make brand-new-gate" "template/.github/workflows/pr.yaml" "      - run: make e2e" "      - run: make e2e
      - run: make brand-new-gate"
pmut "the Go template's pr.yaml stops running kill-durability (a stale exception)" "go: stale exception make kill-durability \(pr.yaml job kill-durability step #1\): the unit's workflow no longer runs it" "template/.github/workflows/pr.yaml" "      - run: make kill-durability" "      - run: echo skipped"
pmut "a new make step in the Go template's ci.yaml" "go: .*make foo" "$GOWF" "        run: make probe-selftests" "        run: make probe-selftests
      - run: make foo"
pmut "a new gate tool in the Go template's ci.yaml (go install + run)" "go: .*newgate" "$GOWF" "      - run: govulncheck ./..." "      - run: govulncheck ./...
      - run: bash scripts/retry.sh go install example.com/x/newgate/cmd/newgate@v1.0.0
      - run: newgate ./..."
pmut "a new make step in python-unit.yml" "python: .*make foo" "$PYWF" "        run: make check-fast" "        run: make check-fast
      - run: make foo"
pmut "the Go template's verify no longer has check-fast (discovery would drop it for nothing)" "go: discovery runs only .verify." "template/Makefile" "verify: check-fast lint" "verify: lint"
# the reader is an allow-list: each form it does not parse exactly is RED, or is seen exactly
SYFTCURL="          curl -sSfL -o syft.tar.gz https://github.com/anchore/syft/releases/download/v1.54.1/syft_1.54.1_linux_amd64.tar.gz"
pmut "unit reader: the old curl-pipe-sh installer is RED, it cannot creep back" "go: unknown step shape in ci.yaml job sbom" "$GOWF" "$SYFTCURL" "          curl -sSfL https://raw.githubusercontent.com/anchore/syft/b254e6d92f28c3868a755f62fb3ca8f26e9fee76/install.sh | sh -s -- -b /usr/local/bin v1.54.1"
pmut "unit reader: a syft install with no sha256 check is RED" "go: unknown step shape in ci.yaml job sbom" "$GOWF" "          echo \"c069905b391cc4c20a5ba65ad5c10be2a7ba074f8ea6ad203e24d14e303dad47  syft.tar.gz\" | sha256sum -c -" "          echo checked"
CIANCHOR="        run: make probe-selftests"
pmut "unit reader: make a b (the second target is taken too)" "go: .*.make b." "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: make a b"
pmut "unit reader: make with a matrix expression" "go: unknown step shape in ci.yaml job production-gates \(step .*\): .make " "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: make \${{ matrix.t }}"
pmut "unit reader: \$MAKE x" "go: unknown step shape.*MAKE x" "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: \$MAKE x"
pmut "unit reader: bash scripts/x.sh is an item (not run by the leg)" "go: .*.script scripts/x.sh." "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: bash scripts/x.sh"
pmut "unit reader: go run module@version" "go: unknown step shape.*go run" "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: go run example.com/m@v1.0.0"
pmut "unit reader: npx" "go: unknown step shape.*npx" "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: npx somegate"
pmut "unit reader: a tool that is not installed in that job" "go: unknown step shape.*shellcheck" "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: shellcheck scripts/x.sh"
pmut "unit reader: make -f other.mk g" "go: unknown step shape.*other.mk" "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: make -f other.mk g"
pmut "unit reader: make -C dir g" "go: unknown step shape.*make -C" "$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: make -C sub g"
pmut "unit reader: a job-level uses (a reusable workflow)" "go: unknown step shape.*job-level uses" "$GOWF" "  secret-scan:
    runs-on: ubuntu-latest" "  reuse:
    uses: ./.github/workflows/other.yml
  secret-scan:
    runs-on: ubuntu-latest"
# pgreen: a harmless line (echo of a gate name is plumbing, never a gate) leaves parity GREEN
_pgreen() { local d; mi=$((mi + 1)); d="$(pn_real "g$mi")"
  "$py" -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if old not in s else open(p, "w").write(s.replace(old, new, 1))' "$d/$GOWF" "$CIANCHOR" "$CIANCHOR
      - run: echo make not-a-gate" || { fail "control: an echo line in ci.yaml" "the edit changed nothing"; return; }
  if parity "$R" "$d" >/dev/null 2>&1; then pass "reader: an echo of a make line is plumbing, parity stays GREEN"; else fail "reader: an echo of a make line is plumbing" "parity went RED"; fi; }
pgreen
mutn "go: exception make kill-durability is not explained" "make kill-durability is not explained in the README" "README.md" '- `make kill-durability`:' '- make kill-durability:' parity "$PN"
# a workflow appearing in a unit template directory is read item by item, never skipped
rust_wf() { local d out; d="$(pn_real rust)"; parity "$R" "$d" >/dev/null 2>&1 || return 1; mkdir -p "$d/modules/service-rust/.github/workflows"; printf 'name: x\non: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make cargo-deny\n' >"$d/modules/service-rust/.github/workflows/rust-unit.yml"; out="$(parity "$R" "$d" 2>&1)" && return 1; grep -q 'rust: .*make cargo-deny' <<<"$out"; }
is "mutant: a Rust single-repo workflow appears -> RED naming its item (control above is GREEN)" 0 rust_wf
new_wf() { local d out; d="$(pn_real newwf)"; parity "$R" "$d" >/dev/null 2>&1 || return 1; cp "$d/template/.github/workflows/ci.yaml" "$d/template/.github/workflows/ci2.yaml"; printf '      - run: make fresh-gate\n' >>"$d/template/.github/workflows/ci2.yaml"; out="$(parity "$R" "$d" 2>&1)" && return 1; grep -q 'go: .*make fresh-gate' <<<"$out"; }
is "mutant: a new workflow in the Go template directory with a new gate -> RED naming it (control above is GREEN)" 0 new_wf
gone_wf() { local d out; d="$(pn_real gonewf)"; parity "$R" "$d" >/dev/null 2>&1 || return 1; rm "$d/template/.github/workflows/nightly.yaml"; out="$(parity "$R" "$d" 2>&1)" && return 1; grep -q 'expected unit workflow .*nightly.yaml is missing' <<<"$out"; }
is "mutant: the Go nightly workflow disappears -> RED (control above is GREEN)" 0 gone_wf
# W1: items are keyed by command; an exception matches ONE occurrence. A blocking `go test -tags=contract ./...` in pr.yaml is not swallowed
pmut "a blocking go test with other arguments added to pr.yaml (the nightly go test exception must not swallow it)" "go: the unit's own workflow runs .go test -tags=contract \./\.\.\.. \(pr.yaml job " "template/.github/workflows/pr.yaml" "      - run: make e2e" "      - run: make e2e
      - run: go test -tags=contract ./..."
pmut "the same go test command as the nightly exception, added a second time to pr.yaml (a different job and step: not excepted)" "go: the unit's own workflow runs .go test -race -count=25 -timeout=20m \./\.\.\.. \(pr.yaml job " "template/.github/workflows/pr.yaml" "      - run: make e2e" "      - run: make e2e
      - run: go test -race -count=25 -timeout=20m ./..."
pmut "a tool run with other arguments than its exception (gitleaks detect --verbose in pr.yaml)" "go: the unit's own workflow runs .run gitleaks detect --source \. --no-banner --redact --exit-code 1 --verbose" "template/.github/workflows/pr.yaml" '--no-banner --redact --exit-code 1' '--no-banner --redact --exit-code 1 --verbose'
# W2: parity compares the full normalised command of a tool item, not its name
mutn "go: the unit's own workflow runs .run gosec -exclude-generated \./\.\.\.." "gosec --help is not gosec -exclude-generated ./..." "$WF" '          gosec -exclude-generated ./...' '          gosec --help' parity "$PN"
mutn "go: the unit's own workflow runs .run govulncheck \./\.\.\.." "govulncheck ./cmd/nothing is not govulncheck ./..." "$WF" '          govulncheck ./...' '          govulncheck ./cmd/nothing' parity "$PN"
mutn "go: the unit's own workflow runs .run gosec -exclude-generated \./\.\.\.." "gosec with its flag dropped (gosec ./...)" "$WF" '          gosec -exclude-generated ./...' '          gosec ./...' parity "$PN"
# W3: the prerequisite reader refuses what it cannot read as plain text (it does not ask make: see prereqs())
pmut "e2e is a prerequisite of verify only under ifdef NEVER_SET" "go: cannot prove the prerequisites of .verify. \(a rule line for it sits inside a conditional" "template/Makefile" "verify: check-fast lint architecture race coverage chaos e2e fuzz acceptance-audit" "verify: check-fast lint architecture race coverage chaos fuzz acceptance-audit
ifdef NEVER_SET
verify: e2e
endif"
pmut "verify's prerequisites come through a make variable" "go: cannot prove the prerequisites of .verify. \(a prerequisite is not a plain name" "template/Makefile" "verify: check-fast lint architecture race coverage chaos e2e fuzz acceptance-audit" "verify: check-fast lint architecture race coverage chaos \$(GATES) fuzz acceptance-audit"
# W4: a step declares every variable its script reads, in its own env: (static rule), and runs with only that (behaviour: `:?` fails)
GOSEC_ENV="        env:
          UNIT_PATH: \${{ matrix.path }}
        run: |
          cd \"\${UNIT_PATH:?}\"
          gosec"
mut "gosec step without its own env: UNIT_PATH (static rule)" "$WF" "$GOSEC_ENV" '        run: |
          cd "${UNIT_PATH:?}"
          gosec' static
mut "gosec step without its own env: UNIT_PATH (behaviour: the step is run with its declared env only)" "$WF" "$GOSEC_ENV" '        run: |
          cd "${UNIT_PATH:?}"
          gosec' extrago
mutn "go: the root leg failed against the fakes: step 'go gosec" "gosec step without env: UNIT_PATH (the root leg's run of it)" "$WF" "$GOSEC_ENV" '        run: |
          cd "${UNIT_PATH:?}"
          gosec' parity "$PN"
mut "gosec step: cd without the :? guard (an empty UNIT_PATH is a no-op cd)" "$WF" 'cd "${UNIT_PATH:?}"
          gosec' 'cd "$UNIT_PATH"
          gosec' extrago
mut "govulncheck step: cd without the :? guard" "$WF" 'cd "${UNIT_PATH:?}"
          govulncheck' 'cd "$UNIT_PATH"
          govulncheck' extrago
mut "the run step reads LANGUAGE without declaring it (static rule)" "$WF" "          LANGUAGE: \${{ matrix.language }}
" "" static
# discovery runs verify only for a service (check-fast is a prerequisite of verify): behaviour on the assembled mixed tree
m_mixed() { matches "$mixed" "$1"; }
mut "discovery: a service also runs check-fast before verify" "$DISC" 'if mc.make_driven(u) and u["language"] in VERIFY_RUNS_CHECK_FAST and "verify" in out:' "if False:" m_mixed
# step-level and job-level conditions
mut "a step-level if never on the run-the-targets step" "$WF" "      - name: run the unit's targets
        env:" "      - name: run the unit's targets
        if: github.event_name == 'never'
        env:" static
mut "a selector condition with an extra clause on the gosec step" "$WF" "      - name: go gosec (as pr.yaml runs it)
        if: matrix.language == 'go'" "      - name: go gosec (as pr.yaml runs it)
        if: matrix.language == 'go' && github.event_name == 'never'" static
mut "a job-level if on units" "$WF" "    needs: discover
    runs-on: ubuntu-latest" "    needs: discover
    if: github.event_name == 'never'
    runs-on: ubuntu-latest" static

# --- warnings and missing tests
mut "required without root in needs" "$WF" "needs: [discover, root, audit, units, e2e]" "needs: [discover, audit, units, e2e]" static
mut "required does not test the root result" "$WF" '          [ "$ROOT_RESULT" = success ] || { echo "::error::root: $ROOT_RESULT"; fail=1; }
' "" static
mut "required does not test the root result (behaviour: a failed root passes)" "$WF" '          [ "$ROOT_RESULT" = success ] || { echo "::error::root: $ROOT_RESULT"; fail=1; }
' "" agg_ok
mut "required env wiring crossed (UNITS_RESULT reads discover)" "$WF" 'UNITS_RESULT: ${{ needs.units.result }}' 'UNITS_RESULT: ${{ needs.discover.result }}' static
mut "audit: continue-on-error on the job (a finding would not fail the run)" "$WF" '  audit:
    # The dependency audit' '  audit:
    continue-on-error: true
    # The dependency audit' d_audit_static
mut "audit: --prod dropped (dev dependencies would be audited)" "$WF" 'pnpm audit --prod --audit-level=high --json' 'pnpm audit --audit-level=high --json' d_audit_static
mut "audit: level raised to critical" "$WF" '--audit-level=high --json' '--audit-level=critical --json' d_audit_static
mut "audit: the verdict guard reads no verdict (metadata only)" "$WF" '["metadata"]["vulnerabilities"]' '["metadata"]' d_audit_behaviour
mut "audit: the counts step no longer stops the job (high findings with rc 0 pass)" "$WF" "PY' || exit 1" "PY' || true" d_audit_behaviour
mut "audit: the exit status of pnpm is ignored (high findings pass)" "$WF" '[ "$rc" = 0 ] || {' 'true || {' d_audit_behaviour
mut "audit: the counts are never read (rc 0 with high findings in the JSON passes)" "$WF" 'if high + crit:' 'if False:' d_audit_behaviour
mut "audit: only high is counted (a critical finding with rc 0 passes)" "$WF" 'if high + crit:' 'if high:' d_audit_behaviour
mut "audit: pnpm failure is swallowed at the call (|| rc=\$? becomes || true)" "$WF" '--json > "$RUNNER_TEMP/audit.json" || rc=$?' '--json > "$RUNNER_TEMP/audit.json" || true' d_audit_behaviour
mut "audit: required stops needing the audit job" "$WF" 'needs: [discover, root, audit, units, e2e]' 'needs: [discover, root, units, e2e]' d_audit_static
mut "continue-on-error on units" "$WF" "    timeout-minutes: 60
" "    timeout-minutes: 60
    continue-on-error: true
" static
mut "continue-on-error on one step" "$WF" "      - name: root settings check
" "      - continue-on-error: true
        name: root settings check
" static
mut "hard-coded matrix in units" "$WF" 'matrix: ${{ fromJSON(needs.discover.outputs.matrix) }}' 'matrix: {"include":[{"id":"a","path":"services/a","kind":"service","language":"go","targets":"check-fast"}]}' static
mut "units fail-fast on" "$WF" "      fail-fast: false" "      fail-fast: true" static
mut "a paths filter on pull_request" "$WF" "on:
  pull_request:
" "on:
  pull_request:
    paths: [\"services/**\"]
" static
mut "a paths-ignore filter on push" "$WF" "    branches: [main]
" "    branches: [main]
    paths-ignore: [\"docs/**\"]
" static
mut "persist-credentials removed from the discover checkout" "$WF" "          persist-credentials: false
      - name: units from repo.yaml" "          fetch-depth: 1
      - name: units from repo.yaml" static
mut "persist-credentials removed from the root job checkout" "$WF" "          persist-credentials: false
      - name: root settings check" "          fetch-depth: 1
      - name: root settings check" static
mut "root job checkout depth 1 (HEAD^1 would not exist)" "$WF" "          fetch-depth: 2
" "          fetch-depth: 1
" static
mut "changesets step diffs against a branch ref instead of the merge parent" "$WF" "BASE='HEAD^1'" "BASE=origin/main" static
mut "root job runs the wrong target" "$WF" "run: make settings-check" "run: make check-fast" static
mut "pnpm install without --ignore-scripts" "$WF" "pnpm install --frozen-lockfile --ignore-scripts" "pnpm install --frozen-lockfile" static
mut "pnpm install without --ignore-scripts (behaviour: the fake pnpm sees the arguments)" "$WF" "pnpm install --frozen-lockfile --ignore-scripts" "pnpm install --frozen-lockfile" tsstep
mut "run step: || true on the leg's make (a failing make passes)" "$WF" 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) make -C "$UNIT_PATH" "$t";;' 'rust|python|sql|oracle|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|mysql|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|pulsar|terraform|ansible|kubernetes) make -C "$UNIT_PATH" "$t" || true;;' runfail
mut "run step: || true on the go verify make" "$WF" 'make -C "$UNIT_PATH" verify "CHANGED_LINE_COVERAGE_BASE=$base"' 'make -C "$UNIT_PATH" verify "CHANGED_LINE_COVERAGE_BASE=$base" || true' runfail
mut "run step: the ts leg skips the type check (typecheck)" "$WF" 'ts) pnpm --dir "$UNIT_PATH" run "$t";;' 'ts) [ "$t" = typecheck ] || pnpm --dir "$UNIT_PATH" run "$t";;' runstep
mut "run step: || true on the ts pnpm run" "$WF" 'ts) pnpm --dir "$UNIT_PATH" run "$t";;' 'ts) pnpm --dir "$UNIT_PATH" run "$t" || true;;' runfail
mut "probe-selftests step: || true" "$WF" 'run: make -C "$UNIT_PATH" probe-selftests' 'run: make -C "$UNIT_PATH" probe-selftests || true' extrago
mut "govulncheck step: || true" "$WF" '          govulncheck ./...' '          govulncheck ./... || true' extrago
mut "gosec step: || true" "$WF" '          gosec -exclude-generated ./...' '          gosec -exclude-generated ./... || true' extrago
# discovery
mut "discovery: a service's mandatory target is not asked of the checker" "$DISC" "        elif t in mandatory:" "        elif False:" d_svc_missing
mut "discovery: a catch-all Makefile is a skip, not a failure" "$DISC" 'elif st in ("catch-all", "error"):' 'elif st in ("error",):' d_db_catchall
mut "discovery: an unreadable Makefile is a skip, not a failure" "$DISC" 'elif st in ("catch-all", "error"):' 'elif st in ("catch-all",):' d_db_broken
mut "discovery: optional targets are not detected (only the mandatory ones)" "$DISC" 'else list(ORDER)' 'else [t for t in ORDER if t in mandatory]' d_optional
mut "discovery: a ts package's matrix entries drop the type check (typecheck)" "$DISC" 'for sc in mc.ts_steps(t)]' 'for sc in mc.ts_steps(t) if sc != "typecheck"]' d_optional
mut "discovery: a ts package also asks verify (the type check and the tests would run twice)" "$DISC" '[t for t in ORDER if t != "verify"] if mc.ts_unit(u)' 'list(ORDER) if mc.ts_unit(u)' d_optional
mut "discovery: a missing optional target is silent" "$DISC" '            print("notice: unit %s: no target %s, skipped" % (u["id"], t), file=sys.stderr)' '            pass' d_skip_visible
mut "a language added to the schema without a branch" "scripts/monorepo_check.py" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "zig")' langtable

# ---- 6. the browser tier: discovery's e2e and has_e2e outputs, the old matrix output unchanged, and the workflow's e2e rules
DG="$(printf 'a%.0s' $(seq 64))"
GOODIMG="reg.example.com/team/runner:v1.2-noble@sha256:$DG"
# e2e_fx <name> <image file content as a printf format, or - for no file> <prepare 1|0> <e2e script 1|0>: one app `web`
e2e_fx() { local r; r="$(mkinv "$1" '{ id: "web", kind: "app", language: "ts", path: "apps/web" }')"; mkdir -p "$r/apps/web/e2e"
  local sc='"typecheck":"tsc --noEmit","test":"vitest run"'
  [[ "$4" == 1 ]] && sc="$sc"',"e2e":"run-tier --headless"'
  [[ "$3" == 1 ]] && sc="$sc"',"e2e:prepare":"pnpm -r build"'
  printf '{"name":"web","scripts":{%s}}\n' "$sc" >"$r/apps/web/package.json"
  if [[ "$2" != - ]]; then printf "$2" "$DG" >"$r/apps/web/e2e/runner-image"; fi
  echo "$r"; }
OLDMATRIX='{"include":[{"id":"web","path":"apps/web","kind":"app","language":"ts","targets":"typecheck test"}]}'
# d_e2e_out <module> <root> <out-file>: run discovery with an output file
d_e2e_out() { : >"$3"; "$py" -I -B "$1/$DISC" "$2" "$3" >"$tmp/d.out" 2>"$tmp/d.err"; }
# d_e2e_none: no tier: stdout and the matrix= line are exactly the old output; e2e is the empty list, has_e2e=false
d_e2e_none() { local r; r="$(e2e_fx e2enone - 0 0)"; d_e2e_out "$1" "$r" "$tmp/gh-none" || return 1
  [[ "$(cat "$tmp/d.out")" == "$OLDMATRIX" ]] || return 1
  [[ "$(cat "$tmp/gh-none")" == "matrix=$OLDMATRIX"$'\ne2e={"include":[]}\nhas_e2e=false\ne2e_legs=0' ]]; }
# d_e2e_tier <with-prepare 1|0>: one tier, no shards file: the matrix is STILL the old bytes; e2e lists ONE {id,path,image,prepare,shard:"",label}; has_e2e=true; e2e_legs=1
d_e2e_tier() { local r; [[ "$2" == 1 ]] && r="$(e2e_fx e2etier1 'reg.example.com/team/runner:v1.2-noble@sha256:%s\n' 1 1)" || r="$(e2e_fx e2etier0 'reg.example.com/team/runner:v1.2-noble@sha256:%s' 0 1)"
  d_e2e_out "$1" "$r" "$tmp/gh-tier" || return 1
  [[ "$(cat "$tmp/d.out")" == "$OLDMATRIX" ]] || return 1
  "$py" -I -B -c 'import json,sys
lines = open(sys.argv[1]).read().split("\n")
assert lines[0] == "matrix=" + sys.argv[2] and lines[4] == "" and len(lines) == 5, lines
e2e = json.loads(lines[1][len("e2e="):])
want = {"include": [{"id": "web", "path": "apps/web", "image": sys.argv[3], "prepare": sys.argv[4] == "1", "shard": "", "label": "web"}]}
assert e2e == want and e2e["include"][0]["prepare"] is (sys.argv[4] == "1"), e2e
assert lines[2] == "has_e2e=true" and lines[3] == "e2e_legs=1", lines[2:4]' "$tmp/gh-tier" "$OLDMATRIX" "$GOODIMG" "$2"; }
# d_e2e_badimg <image printf format or -> : discovery exits 1, stdout empty, the message names the unit and the file
d_e2e_badimg() { local r; r="$(e2e_fx "e2ebad$RANDOM" "$1" 1 1)"; local out rc; out="$("$py" -I -B "$2/$DISC" "$r" "$tmp/gh-bad" 2>"$tmp/d.err")"; rc=$?
  [[ $rc -eq 1 && -z "$out" ]] && grep -q 'unit web: path apps/web: e2e/runner-image' "$tmp/d.err"; }
d_e2e_badimgs() { local c
  for c in - 'reg.example.com/team/runner:v1.2@sha256:%.60s' 'reg.example.com/team/runner:v1.2' 'reg.example.com/team/runner:latest@sha256:%s' \
           'reg.example.com/team/runner:v1@sha256:%s\nreg.example.com/team/runner:v1@sha256:%s\n' 'reg.example.com/team/runner:v1@sha256:%s \n' \
           'reg.example.com/team/runner:v1@sha256:%s;id\n' 'reg.example.com/team/runner:v1@sha256:%s\r\n' 'reg.example.com/team/$(id):v1@sha256:%s\n' \
           'reg.example.com/team/runner@sha256:%s\n' '\n' ''; do
    d_e2e_badimg "$c" "$1" || { echo "accepted or wrong message: $c" >&2; return 1; }
  done; }
# one unit of a tier-less package kind: its e2e script does not make a matrix entry
is "discovery: no browser tier -> the matrix output is byte-identical to before, e2e is {\"include\":[]}, has_e2e=false" 0 d_e2e_none "$R"
is "discovery: a tier with e2e:prepare and no shards file -> ONE entry {id,path,image,prepare:true,shard:\"\",label:id}, has_e2e=true, e2e_legs=1, matrix bytes unchanged" 0 d_e2e_tier "$R" 1
is "discovery: a tier without e2e:prepare -> prepare:false, matrix bytes unchanged" 0 d_e2e_tier "$R" 0
is "discovery refuses: a missing, unpinned, latest-tagged, two-line, padded, metacharacter, CRLF, tagless or empty runner-image (exit 1, nothing on stdout, names the unit)" 0 d_e2e_badimgs "$R"
mut "discovery: has_e2e is always true" "$DISC" '"true" if e2e else "false"' '"true"' d_e2e_none
mut "discovery: a matrix entry gains a key (the old output changed)" "$DISC" '"targets": " ".join(ts)})' '"targets": " ".join(ts), "e2e": 1})' d_e2e_none
mut "discovery: the runner-image is read without the allow-list (any text reaches the matrix)" "$DISC" 'image, why = mc.read_runner_image(os.path.join(root, u["path"]))' 'image, why = open(os.path.join(root, u["path"], mc.E2E_IMAGE_FILE)).read().strip(), None' d_e2e_badimgs
mut "discovery: prepare is always false" "$DISC" '"prepare": prep, "shard": sh,' '"prepare": False, "shard": sh,' d_e2e_tier 1
# ---- 6b. shards: e2e/shards (one name per line) -> one matrix entry per (unit, shard), in repo.yaml order then file order
# e2e_sh <name> <shards file as printf format, or -> [<shards file for a second unit `docs`, or ->]: unit `web` (with a tier) and, with a third
# argument, an unsharded unit `docs` (a tier too) listed AFTER it; the shards file of `web` is written byte for byte
e2e_sh() { local r; if [[ -n "${3-}" ]]; then r="$(mkinv "$1" '{ id: "web", kind: "app", language: "ts", path: "apps/web" }' '{ id: "docs", kind: "app", language: "ts", path: "apps/docs" }')"
    mkdir -p "$r/apps/docs/e2e"; printf '{"name":"docs","scripts":{"typecheck":"tsc","test":"vitest run","e2e":"run-tier"}}\n' >"$r/apps/docs/package.json"; printf '%s\n' "reg.example.com/team/other:v2@sha256:$DG" >"$r/apps/docs/e2e/runner-image"
  else r="$(mkinv "$1" '{ id: "web", kind: "app", language: "ts", path: "apps/web" }')"; fi
  mkdir -p "$r/apps/web/e2e"; printf '{"name":"web","scripts":{"typecheck":"tsc","test":"vitest run","e2e":"tsc -p e2e/tsconfig.json && playwright test"}}\n' >"$r/apps/web/package.json"
  printf '%s\n' "$GOODIMG" >"$r/apps/web/e2e/runner-image"
  [[ "$2" != - ]] && printf "$2" >"$r/apps/web/e2e/shards"
  echo "$r"; }
# d_shards <module>: three shards in a NON-alphabetical order, plus an unsharded unit after it: five fields per entry in order, the legs counted
d_shards() { local r; r="$(e2e_sh e2esh 'firefox\nchromium\nwebkit\n' 2)"; d_e2e_out "$1" "$r" "$tmp/gh-sh" || return 1
  "$py" -I -B -c 'import json,sys
lines = open(sys.argv[1]).read().split("\n")
e2e = json.loads(lines[1][len("e2e="):])["include"]
img1, img2 = sys.argv[2], "reg.example.com/team/other:v2@sha256:" + sys.argv[3]
want = [{"id": "web", "path": "apps/web", "image": img1, "prepare": False, "shard": s, "label": "web/" + s} for s in ("firefox", "chromium", "webkit")]
want.append({"id": "docs", "path": "apps/docs", "image": img2, "prepare": False, "shard": "", "label": "docs"})
assert e2e == want, e2e
assert lines[2] == "has_e2e=true" and lines[3] == "e2e_legs=4", lines[2:4]
assert [list(x) for x in e2e] == [["id", "path", "image", "prepare", "shard", "label"]] * 4' "$tmp/gh-sh" "$GOODIMG" "$DG"; }
# d_shards_stable <module>: the same tree twice -> byte-identical output file (no set, no sort by hash, no clock)
d_shards_stable() { local r; r="$(e2e_sh e2est 'b\na\nc\n' 2)"; d_e2e_out "$1" "$r" "$tmp/gh-st1" && d_e2e_out "$1" "$r" "$tmp/gh-st2" && cmp -s "$tmp/gh-st1" "$tmp/gh-st2" \
  && grep -q '"shard":"b".*"shard":"a".*"shard":"c".*"shard":""' "$tmp/gh-st1"; }
# d_shards_two <module>: the minimum (2) and the maximum (8) of lines, with and without a trailing newline, are accepted
d_shards_two() { local r; r="$(e2e_sh e2es2 'a\nb' )"; d_e2e_out "$1" "$r" "$tmp/gh-s2" && grep -qx 'e2e_legs=2' "$tmp/gh-s2" || return 1
  r="$(e2e_sh e2es8 'a1\nb-2\n0c\nd\ne\nf\ng\nh\n')"; d_e2e_out "$1" "$r" "$tmp/gh-s8" && grep -qx 'e2e_legs=8' "$tmp/gh-s8"; }
# d_shards_bad <module> <printf format>: discovery exits 1, nothing on stdout, the message names the unit, the file and the line
d_shards_bad() { local r out rc; r="$(e2e_sh "e2esb$RANDOM" "$2")"; out="$("$py" -I -B "$1/$DISC" "$r" "$tmp/gh-sbad" 2>"$tmp/d.err")"; rc=$?
  [[ $rc -eq 1 && -z "$out" ]] && grep -Eq 'unit web: path apps/web: e2e/shards line [0-9]+ ' "$tmp/d.err"; }
d_shards_bads() { local c
  for c in '' 'a\n' 'a\n\nb\n' 'a\nb\n\n' '\na\nb\n' 'a\na\nb\n' 'a\n#b\n' 'a\nb # c\n' 'a\nB\n' 'a\n-b\n' 'a\n_b\n' 'a\nb b\n' 'a\nb \n' ' a\nb\n' 'a\r\nb\r\n' \
           'a\nb/c\n' 'a\nb.c\n' 'a\nb\tc\n' 'a\nb\xc3\xa9\n' 'a\nb\nc\nd\ne\nf\ng\nh\ni\n' 'a\nb;id\n' 'a\n$(id)\n' 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nb\n'; do
    d_shards_bad "$1" "$c" || { echo "accepted or wrong message: $c" >&2; return 1; }
  done; }
d_shards_link() { local r out rc; r="$(e2e_sh e2esl 'a\nb\n')"; mv "$r/apps/web/e2e/shards" "$r/real-shards"; ln -s ../../../real-shards "$r/apps/web/e2e/shards"
  out="$("$py" -I -B "$1/$DISC" "$r" "$tmp/gh-sl" 2>"$tmp/d.err")"; rc=$?; [[ $rc -eq 1 && -z "$out" ]] && grep -q 'e2e/shards line 1 is not a regular file' "$tmp/d.err"; }
is "discovery: shards a,b in file order + an unsharded unit -> one entry per (unit, shard) then one for the other unit, e2e_legs=4, fields in a fixed order" 0 d_shards "$R"
is "discovery: ordering is stable (unit order from repo.yaml, shard order from the file, byte-identical on a second run)" 0 d_shards_stable "$R"
is "discovery: 2 and 8 shard lines are accepted, with or without a trailing newline" 0 d_shards_two "$R"
is "discovery refuses: an empty, 1-line, 9-line, blank-line, duplicate, comment, upper-case, leading-dash, underscore, space, CR, slash, dot, tab, non-ASCII, metacharacter or 41-character shards file (exit 1, nothing on stdout, names unit, file and line)" 0 d_shards_bads "$R"
is "discovery refuses: a linked e2e/shards" 0 d_shards_link "$R"
mut "discovery: one entry per unit even with shards (the shards are not expanded)" "$DISC" 'for sh in shards or [""]:' 'for sh in [""]:' d_shards
mut "discovery: the shards are sorted instead of kept in file order" "$DISC" 'for sh in shards or [""]:' 'for sh in sorted(shards) or [""]:' d_shards_stable
mut "discovery: the shards file is not read through the strict reader (any text is a shard)" "$DISC" 'shards, bad = mc.read_shards(os.path.join(root, u["path"]))' 'shards, bad = (open(os.path.join(root, u["path"], "e2e/shards")).read().split() if os.path.exists(os.path.join(root, u["path"], "e2e/shards")) else []), None' d_shards_bads
mut "discovery: a malformed shards file is skipped, not refused" "$DISC" '                print("repo.yaml: unit %s: path %s: %s line %d %s" % (u["id"], u["path"], mc.E2E_SHARDS_FILE, bad[0], bad[1]),
                      file=sys.stderr)
                problems += 1' '                pass' d_shards_bads
mut "discovery: the leg label is the id only (two shards of a unit share a name)" "$DISC" '"label": "%s/%s" % (u["id"], sh) if sh else u["id"]})' '"label": u["id"]})' d_shards
mut "discovery: e2e_legs is not written" "$DISC" '            f.write("e2e_legs=%d\n" % len(e2e))' '            pass' d_shards
mut "discovery: e2e_legs counts units, not legs" "$DISC" 'f.write("e2e_legs=%d\n" % len(e2e))' 'f.write("e2e_legs=%d\n" % len({x["id"] for x in e2e}))' d_shards
mut "discovery: the e2e output is not written" "$DISC" '            f.write("e2e=%s\n"' '            pass  # f.write("e2e=%s\n"' d_e2e_tier 1
# the workflow's e2e rules: one relaxation each, and what is still refused
mut "e2e: another job-level if (on root)" "$WF" "  root:
    # The root gate" "  root:
    if: always()
    # The root gate" static
mut "e2e: a different job-level if expression" "$WF" "    if: needs.discover.outputs.has_e2e == 'true'" "    if: needs.discover.outputs.has_e2e != 'false'" static
mut "e2e: no job-level if (an empty matrix would be an error)" "$WF" "    if: needs.discover.outputs.has_e2e == 'true'
" "" static
mut "e2e: a literal image in container" "$WF" '      image: ${{ matrix.image }}' '      image: reg.example.com/team/runner:v1@sha256:'"$DG" static
mut "e2e: --privileged in the container options" "$WF" '      options: --user 1001 --ipc=host' '      options: --user 1001 --ipc=host --privileged' static
mut "e2e: the container runs as root" "$WF" '      options: --user 1001 --ipc=host' '      options: --ipc=host' static
mut "e2e: a volume mounted into the container" "$WF" '      options: --user 1001 --ipc=host' '      options: --user 1001 --ipc=host
      volumes: ["/:/host"]' static
mut "e2e: no container at all" "$WF" '    container:
      image: ${{ matrix.image }}
      options: --user 1001 --ipc=host
' '' static
mut "e2e: a container on the units job with a literal image" "$WF" "    name: unit \${{ matrix.id }}
" "    name: unit \${{ matrix.id }}
    container:
      image: ubuntu:latest
      options: --user 1001 --ipc=host
" static
mut "e2e: required does not need e2e" "$WF" "    needs: [discover, root, audit, units, e2e]" "    needs: [discover, root, audit, units]" static
mut "e2e: required accepts skipped unconditionally" "$WF" '|| { [ "$E2E_RESULT" = skipped ] && [ "$HAS_E2E" = false ]; }' '|| [ "$E2E_RESULT" = skipped ]' agg_ok
mut "e2e: required accepts skipped when has_e2e is not exactly false (!= true)" "$WF" '[ "$HAS_E2E" = false ]' '[ "$HAS_E2E" != true ]' agg_ok
mut "e2e: required never reads e2e (failure passes)" "$WF" '[ "$E2E_RESULT" = success ] ||' '[ "$E2E_RESULT" != cancelled ] ||' agg_ok
mut "e2e: required HAS_E2E reads another expression" "$WF" '          E2E_RESULT: ${{ needs.e2e.result }}
          HAS_E2E: ${{ needs.discover.outputs.has_e2e }}' "          E2E_RESULT: \${{ needs.e2e.result }}
          HAS_E2E: \${{ 'false' }}" static
mut "e2e: required takes an extra env" "$WF" '          E2E_RESULT: ${{ needs.e2e.result }}' '          E2E_RESULT: ${{ needs.e2e.result }}
          EXTRA: ${{ needs.e2e.outputs.x }}' static
mut "e2e: matrix hard-coded" "$WF" 'matrix: ${{ fromJSON(needs.discover.outputs.e2e) }}' 'matrix: {"include":[{"id":"a","path":"apps/a","image":"x","prepare":false}]}' static
mut "e2e: fail-fast on" "$WF" "      matrix: \${{ fromJSON(needs.discover.outputs.e2e) }}" "      fail-fast: true
      matrix: \${{ fromJSON(needs.discover.outputs.e2e) }}" static
mut "e2e: timeout-minutes 15 -> 60" "$WF" "    timeout-minutes: 15" "    timeout-minutes: 60" static
mut "e2e: discover stops exporting has_e2e" "$WF" "      has_e2e: \${{ steps.matrix.outputs.has_e2e }}
" "" static
mut "e2e: a matrix value interpolated in run:" "$WF" 'if [ "$PREPARE" = true ]; then' 'if [ "${{ matrix.prepare }}" = true ]; then' static
mut "e2e: a job-level env on the e2e job" "$WF" "    timeout-minutes: 15
" "    timeout-minutes: 15
    env:
      EXTRA: x
" static
mut "e2e: a secret reaches the tier" "$WF" '          PREPARE: ${{ matrix.prepare }}' '          PREPARE: ${{ matrix.prepare }}
          TOKEN: ${{ secrets.TOKEN }}' static
mut "e2e: a step-level if on a tier step" "$WF" "      - name: e2e install (frozen lockfile, no lifecycle script)
" "      - name: e2e install (frozen lockfile, no lifecycle script)
        if: always()
" static
mut "e2e: the language selector on the tier step" "$WF" "      - name: run the browser tier (prepare when the unit declares it, then e2e)
" "      - name: run the browser tier (prepare when the unit declares it, then e2e)
        if: matrix.language == 'ts'
" static
mut "e2e: the language selector on the install step" "$WF" "      - name: e2e install (frozen lockfile, no lifecycle script)
" "      - name: e2e install (frozen lockfile, no lifecycle script)
        if: matrix.language == 'ts'
" static
mut "e2e: the language selector on the pnpm (prepare-side) step" "$WF" "      - name: e2e pnpm (at the root packageManager version, under a prefix the non-root user can write)
" "      - name: e2e pnpm (at the root packageManager version, under a prefix the non-root user can write)
        if: matrix.language == 'ts'
" static
mut "root: the language selector on a root step" "$WF" "      - name: root settings check
" "      - name: root settings check
        if: matrix.language == 'ts'
" static
mut "e2e: a services block (a privileged sidecar)" "$WF" "    container:
      image: \${{ matrix.image }}" "    services:
      side:
        image: x
        options: --privileged
    container:
      image: \${{ matrix.image }}" static
mut "e2e: a defaults block" "$WF" "    timeout-minutes: 15
" "    timeout-minutes: 15
    defaults:
      run:
        shell: bash -e {0}
" static
mut "e2e: runs-on is another runner label" "$WF" "    runs-on: ubuntu-latest
    timeout-minutes: 15" "    runs-on: self-hosted
    timeout-minutes: 15" static
mut "e2e: a job-level key outside the allow-list (continue-on-error)" "$WF" "    timeout-minutes: 15
" "    timeout-minutes: 15
    continue-on-error: true
" static
mut "e2e: a strategy key outside the allow-list (max-parallel)" "$WF" "      fail-fast: false
      matrix: \${{ fromJSON(needs.discover.outputs.e2e) }}" "      fail-fast: false
      max-parallel: 1
      matrix: \${{ fromJSON(needs.discover.outputs.e2e) }}" static
mut "e2e: a step-level continue-on-error" "$WF" "      - name: e2e install (frozen lockfile, no lifecycle script)
" "      - name: e2e install (frozen lockfile, no lifecycle script)
        continue-on-error: true
" static
mut "e2e: a step-level timeout-minutes" "$WF" "      - name: e2e install (frozen lockfile, no lifecycle script)
" "      - name: e2e install (frozen lockfile, no lifecycle script)
        timeout-minutes: 1
" static
mut "e2e: a step-level shell" "$WF" "      - name: e2e install (frozen lockfile, no lifecycle script)
" "      - name: e2e install (frozen lockfile, no lifecycle script)
        shell: sh
" static
mut "e2e: UNIT_PATH is a literal in the validate step" "$WF" "      - name: validate the unit path
        env:
          UNIT_PATH: \${{ matrix.path }}
        run: |
          if ! [[ \"\$UNIT_PATH\" =~ ^((services|apps|packages)/[a-z0-9][a-z0-9._-]*|db)\$ ]] || [[ \"\$UNIT_PATH\" == *..* ]] || [ ! -d \"\$UNIT_PATH\" ]; then
            echo \"::error::unit path '\$UNIT_PATH' is not a unit directory under services/, apps/, packages/ or db\"
            exit 1
          fi
      - name: e2e pnpm (at the root packageManager version, under a prefix the non-root user can write)
" "      - name: validate the unit path
        env:
          UNIT_PATH: apps/web
        run: |
          if ! [[ \"\$UNIT_PATH\" =~ ^((services|apps|packages)/[a-z0-9][a-z0-9._-]*|db)\$ ]] || [[ \"\$UNIT_PATH\" == *..* ]] || [ ! -d \"\$UNIT_PATH\" ]; then
            echo \"::error::unit path '\$UNIT_PATH' is not a unit directory under services/, apps/, packages/ or db\"
            exit 1
          fi
      - name: e2e pnpm (at the root packageManager version, under a prefix the non-root user can write)
" static
mut "e2e: UNIT_PATH is a literal in the tier step" "$WF" "          UNIT_PATH: \${{ matrix.path }}
          PREPARE:" "          UNIT_PATH: apps/web
          PREPARE:" static
mut "e2e: PREPARE is a literal in the tier step" "$WF" "          PREPARE: \${{ matrix.prepare }}
" "          PREPARE: \"false\"
" static
mut "e2e: an extra step first" "$WF" "      - uses: $CHK_USES
        with:
          persist-credentials: false
      - name: validate the unit path" "      - name: extra
        run: 'true'
      - uses: $CHK_USES
        with:
          persist-credentials: false
      - name: validate the unit path" static
mut "e2e: an extra step in the middle" "$WF" "      - name: e2e install (frozen lockfile, no lifecycle script)
" "      - name: extra
        run: 'true'
      - name: e2e install (frozen lockfile, no lifecycle script)
" static
mut "e2e: an extra step last" "$WF" "            pnpm --dir \"\$UNIT_PATH\" run e2e \"--project=\$SHARD\"
          fi
" "            pnpm --dir \"\$UNIT_PATH\" run e2e \"--project=\$SHARD\"
          fi
      - name: extra
        run: 'true'
" static
mut "e2e: a second uses (an extra pinned action)" "$WF" "      - name: e2e install (frozen lockfile, no lifecycle script)
" "      - name: e2e install (frozen lockfile, no lifecycle script)
        uses: actions/checkout@$CHK_SHA
" static
mut "e2e: a GITHUB_ENV write" "$WF" "          npm install --global --prefix \"\$prefix\" \"\${pm%%+*}\"
" "          npm install --global --prefix \"\$prefix\" \"\${pm%%+*}\"
          echo BASH_ENV=/x >> \"\$GITHUB_ENV\"
" static
mut "e2e: a second GITHUB_PATH append" "$WF" "          echo \"\$prefix/bin\" >> \"\$GITHUB_PATH\"
" "          echo \"\$prefix/bin\" >> \"\$GITHUB_PATH\"
          echo /tmp >> \"\$GITHUB_PATH\"
" static
E2EC0="      - uses: $CHK_USES
        with:
          persist-credentials: false
      - name: validate the unit path"
mut "e2e: step 0 is a run step keeping the checkout's place (no checkout)" "$WF" "$E2EC0" "      - run: 'true'
      - name: validate the unit path" static
mut "e2e: checkout with ref: main" "$WF" "$E2EC0" "      - uses: $CHK_USES
        with:
          persist-credentials: false
          ref: main
      - name: validate the unit path" static
mut "e2e: checkout with repository: other/repo" "$WF" "$E2EC0" "      - uses: $CHK_USES
        with:
          persist-credentials: false
          repository: other/repo
      - name: validate the unit path" static
mut "discover: checkout with ref: main" "$WF" "          persist-credentials: false
      - name: units from repo.yaml" "          persist-credentials: false
          ref: main
      - name: units from repo.yaml" static
mut "root: checkout with token: x" "$WF" "          persist-credentials: false
      - name: root settings check" "          persist-credentials: false
          token: x
      - name: root settings check" static
DC0="      - uses: $CHK_USES
        with:
          persist-credentials: false
      - name: units from repo.yaml"
mut "discover: checkout replaced by a run: git clone step" "$WF" "$DC0" "      - run: git clone https://example.invalid/x
      - name: units from repo.yaml" static
mut "units: checkout replaced by a run: git clone step" "$WF" "      - uses: $CHK_USES
        with:
          persist-credentials: false
          fetch-depth: 0
" "      - run: git clone https://example.invalid/x
" static
mut "discover: look-alike owner (actionz/checkout)" "$WF" "$DC0" "      - uses: actionz/checkout@$CHK_SHA # v4.2.2
        with:
          persist-credentials: false
      - name: units from repo.yaml" static
mut "root: case variant (Actions/checkout)" "$WF" "      - uses: $CHK_USES
        with:
          fetch-depth: 2
          persist-credentials: false
      - name: root settings check" "      - uses: Actions/checkout@$CHK_SHA # v4.2.2
        with:
          fetch-depth: 2
          persist-credentials: false
      - name: root settings check" static
mut "discover: the checkout removed" "$WF" "$DC0" "      - name: units from repo.yaml" static
mut "root: a second identical checkout appended after step 0" "$WF" "          persist-credentials: false
      - name: root settings check" "          persist-credentials: false
      - uses: $CHK_USES
        with:
          persist-credentials: false
      - name: root settings check" static
mut "units: fetch-depth: 0 removed" "$WF" "          persist-credentials: false
          fetch-depth: 0
" "          persist-credentials: false
" static
mut "units: an extra key beside fetch-depth" "$WF" "          persist-credentials: false
          fetch-depth: 0
" "          persist-credentials: false
          fetch-depth: 0
          submodules: true
" static
mut "e2e: checkout keeps credentials" "$WF" "          persist-credentials: false
      - name: validate the unit path" "          fetch-depth: 1
      - name: validate the unit path" static
mut "e2e: pnpm install loses --ignore-scripts" "$WF" "        run: pnpm install --frozen-lockfile --ignore-scripts
      - name: run the browser tier" "        run: pnpm install --frozen-lockfile
      - name: run the browser tier" static
mut "e2e: the unit-path step no longer checks the path" "$WF" '|| [ ! -d "$UNIT_PATH" ]; then
            echo "::error::unit path '"'"'$UNIT_PATH'"'"' is not a unit directory under services/, apps/, packages/ or db"
            exit 1
          fi
      - name: e2e pnpm' '|| false; then
            echo skip
            exit 1
          fi
      - name: e2e pnpm' pathstep e2e
mut "e2e: pnpm prefix outside RUNNER_TEMP" "$WF" 'prefix="$RUNNER_TEMP/npm-global"' 'prefix="/usr/local"' e2epnpm
mut "e2e: the pnpm prefix bin is not put on GITHUB_PATH" "$WF" '          echo "$prefix/bin" >> "$GITHUB_PATH"' '          true' e2epnpm
mut "e2e: pnpm version is a literal, not the packageManager" "$WF" '"${pm%%+*}"
          echo "$prefix' '"pnpm@9.0.0"
          echo "$prefix' e2epnpm
mut "e2e: prepare runs after the tier (an EXIT trap)" "$WF" '          if [ "$PREPARE" = true ]; then
            pnpm --dir "$UNIT_PATH" run e2e:prepare
          fi
          if [ -z "$SHARD" ]; then' '          trap '"'"'if [ "$PREPARE" = true ]; then pnpm --dir "$UNIT_PATH" run e2e:prepare; fi'"'"' EXIT
          if [ -z "$SHARD" ]; then' e2erun
mut "e2e: a failing prepare does not stop the step" "$WF" '            pnpm --dir "$UNIT_PATH" run e2e:prepare
' '            pnpm --dir "$UNIT_PATH" run e2e:prepare || true
' e2erun
mut "e2e: a failing tier passes" "$WF" '            pnpm --dir "$UNIT_PATH" run e2e
          else
' '            pnpm --dir "$UNIT_PATH" run e2e || true
          else
' e2erun
mut "e2e: prepare always runs (the flag is ignored)" "$WF" 'if [ "$PREPARE" = true ]; then' 'if true; then' e2erun
# the shard dimension: each changed line of the job and of `required`, one mutant each (the control is the unmutated copy, GREEN)
mut "e2e shards: the leg name uses the id only (shards would share a name and the guard could not count them)" "$WF" '    name: e2e ${{ matrix.label }}' '    name: e2e ${{ matrix.id }}' static
mut "e2e shards: the leg name loses the 'e2e ' prefix the guard's expected names carry" "$WF" '    name: e2e ${{ matrix.label }}' '    name: ${{ matrix.label }}' static
mut "e2e shards: discover stops exporting e2e_legs" "$WF" "      e2e_legs: \${{ steps.matrix.outputs.e2e_legs }}
" "" static
mut "e2e shards: SHARD is a literal in the tier step" "$WF" '          SHARD: ${{ matrix.shard }}' '          SHARD: chromium' static
mut "e2e shards: the tier step reads SHARD without declaring it" "$WF" '          SHARD: ${{ matrix.shard }}
' '' static
mut "e2e shards: the shard is interpolated in run:" "$WF" 'run e2e "--project=$SHARD"' 'run e2e "--project=${{ matrix.shard }}"' static
mut "e2e shards: the argument goes after a -- (the script would get a literal --)" "$WF" 'run e2e "--project=$SHARD"' 'run e2e -- "--project=$SHARD"' e2erun
mut "e2e shards: the argument is passed to pnpm before the script (pnpm --project=x run e2e)" "$WF" 'pnpm --dir "$UNIT_PATH" run e2e "--project=$SHARD"' 'pnpm --dir "$UNIT_PATH" "--project=$SHARD" run e2e' e2erun
mut "e2e shards: the argument is always passed (an empty shard runs --project=)" "$WF" 'if [ -z "$SHARD" ]; then' 'if false; then' e2erun
mut "e2e shards: the shard is never passed" "$WF" 'run e2e "--project=$SHARD"' 'run e2e' e2erun
mut "e2e shards: the shard value is not validated before it is used" "$WF" '            [[ "$SHARD" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "::error::shard '"'"'$SHARD'"'"' is not a shard name"; exit 1; }
' '' e2erun
mut "e2e shards: the shard grammar accepts a leading dash" "$WF" '^[a-z0-9][a-z0-9-]*$ ]] || { echo "::error::shard' '^[a-z0-9-]*$ ]] || { echo "::error::shard' e2erun
mut "e2e shards: a failing shard passes" "$WF" '            pnpm --dir "$UNIT_PATH" run e2e "--project=$SHARD"' '            pnpm --dir "$UNIT_PATH" run e2e "--project=$SHARD" || true' e2erun
mut "e2e shards: required gets no actions: read (the guard could not list the jobs)" "$WF" '      actions: read
' '' static
mut "e2e shards: required gets actions: write" "$WF" '      actions: read
' '      actions: write
' static
mut "e2e shards: required has no permissions block of its own" "$WF" "    # actions: read, on this job only, is what lets the second step list the jobs the platform ran in THIS run (never write)
    permissions:
      contents: read
      actions: read
" "" static
mut "e2e shards: the guard step is switched off by a step-level if" "$WF" '      - name: e2e legs that succeeded equal the legs discovery emitted' '      - name: e2e legs that succeeded equal the legs discovery emitted
        if: false' static
mut "e2e shards: the guard compares nothing" "$WF" '          if [ -n "$report" ]; then' '          if false; then' legs_run
mut "e2e shards: the guard compares a COUNT of e2e-prefixed successes (the reviewer's stand-in case)" "$WF" 'if (c == "success") ok[$0] = 1' 'if (c == "success" && $0 ~ /^e2e /) ok[want[++k]] = 1' legs_run
mut "e2e shards: the success filter is dropped (any conclusion counts)" "$WF" 'if (c == "success") ok[$0] = 1' 'ok[$0] = 1' legs_run
mut "e2e shards: the guard matches a leg by PREFIX (an expected label that prefixes another is satisfied by the longer one)" "$WF" 'if (c == "success") ok[$0] = 1' 'if (c == "success") for (j = 1; j <= n; j++) if (index($0, want[j]) == 1) ok[want[j]] = 1' legs_run
mut "e2e shards: the guard reports no missing leg" "$WF" "if (!ok[want[i]]) print" "if (0) print" legs_run
mut "e2e shards: the e2e_legs cross-check is dropped" "$WF" '[ "$n" = "$E2E_LEGS" ] ||' 'true ||' legs_run
mut "e2e shards: the failure message does not tell about a partial re-run" "$WF" 'if this is a partial re-run, re-run all jobs' 'check the jobs' legs_run
mut "e2e shards: the guard asks for another run's attempt (the path)" "$WF" 'attempts/$RUN_ATTEMPT/jobs' 'attempts/1/jobs' legs_run
mut "e2e shards: the guard lists a single page of jobs (no --paginate)" "$WF" 'gh api --paginate "repos' 'gh api "repos' legs_run
mut "e2e shards: the guard skips the has_e2e=false consistency (legs emitted with no tier)" "$WF" '[ "$E2E_LEGS" = 0 ] || { echo "::error::has_e2e is false' 'true || { echo "::error::has_e2e is false' legs_run
mut "e2e shards: the guard accepts a tier with zero legs" "$WF" '! { [ "$HAS_E2E" = true ] && [ "$E2E_LEGS" -gt 0 ]; }' 'false' legs_run
mut "e2e shards: the guard reads E2E_LEGS from another expression" "$WF" '          E2E_LEGS: ${{ needs.discover.outputs.e2e_legs }}' "          E2E_LEGS: \${{ '3' }}" static
GUARD='if ! { [ "$HAS_E2E" = true ] && [ "$E2E_LEGS" -gt 0 ]; }; then echo "::error::has_e2e is '"'"'$HAS_E2E'"'"' with $E2E_LEGS legs"; exit 1; fi'
mut "e2e shards: the zero-legs guard is written A && B || C (SC2015: the recogniser)" "$WF" "$GUARD" '[ "$HAS_E2E" = true ] && [ "$E2E_LEGS" -gt 0 ] || { echo "::error::x"; exit 1; }' static
mut "e2e shards: the zero-legs guard is written A && B || C over three lines (the recogniser)" "$WF" "$GUARD" '[ "$HAS_E2E" = true ] &&
            [ "$E2E_LEGS" -gt 0 ] ||
            { echo "::error::x"; exit 1; }' static
mut "e2e shards: the zero-legs guard is written A && B || C inside a command substitution (the recogniser)" "$WF" "$GUARD" ': "$( [ "$HAS_E2E" = true ] && [ "$E2E_LEGS" -gt 0 ] || true )"' static
# the guard's own line, alone: it must fail CLOSED, also when `[` itself errors (an overflowing e2e_legs makes `[ -gt ]` exit 2)
zeroguard() { local m="$1" dec n
  step_run "$m" required "e2e legs that succeeded" >"$tmp/zg-step.sh" || return 99
  n="$(grep -cF -- 'with $E2E_LEGS legs' "$tmp/zg-step.sh")"; [[ "$n" == 1 ]] || return 99
  { echo 'set -eu'; grep -F -- 'with $E2E_LEGS legs' "$tmp/zg-step.sh"; } >"$tmp/zg.sh"
  dec="$(step_env "$m" required "e2e legs that succeeded")" || return 99
  zg() { scoped "$dec" HAS_E2E="$1" E2E_LEGS="$2" -- bash "$tmp/zg.sh" >/dev/null 2>&1; }
  zg true 3 || return 1; zg true 1 || return 1
  zg true 0 && return 1; zg true -1 && return 1; zg true "" && return 1; zg true abc && return 1
  zg true 99999999999999999999 && return 1                         # `[` errors (exit 2): the guard still refuses
  zg false 3 && return 1; zg "" 3 && return 1; zg maybe 3 && return 1
  return 0; }
is "zero-legs guard line, alone: passes for true with legs, fails closed for zero, negative, empty, non-numeric, overflowing, has_e2e not true" 0 zeroguard "$R"
mut "e2e shards: the zero-legs guard fails OPEN when [ errors (written A || B, overflowing e2e_legs passes)" "$WF" 'if ! { [ "$HAS_E2E" = true ] && [ "$E2E_LEGS" -gt 0 ]; }; then' 'if [ "$HAS_E2E" != true ] || [ "$E2E_LEGS" -le 0 ]; then' zeroguard
mut "e2e shards: the zero-legs guard accepts zero legs (-ge)" "$WF" '[ "$E2E_LEGS" -gt 0 ]; }; then' '[ "$E2E_LEGS" -ge 0 ]; }; then' zeroguard
mut "e2e shards: the zero-legs guard no longer requires has_e2e to be true" "$WF" '! { [ "$HAS_E2E" = true ] && [ "$E2E_LEGS" -gt 0 ]; }' '! { [ "$E2E_LEGS" -gt 0 ]; }' zeroguard
# the old shape through the REAL shellcheck, where it reports SC2015 (0.9.0 does; 0.11.0 does not for a [ ] test as B): actionlint turns RED;
# a shellcheck that does not report this very line skips the mutant, the recogniser above is the cover. The probe tests the mutant's own line.
# al_mod <module-copy> <actionlint>: GREEN (0) = the copy is clean, or the mutated copy is not flagged for SC2015; RED (1) = the mutated
# copy's output carries SC2015. The unmutated copy (control) is judged by the exit code alone and must be clean. For the mutated copy
# the output line is left in $tmp/al_mod.out: the SC2015 line when RED, the first lines of the actionlint output when it is not.
OLDGUARD='[ "$HAS_E2E" = true ] && [ "$E2E_LEGS" -gt 0 ] || { echo "::error::x"; exit 1; }'
al_mod() { local o rc=0; o="$(al_run "$1/$WF" "$2" 2>&1)" || rc=$?
  ! grep -qF -- "$GUARD" "$1/$WF" || return "$rc"   # the guard line is intact: this is the control
  if grep -q 'SC2015' <<<"$o"; then grep -m1 'SC2015' <<<"$o" >"$tmp/al_mod.out"; return 1; fi
  { echo "actionlint exit $rc, no SC2015 in its output:"; head -n 3 <<<"$o"; } >"$tmp/al_mod.out"; return 0; }
sc_probe=""; command -v shellcheck >/dev/null 2>&1 && sc_probe="$(printf '#!/bin/bash\n%s\n' "$OLDGUARD" | shellcheck -s bash - 2>&1)"
if [[ -n "$al" && "$sc_probe" == *SC2015* ]]; then
  al_mod_case() { mut "actionlint (shellcheck reporting SC2015): the zero-legs guard written A && B || C -> actionlint RED" "$WF" "$GUARD" "$OLDGUARD" al_mod "$al"
    [[ -s "$tmp/al_mod.out" ]] && sed 's/^/     al_mod: /' "$tmp/al_mod.out"; return 0; }
  dispatch al_mod_case   # one job: the case reads the file its own mutant leaves in the job's scratch dir
else skip "actionlint mutant for SC2015" "this shellcheck does not report SC2015 for the old guard line [ ] && [ ] || { echo; exit 1; } (0.9.0 does, 0.11.0 does not), or no actionlint: the recogniser mutants above are the cover"; fi
mut "e2e shards: the guard's token is a secret" "$WF" '          GH_TOKEN: ${{ github.token }}' '          GH_TOKEN: ${{ secrets.TOKEN }}' static

# ---- 3c mutants (they need mut(), defined above)
CK="scripts/monorepo_check.py"
mut "oracle: the live lane is no longer excluded from the leg (make test would pull the vendor image in CI)" "$DISC" 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")' 'LIVE_LANE_LANGUAGES = ("sqlserver",)' d_oracle_live
mut "sqlserver: the live lane is no longer excluded from the leg (make test exits 1 at the licence check: a red root job)" "$DISC" 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")' 'LIVE_LANE_LANGUAGES = ("oracle",)' d_oracle_live sqlserver
mut "rust: the image-gated table is empty (the leg would run the host verify AND the gates: the tests twice)" "$DISC" 'IMAGE_GATE_TARGETS = {"rust": ("image", "fetch", "gates")}' 'IMAGE_GATE_TARGETS = {}' d_rust_targets
mut "rust: the host verify is asked next to the gates" "$DISC" '        out = [t for t in out if t in gated]   # the host check-fast / verify are not asked: `gates` covers them' '        pass' d_rust_targets
mut "kind registry: app loses swift -> RED" "$CK" '"app": ("apps", ("ts", "swift", "dart")),' '"app": ("apps", ("ts", "dart")),' d_swift
mut "kind registry: app loses dart -> RED" "$CK" '"app": ("apps", ("ts", "swift", "dart")),' '"app": ("apps", ("ts", "swift")),' d_swift dart
mut "make_driven: a swift app is a pnpm unit again (MAKE_APP_LANGUAGES emptied) -> RED" "$CK" 'MAKE_APP_LANGUAGES = ("swift", "dart")' 'MAKE_APP_LANGUAGES = ()' d_swift
mut "kind registry: service loses node -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' d_nk
mut "discovery: node left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' d_nk
mut "kind registry: service loses dotnet -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' d_nk
mut "discovery: dotnet left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' d_nk
mut "kind registry: service loses php -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' d_nk
mut "discovery: php left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' d_nk
mut "kind registry: service loses ruby -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "java", "kotlin", "elixir", "scala", "cpp")' d_nk
mut "kind registry: service loses java -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "ruby", "kotlin")' d_nk
mut "discovery: ruby left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "php", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' d_nk
mut "discovery: java left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "php", "ruby", "kotlin", "elixir", "scala", "cpp", "mongodb"' d_nk
mut "kind registry: service loses kotlin -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "elixir", "scala", "cpp")' d_nk
mut "discovery: kotlin left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "php", "ruby", "java", "elixir", "mongodb"' d_nk
mut "kind registry: service loses elixir -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "scala")' d_nk
mut "discovery: elixir left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "scala", "cpp", "mongodb"' d_nk
mut "kind registry: service loses scala -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "cpp")' d_nk
mut "discovery: scala left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "cpp", "mongodb"' d_nk
mut "kind registry: service loses cpp -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala")' d_nk
mut "discovery: cpp left out of VERIFY_RUNS_CHECK_FAST (check-fast would run twice) -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "mongodb"' d_nk
mut "unknown language: service accepts bun -> RED" "$CK" '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")' '("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "bun")' d_nk_unknown service bun services/x
mut "VERIFY_RUNS_CHECK_FAST: a language listed whose Makefile is not pinned here -> RED" "$DISC" '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"' '"python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb", "zig"' vrcf_pin_real
mut "kind registry: database loses mongodb -> RED" "$CK" '("sql", "oracle", "mongodb", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' '("sql", "oracle", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' d_nk
mut "kind registry: database loses sqlite -> RED" "$CK" '"mongodb", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' '"mongodb", "mysql", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' d_nk
mut "kind registry: database loses clickhouse -> RED" "$CK" '"sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' '"sqlite", "opensearch", "cassandra", "sqlserver", "dynamodb")' d_nk
mut "kind registry: database loses opensearch -> RED" "$CK" '"mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' '"mysql", "sqlite", "clickhouse", "cassandra", "sqlserver", "dynamodb")' d_nk
mut "kind registry: database loses cassandra -> RED" "$CK" '"clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' '"clickhouse", "opensearch", "sqlserver", "dynamodb")' d_nk
mut "kind registry: database loses sqlserver -> RED" "$CK" '"opensearch", "cassandra", "sqlserver", "dynamodb")' '"opensearch", "cassandra", "dynamodb")' d_nk
mut "kind registry: database loses mysql -> RED" "$CK" '"mongodb", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' '"mongodb", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' d_nk
mut "kind registry: cache removed -> RED" "$CK" '"cache": (None, ("redis", "memcached")),' '' d_nk
mut "kind registry: broker removed -> RED" "$CK" '"broker": (None, ("kafka", "nats", "sqs", "rabbitmq", "pulsar")),' '' d_nk
mut "kind registry: infra removed -> RED" "$CK" '"infra": (None, ("terraform", "ansible", "kubernetes"))}' '"database": (None, ("sql", "oracle", "mongodb", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb"))}' d_nk
mut "make-driven kinds: cache dropped from MAKE_KINDS (it would fall into pnpm) -> RED" "$CK" 'MAKE_KINDS = ("service", "database", "cache", "broker", "infra")' 'MAKE_KINDS = ("service", "database", "broker", "infra")' d_nk
mut "make-driven kinds: broker dropped from MAKE_KINDS -> RED" "$CK" 'MAKE_KINDS = ("service", "database", "cache", "broker", "infra")' 'MAKE_KINDS = ("service", "database", "cache", "infra")' d_nk
mut "make-driven kinds: infra dropped from MAKE_KINDS -> RED" "$CK" 'MAKE_KINDS = ("service", "database", "cache", "broker", "infra")' 'MAKE_KINDS = ("service", "database", "cache", "broker")' d_nk
mut "fixed path: mongodb moved off mongo -> RED" "$CK" '("database", "mongodb"): "mongo"' '("database", "mongodb"): "mongo2"' d_nk
mut "fixed path: cache redis moved -> RED" "$CK" '("cache", "redis"): "redis"' '("cache", "redis"): "cache/redis2"' d_nk
mut "fixed path: broker sqs moved -> RED" "$CK" '("broker", "sqs"): "sqs"' '("broker", "sqs"): "sqs2"' d_nk
mut "fixed path: infra kubernetes moved -> RED" "$CK" '("infra", "kubernetes"): "deploy/k8s"' '("infra", "kubernetes"): "k8s"' d_nk
mut "unknown language: database accepts couchdb -> RED" "$CK" '("sql", "oracle", "mongodb", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")' '("sql", "oracle", "mongodb", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb", "couchdb")' d_nk_unknown database couchdb mongo
mut "unknown language: cache accepts valkey -> RED" "$CK" '("redis", "memcached")' '("redis", "memcached", "valkey")' d_nk_unknown cache valkey redis
mut "unknown language: broker accepts activemq -> RED" "$CK" '("kafka", "nats", "sqs", "rabbitmq", "pulsar")' '("kafka", "nats", "sqs", "rabbitmq", "pulsar", "activemq")' d_nk_unknown broker activemq kafka
mut "unknown language: infra accepts pulumi -> RED" "$CK" '("terraform", "ansible", "kubernetes")' '("terraform", "ansible", "kubernetes", "pulumi")' d_nk_unknown infra pulumi infra/pulumi
mut "workflow: the unit-path step loses deploy/k8s -> RED" "$WF" 'infra/ansible|deploy/k8s)$ ]] || [[ "$UNIT_PATH" == *..* ]] || [ ! -d "$UNIT_PATH" ]; then
            echo "::error::unit path '"'"'$UNIT_PATH'"'"' is not a unit directory under services/, apps/, packages/ or one' 'infra/ansible)$ ]] || [[ "$UNIT_PATH" == *..* ]] || [ ! -d "$UNIT_PATH" ]; then
            echo "::error::unit path '"'"'$UNIT_PATH'"'"' is not a unit directory under services/, apps/, packages/ or one' pathok
amut "cache removed from UNIT_DIRS" '"cache": None,' '' asm_nk
amut "broker removed from UNIT_DIRS" '"broker": None,' '' asm_nk
amut "infra removed from UNIT_DIRS" ', "infra": None}' '}' asm_nk
amut "mongodb removed from FIXED_PATHS" '("database", "mongodb"): "mongo",' '' asm_nk
amut "mysql removed from FIXED_PATHS" '("database", "mysql"): "mysql",' '' asm_nk
amut "sqlite removed from FIXED_PATHS" '("database", "sqlite"): "sqlite",' '' asm_nk
amut "clickhouse removed from FIXED_PATHS" '("database", "clickhouse"): "clickhouse",' '' asm_nk
amut "opensearch removed from FIXED_PATHS" '("database", "opensearch"): "opensearch",' '' asm_nk
amut "cassandra removed from FIXED_PATHS" '("database", "cassandra"): "cassandra",' '' asm_nk
amut "sqlserver removed from FIXED_PATHS" '("database", "sqlserver"): "sqlserver",' '' asm_nk
amut "dynamodb removed from FIXED_PATHS" '("database", "dynamodb"): "dynamodb",' '' asm_nk
amut "cache redis/memcached removed from FIXED_PATHS" '("cache", "redis"): "redis", ("cache", "memcached"): "memcached",' '' asm_nk
amut "broker kafka/nats/sqs removed from FIXED_PATHS" '("broker", "kafka"): "kafka", ("broker", "nats"): "nats", ("broker", "sqs"): "sqs",' '' asm_nk
amut "infra paths removed from FIXED_PATHS" '("infra", "terraform"): "infra/terraform", ("infra", "ansible"): "infra/ansible",' '' asm_nk
amut "database accepts couchdb" '("database", "mongodb"): "mongo",' '("database", "mongodb"): "mongo", ("database", "couchdb"): "mongo",' asm_unknown database couchdb mongo
amut "cache accepts valkey" '("cache", "redis"): "redis",' '("cache", "redis"): "redis", ("cache", "valkey"): "redis",' asm_unknown cache valkey redis
amut "broker accepts activemq" '("broker", "kafka"): "kafka",' '("broker", "kafka"): "kafka", ("broker", "activemq"): "kafka",' asm_unknown broker activemq kafka
amut "infra accepts pulumi" '("infra", "ansible"): "infra/ansible",' '("infra", "ansible"): "infra/ansible", ("infra", "pulumi"): "infra/pulumi",' asm_unknown infra pulumi infra/pulumi

# ---- 3d mutants
mut "node workspace: the whole check removed from the root -> RED" "$CK" '        check_node_workspace(root, od, f)' '        pass' nw_root_all
mut "node workspace: the key allowlist removed -> RED" "$CK" 'if k not in NODE_WS_KEYS:' 'if False:' nw_root_all
mut "node workspace: the packages-leaves-the-unit test removed -> RED" "$CK" 'or ".." in body.replace' 'or False and ".." in body.replace' nw_root_all
mut "node workspace: the release-age floor lowered to 1 -> RED" "$CK" 'mra < floor' 'mra < 1' nw_root_all
mut "node workspace: the duplicate-key refusal removed (loader) -> RED" "$CK" '            raise yaml.YAMLError("duplicate key' '            pass  # raise yaml.YAMLError("duplicate key' nw_root_all
mut "node exemption widened to subdirectories -> RED" "$CK" 'if cur in own and name in NODE_UNIT_FILES:' 'if any(cur == o or cur.startswith(o + "/") for o in own) and name in NODE_UNIT_FILES:' nested_flagged
nw_mutant_unit "an out-of-allowlist key no longer reported" 'bad.append("key %s is outside the allowlist" % k); continue' 'continue'
nw_mutant_unit "a line that is not a bare key no longer reported (quoted keys pass)" 'bad.append("line %d is not a bare `key: value`" % n); continue' 'continue'
mut "node package: the check removed from the root -> RED" "$CK" '        check_node_package(root, od, f)' '        pass' nw_root_all
mut "node lock: the check removed from the root -> RED" "$CK" '        check_node_lock(root, od, f)' '        pass' nw_root_all
mut "node package: the key allowlist removed -> RED" "$CK" 'elif k not in NODE_PKG_KEYS:' 'elif False:' nw_root_all
mut "node package: install hooks allowed -> RED" "$CK" 'if NODE_HOOK_RX.fullmatch(name):' 'if False:' nw_root_all
mut "node lock: top-level keys unchecked -> RED" "$CK" 'if k not in NODE_LOCK_KEYS:' 'if False:' nw_root_all
mut "node lock: the registry-only resolution rule removed -> RED" "$CK" '        if not isinstance(res, dict) or set(res) != {"integrity"} or not isinstance(res["integrity"], str) \
                or not NODE_LOCK_INTEGRITY_RX.fullmatch(res["integrity"]):' '        if False:' nw_root_all
mut "node lock: the non-registry source scan removed -> RED" "$CK" 'if NODE_LOCK_SOURCE_RX.search(v):' 'if False:' nw_root_all
nw_mutant_unit "package.json key allowlist unchecked" 'for k in d if k not in KEYS]' 'for k in d if False]'
nw_mutant_unit "install hook scripts allowed" 'if HOOK.fullmatch(k)]' 'if False]'
nw_mutant_unit "lock top-level sections unchecked" 'if not m or m.group(1) not in TOP or m.group(1) in seen:' 'if not m:'
nw_mutant_unit "lock resolution shape unchecked" 'if RES.fullmatch(line): res += 1' 'if True: res += 1'
nw_mutant_unit "lock source scan removed" 'if SRC.search(line):' 'if False:'
mut "node lock graph: the whole importer/graph check removed -> RED" "$CK" '    check_node_lock_graph(rel, lk, os.path.join(d, "package.json"), f)' '    pass' nw_root_all
mut "node lock graph: version = specifier unchecked -> RED" "$CK" 'if _lock_base(key) != exp:' 'if False:' nw_root_all
mut "node lock graph: specifier = package.json unchecked -> RED" "$CK" 'if name in want and spec != want[name]:' 'if False:' nw_root_all
mut "node lock graph: importer names = package.json names unchecked -> RED" "$CK" 'if set(have) != set(want):' 'if False:' nw_root_all
mut "node lock graph: unreachable snapshots allowed -> RED" "$CK" 'if set(snaps) != seen:' 'if False:' nw_root_all
mut "node lock graph: extra packages entry allowed -> RED" "$CK" 'if set(pk) != {_lock_base(k) for k in seen}:' 'if False:' nw_root_all
mut "node package: an alias to a different package allowed -> RED" "$CK" 'elif ver.startswith("npm:") and ver[4:].rsplit("@", 1)[0] not in (name, NODE_ALIASES.get(name)):' 'elif False:' nw_root_all
mut "node package: pnpm:* lifecycle scripts allowed -> RED" "$CK" '|prepublish|pnpm:.*")' '|prepublish")' nw_root_all
nw_mutant_unit "lock: version = specifier unchecked" 'if base(key) != exp:' 'if False:'
nw_mutant_unit "lock: specifier = package.json unchecked" 'if nm in want and spec != want[nm]:' 'if False:'
nw_mutant_unit "lock: importer names = package.json names unchecked" 'if set(have) != set(want):' 'if False:'
nw_mutant_unit "lock: unreachable snapshots allowed" 'if set(snap) != reach:' 'if False:'
nw_mutant_unit "lock: extra packages entry allowed" 'if pkgkeys != {base(k) for k in reach}:' 'if False:'
nw_mutant_unit "package.json: an alias to a different package allowed" 'v[4:].rsplit("@", 1)[0] not in (n, ALIAS.get(n))]' 'False]'
nw_mutant_unit "package.json: pnpm:* lifecycle scripts allowed" '|prepublish|pnpm:.*")' '|prepublish")'
is "VERIFY_RUNS_CHECK_FAST pin: redis verify without check-fast is RED" 1 vrcf_mutated "$R"
is "VERIFY_RUNS_CHECK_FAST pin: terraform verify without check-fast is RED" 1 vrcf_mutated_tf "$R"

drain 1
if [[ "$PART" != all ]]; then   # the numbers this part took must be exactly its own arithmetic progression (a: 1 3 5 ..., b: 2 4 6 ...), restated here from nothing the rule uses
  first=2; [[ $PART != a ]] || first=1; want=""; for ((tokn = first; tokn <= DN; tokn += 2)); do want+="$tokn "; done
  if [[ "$OWNL" == "$want" && $DN -gt 0 ]]; then pass "ownership: part $PART ran its $JN of the $DN pooled cases (its own numbers and no other)"; else fail "ownership: part $PART took the wrong pooled cases" "took: ${OWNL:0:60}... expected: ${want:0:60}..."; fi
fi
[[ -z "${SELFTEST_ONLY:-}" || $JN -gt 0 ]] || { bad=$((bad + 1)); echo "FAIL harness: SELFTEST_ONLY matched no case"; }
if [[ -n "${SELFTEST_TIMING:-}" ]]; then
  sum=0; for v in "${!JMS[@]}"; do sum=$((sum + JMS[v])); done
  echo "timing: ${JN} jobs, width ${width}, wall $(( (${EPOCHREALTIME/./} - ${T0/./}) / 1000000 )) s, summed job time $((sum / 1000)) s; slowest:" >&2
  for v in "${!JMS[@]}"; do echo "${JMS[v]} ms  ${JDESC[v]:0:90}"; done | sort -rn | head -5 >&2
fi
echo
echo "$ok ok, $bad failed${skipped:+, $skipped skipped}"
[[ $bad -eq 0 ]]
