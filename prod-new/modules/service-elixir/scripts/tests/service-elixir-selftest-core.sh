#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2030,SC2031
# service-elixir-selftest-core.sh (run as service-elixir-{a,b}-selftest.sh): drives service-elixir-check.sh against the real template (green control) and
# against one mutation per rule. Every case asserts that the mutation APPLIED (a vacuous edit is a failure)
# and that the check goes RED with that rule's name AND the failure message. Hermetic, seconds.
#   SELFTEST_CHECK=PATH      run another copy of the check (the neuter script uses it)
#   SELFTEST_ONLY=REGEX      run only the cases whose call text (rule and label) matches; fails when it matches none
#   SELFTEST_JOBS=N          pool width (default nproc, at most 4; 1 = serial)
#   The pool's control lock is a noclobber file create, not `mkdir`: the CI image's mkdir (uutils coreutils 0.10.0) is not atomic under parallel callers.
#   SELFTEST_ANNOUNCE_ONLY=1 print the `manifest cases:` line and stop
#   SELFTEST_COUNT_ONLY=1    print `would run: N ok` (the number of cases the full run counts as ok: every dispatch below is exactly one, plus the scratch-size case) and stop; counted by the SAME dispatch calls
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detach
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
CHECK="${SELFTEST_CHECK:-$MOD/scripts/service-elixir-check.sh}"
if [ -f "$MOD/module.json" ]; then MANI=1; echo "manifest cases: run"; else MANI=0; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0
CNT=${SELFTEST_COUNT_ONLY:-}
TPL="$MOD/template"; [ -d "$TPL" ] || TPL="$MOD"
# ---- PARTS. The repo runs this engine as service-elixir-{a,b}-selftest.sh (the whole took ~83 s of CI median, over the 60 s a suite may take; p178 cut it in two);
# each wrapper sets SELFTEST_PART and runs this file. A part runs the rules the table below gives it: every rule (the first word of a
# case's call text) owned by EXACTLY ONE part. A rule the source runs (a `mut`/`mutfn` first word or a `dispatch "<rule> ..."`) that no row
# owns, a row whose rule no case uses, and a rule owned twice are each a FAIL in EVERY part, so a rule cannot fall out of the union unnoticed.
# SELFTEST_ONLY (set, a regex over the call text) wins over SELFTEST_PART; neither set = every case (the module's single suite).
# `control` runs in every part and is owned by none. SELFTEST_OWNERSHIP_ONLY=1 prints the ownership verdict and stops (the suite runs it on mutated copies of this file).
#own alert-rules b
#own arch-test b
#own ascii a
#own build-outputs a
#own closed-world a
#own copy a
#own crash a
#own dep-allowlist a
#own dockerfile b
#own endpoints b
#own env-one-place b
#own exact-pins b
#own files b
#own gate-copy a
#own gitignore b
#own green a
#own harness a
#own image-digest b
#own install-pins b
#own known-bad b
#own lock-reach b
#own manifest b
#own mix-argv b
#own observability b
#own offline a
#own ownership b
#own only a
#own production-yaml b
#own readable b
#own rules a
#own secrets b
#own service-name b
#own static-analysis b
#own suppressions b
#own targets b
#own test-sources b
#own toolchain b
#own usage a
#own workflow-paths b
#own wrapper a
#own wrapper-audit b
#own zones a
# sj_ownership FILE: prints one line per violation; returns 0 when the table and the rules FILE runs agree, one owner each
sj_ownership() { local src="$1" used owned dup miss extra
  used="$({ grep -oE '^[[:space:]]*(mut|mutfn)[[:space:]]+[a-z0-9-]+' "$src" | awk '{print $2}'; grep -oE '(^|[^a-zA-Z_])dispatch[[:space:]]+"[a-z0-9-]+' "$src" | sed 's/.*"//'; } | grep -vxE 'control|planted' | sort -u)"
  owned="$(grep -E '^#own [a-z0-9-]+ [ab]$' "$src" | awk '{print $2}' | sort)"
  dup="$(uniq -d <<<"$owned")"; miss="$(comm -23 <(printf '%s\n' "$used") <(uniq <<<"$owned"))"; extra="$(comm -13 <(printf '%s\n' "$used") <(uniq <<<"$owned"))"
  [ -z "$used" ] && echo "no rule found in $src (the extraction is broken)"
  [ -z "$dup" ] || echo "owned twice: $(tr '\n' ' ' <<<"$dup")"
  [ -z "$miss" ] || echo "owned by no part: $(tr '\n' ' ' <<<"$miss")"
  [ -z "$extra" ] || echo "owned but run by no case: $(tr '\n' ' ' <<<"$extra")"
  [ -n "$used" ] && [ -z "$dup$miss$extra" ]; }
if [ -n "${SELFTEST_OWNERSHIP_ONLY:-}" ]; then
  if sj_out="$(sj_ownership "$HERE/service-elixir-selftest-core.sh")"; then echo "ownership: ok"; exit 0; else echo "FAIL ownership: $sj_out"; exit 1; fi
fi
if [ -z "${SELFTEST_ONLY:-}" ] && [ -n "${SELFTEST_PART:-}" ]; then
  case "$SELFTEST_PART" in a|b) :;; *) echo "service-elixir-selftest: SELFTEST_PART must be a or b" >&2; exit 2;; esac
  sj_rules="$(grep -E "^#own [a-z0-9-]+ $SELFTEST_PART\$" "$HERE/service-elixir-selftest-core.sh" | awk '{print $2}' | paste -sd'|' -)"
  [ -n "$sj_rules" ] || { echo "service-elixir-selftest: part $SELFTEST_PART owns no rule" >&2; exit 2; }
  SELFTEST_ONLY="^(control|$sj_rules)( |\$)"
fi
# Cases are hermetic and tiny: never run on the host (a runaway must die with a container).
if [ -z "$CNT" ] && [ ! -e /.dockerenv ] && [ -z "${SELFTEST_ALLOW_HOST:-}" ] && [ "${GITHUB_ACTIONS:-}" != true ]; then echo "service-elixir-selftest: run it inside ps-ci:26.04 with -e TMPDIR=/tmp (SELFTEST_ALLOW_HOST=1 overrides; a hosted GitHub runner is a throwaway VM and is let through)" >&2; exit 2; fi
W="$(mktemp -d "${TMPDIR:-/tmp}/service-elixir-selftest.XXXXXX")"
# a helper that is not defined ("command not found", status 127) must FAIL the suite, never be swallowed: the ERR trap is inherited by subshells, command
# substitutions and pool jobs (set -E) and appends to a file by an absolute path, which the end of the run turns into a failure
set -E
HARNESS_CNF="$W/harness-cnf"
# shellcheck disable=SC2154  # assigned inside the trap string
trap '__cnf_rc=$?; if [ "$__cnf_rc" = 127 ]; then echo "line $LINENO: $BASH_COMMAND" >>"$HARNESS_CNF"; fi' ERR
pass=0; failed=0
cleanup() {
  local p
  for p in "${JP[@]:-}"; do [ -z "$p" ] || kill "$p" 2>/dev/null; done   # a run cut short leaves no job behind
  case $W in */service-elixir-selftest.*) rm -rf -- "$W" ;; esac
}
trap cleanup EXIT
# ONE pristine fixture, without any cache or build output; every case copies this, never the live template.
FIX="$W/fixture"; mkdir "$FIX"; ( cd "$TPL" && tar -c --exclude=_build --exclude=deps --exclude=.mix-home --exclude=.git . ) | ( cd "$FIX" && tar -x )
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1"; }

# ---- the job pool. Every case (a mutation, the control, an inline check) is a JOB: a background subshell with its OWN scratch directory ($JD/j<n>, removed when it ends) and
# its own copy of the module, so no two jobs write the same path. A job prints to <n>.out and writes its tally (`pass failed`) to <n>.tmp, renamed to <n>.res as its LAST act; the parent replays
# the outputs IN CALL ORDER (identical to the serial run) and adds the tallies to its own. A job that ends without a .res (crash, `exit`, SIGKILL) is a FAIL, and so is a .res that does not parse.
# SELFTEST_JOBS=<n> is the width (default nproc, at most 4; 1 = serial). SELFTEST_ONLY=<regex> runs only the cases whose call text (rule and label) matches, and fails when it matches none.
# The pool is a FIFO of tokens (no `wait -n`); a job's EXIT trap returns its token.
# On a bash without BASHPID (3.2) the control takeover does not fire: a dead control owner ends in the 300 s "did not finish" message, loud and not silent.
JD=$W/jobs; CTL_D=; JN=0; JP=(); JDESC=(); QK=(); QV=(); QP=0; CTLD=$JD/ctl; MAXKB=0
mkdir -p "$CTLD"
width=${SELFTEST_JOBS:-}
if [[ ! $width =~ ^[1-9][0-9]*$ ]]; then
  width=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)
  [[ $width =~ ^[1-9][0-9]*$ ]] || width=2
  [ "$width" -le 4 ] || width=4
fi
mkfifo "$JD/tok" && exec 3<>"$JD/tok" || { echo "FAIL harness: the job-pool fifo could not be made" >&2; exit 2; }
rm -f "$JD/tok"
for ((tokn = 0; tokn < width; tokn++)); do printf x >&3; done
# emit TEXT: a line of the PARENT (a harness failure), queued so it prints in call order with the jobs' output
emit() { QK+=(T); QV+=("$1"); drain 0; }
# drain BLOCK: print the finished prefix of the queue; BLOCK=1 waits for every job
drain() {
  local block=$1 k v a b kb
  while [ "$QP" -lt "${#QK[@]}" ]; do
    k=${QK[QP]}; v=${QV[QP]}
    if [ "$k" = T ]; then printf '%s\n' "$v"
    else
      if [ ! -e "$JD/$v.res" ]; then
        [ "$block" = 1 ] || return 0
        [ -z "${JP[v]:-}" ] || wait "${JP[v]}" 2>/dev/null
      fi
      if [ -e "$JD/$v.res" ] && read -r a b <"$JD/$v.res" && [[ $a =~ ^[0-9]+$ && $b =~ ^[0-9]+$ ]]; then
        cat "$JD/$v.out"; pass=$((pass + a)); failed=$((failed + b))
        if read -r kb _ <"$JD/$v.sz" 2>/dev/null && [[ $kb =~ ^[0-9]+$ ]] && [ "$kb" -gt "$MAXKB" ]; then MAXKB=$kb; fi
      else
        cat "$JD/$v.out" 2>/dev/null
        failed=$((failed + 1)); echo "FAIL harness: the job for '${JDESC[v]}' ended without a result (crashed, exited, or its result did not parse)"
      fi
      unset "JP[$v]"
    fi
    QP=$((QP + 1))
  done
}
# take_token: one pool token. A job killed with SIGKILL cannot return its token: when the read times out and no job is alive any more the token is lost for good; say so and put a new one in
take_token() {
  local v
  until read -r -n 1 -t 5 -u 3 _; do
    for v in "${!JP[@]}"; do kill -0 "${JP[v]}" 2>/dev/null && continue 2; unset "JP[$v]"; done
    failed=$((failed + 1)); emit "FAIL harness: the pool lost a token (a job was killed without returning it)"; printf x >&3
  done
}
# job_body N FN ARGS: runs in the job, with its own scratch directory ($W is re-pointed at it), its own $U and its own tally; its size is recorded before it is removed
job_body() {
  local n=$1 jt=$JD/j$1; shift
  pass=0; failed=0; W=$jt; U=$jt/u0; export TMPDIR=$jt/tmp; mkdir -p "$TMPDIR"
  "$@"
  du -sk "$jt" >"$JD/$n.sz"
  rm -rf -- "$jt"
  if [ "${SELFTEST_PLANT:-}" = drop ] && [ "$n" = 0 ]; then return 0; fi   # selftest-of-the-selftest (_collect_meta): this job's result never arrives
  printf '%s %s\n' "$pass" "$failed" >"$JD/$n.tmp" && mv "$JD/$n.tmp" "$JD/$n.res"
}
# dispatch DESC FN ARGS: start FN as a pooled job (blocks while the pool is full)
dispatch() {
  local desc=$1 n=$JN; shift
  [ -z "${SELFTEST_ONLY:-}" ] || [[ $desc =~ $SELFTEST_ONLY ]] || return 0
  if [ -n "$CNT" ]; then JN=$((JN + 1)); return 0; fi
  JN=$((n + 1)); QK+=(J); QV+=("$n"); JDESC[n]=$desc
  drain 0
  take_token
  mkdir -p "$JD/j$n"
  ( trap 'printf x >&3' EXIT; job_body "$n" "$@" >"$JD/$n.out" 2>&1 ) &   # the EXIT trap returns the token on exit, failure and SIGTERM
  JP[n]=$!
}
# flush_jobs: wait for every job, print what is left, and fail a SELFTEST_ONLY that matched nothing
flush_jobs() {
  drain 1
  if [ -n "${SELFTEST_ONLY:-}" ] && [ "$JN" = 0 ]; then failed=$((failed + 1)); echo "FAIL harness: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; fi
}
# lock_take FILE: the mutex. A noclobber redirect creates the file with O_EXCL, so exactly one caller wins; it is NOT `mkdir`, because the CI image's mkdir (uutils coreutils 0.10.0) let several parallel callers "win" one path in 46 of 100 trials.
lock_take() { ( set -C; : >"$1" ) 2>/dev/null; }
# ctl KEY RUNFN ARGS: the control, asked ONCE per KEY across all jobs. The first job to ask runs RUNFN (and records its pid); the others wait for the verdict in $CTLD ($d/why holds the reason).
# A job that owns the control and dies without a verdict is replaced: one waiter takes it over.
ctl() {
  local k=$1 h d i me=${BASHPID:-$$} op; shift
  h=$(printf '%s' "$k" | cksum); h=${h// /-}; d=$CTLD/$h; CTL_D=$d; mkdir -p "$d"
  if lock_take "$d/lock"; then echo "$me" >"$d/pid.$me" && mv "$d/pid.$me" "$d/pid"; ctl_run "$d" "$@"; return; fi
  for ((i = 0; i < 3000; i++)); do
    [ -e "$d/ok" ] && return 0
    [ -e "$d/bad" ] && return 1
    op=$(cat "$d/pid" 2>/dev/null)
    if [ -n "$op" ] && ! kill -0 "$op" 2>/dev/null && lock_take "$d/claim-$op"; then [ -e "$d/ok" ] && return 0; [ -e "$d/bad" ] && return 1   # the owner may have finished and exited between the checks above
      echo "$me" >"$d/pid.$me" && mv "$d/pid.$me" "$d/pid"; ctl_run "$d" "$@"; return; fi
    /bin/sleep 0.1
  done
  echo "control $k did not finish within 300 s (its job is slow or hung)" >"$d/why.late"; return 1
}
ctl_run() { local d=$1; shift; if "$@" >"$d/why.tmp" 2>&1; then : >"$d/ok"; return 0; fi; mv "$d/why.tmp" "$d/why"; : >"$d/bad"; return 1; }
# ---- end of the job pool

fresh() { rm -rf "${U:?}"; cp -R "$FIX" "$U"; }
# sub FILE OLD NEW [all]: literal replace. The anchor must exist (EXACTLY once unless `all`) and its first line must not be a comment:
# a mutation that hits a comment, or one of several places, proves nothing. Returns 1 otherwise.
sub() { python3 -I -B -c '
import sys
f, old, new, every = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "all"
s = open(f, encoding="utf-8").read()
n = s.count(old)
if n == 0:
    print("mutation anchor not found in %s: %r" % (f, old), file=sys.stderr); sys.exit(1)
if not every and n != 1:
    print("mutation anchor occurs %d times in %s (must be exactly once): %r" % (n, f, old), file=sys.stderr); sys.exit(1)
def live(at):
    a = at
    while a < len(s) and s[a] == chr(10): a += 1
    line = s[s.rfind(chr(10), 0, a) + 1:s.find(chr(10), a) if s.find(chr(10), a) >= 0 else len(s)]
    return not line.lstrip().startswith("#")
pos, hits = -1, []
while True:
    pos = s.find(old, pos + 1)
    if pos < 0: break
    hits.append(pos)
if not any(live(h) for h in hits):
    print("mutation anchor sits only in comments of %s: %r" % (f, old), file=sys.stderr); sys.exit(1)
t = s.replace(old, new) if every else s.replace(old, new, 1)
if t == s:
    print("the mutation changed nothing in %s" % f, file=sys.stderr); sys.exit(1)
open(f, "w", encoding="utf-8").write(t)' "$U/$1" "$2" "$3" "${4:-}"; }
runcheck() { timeout 60 "$CHECK" "$U" 2>&1 || true; }

# the control: the real template is green. It runs ONCE (ctl) however many jobs ask, and every mutation job asks first: a RED verdict on a mutation means nothing when the template is red too.
_runctl() { fresh; local out; out="$(runcheck)"; [ "$out" = "service-elixir-check: ok" ] || { printf '%s\n' "$out"; return 1; }; }
_control() { if ctl control _runctl; then ok; else bad "control: the template is not green: $(cat "$CTL_D/why" "$CTL_D/why.late" 2>/dev/null | head -c 300)"; fi; }
dispatch "control" _control

# _verdict RULE NAME MSG OUT: the line `FAIL RULE: ...MSG` is in OUT, and the check did not crash
_verdict() { local rule="$1" name="$2" msg="$3" out="$4"
  if grep -q 'Traceback' <<<"$out"; then bad "$name: the check crashed with a traceback: $(head -c 200 <<<"$out")"; return; fi
  if grep -q 'internal error' <<<"$out" && ! grep -q 'internal error' <<<"$msg"; then bad "$name: a rule crashed (a crash is not a kill): $(head -c 300 <<<"$out")"; return; fi
  if grep -Eq "^FAIL $rule: .*$msg" <<<"$out"; then ok; else bad "$name stayed green or lost its message ($rule / $msg): $(head -c 300 <<<"$out")"; fi; }
# mut RULE NAME MESSAGE-REGEX FILE OLD NEW [all]
_mut() { local rule="$1" name="$2" msg="$3" out; shift 3
  ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }
  fresh
  if ! sub "$@"; then bad "$name: mutation did not apply"; return; fi
  out="$(runcheck)"; _verdict "$rule" "$name" "$msg" "$out"; }
mut() { dispatch "$1 $2" _mut "$@"; }
# mutfn RULE NAME MESSAGE-REGEX SHELL-FUNCTION: the function edits $U and must return 0 when it applied
_mutfn() { local rule="$1" name="$2" msg="$3" fn="$4" out
  ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }
  fresh
  if ! "$fn"; then bad "$name: mutation did not apply"; return; fi
  out="$(runcheck)"; _verdict "$rule" "$name" "$msg" "$out"; }
mutfn() { dispatch "$1 $2" _mutfn "$@"; }
# green NAME FN: an HONEST variant: the function edits $U (return 0 when applied) and the check must stay green. Controls for the lexer and the parsers.
_green() { local name="$1" fn="$2" out
  ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }
  fresh
  if ! "$fn"; then bad "$name: the honest variant did not apply"; return; fi
  out="$(runcheck)"; if [ "$out" = "service-elixir-check: ok" ]; then ok; else bad "honest variant '$name' went red: $(head -c 300 <<<"$out")"; fi; }
green() { dispatch "green $1" _green "$@"; }
# py FILE PYTHON-BODY: edit a file of $U with python (variables: p = path, s = text); the body must change s. `s.replace(old, new, 1)`
# is checked like `sub`: the anchor must occur EXACTLY once and not only in comment lines; `s.replace(old, new)` (every
# occurrence) needs at least one occurrence outside a comment. A vacuous or ambiguous anchor is an AssertionError, i.e. the case fails.
py() { python3 -I -B -c '
import sys
class S(str):
    def replace(self, old, new, count=-1):
        n = self.count(old)
        assert n >= 1, "anchor absent: %r" % old[:60]
        if count == 1:
            assert n == 1, "anchor occurs %d times (must be exactly once): %r" % (n, old[:60])
        live, pos = False, -1
        while True:
            pos = str.find(self, old, pos + 1)
            if pos < 0: break
            a = pos
            while a < len(self) and self[a] == chr(10): a += 1
            line = self[self.rfind(chr(10), 0, a) + 1:(self.find(chr(10), a) if self.find(chr(10), a) >= 0 else len(self))]
            live = live or not line.lstrip().startswith("#")
        assert live, "anchor only in comments: %r" % old[:60]
        return S(str.replace(self, old, new, count))
p = sys.argv[1]; s = S(open(p, encoding="utf-8").read()); o = str(s)
exec(sys.argv[2])
assert str(s) != o, "the python edit changed nothing"
open(p, "w", encoding="utf-8").write(s)' "$U/$1" "$2"; }

m_rm_file() { [ -f "$U/$1" ] && rm "${U:?}/$1"; }
m_rm_deps_sh() { m_rm_file gates/deps.sh; }
m_rm_install_tools() { m_rm_file gates/install-tools.sh; }
m_wf_second_job() { py .github/workflows/elixir-unit.yml 's = s + "\n  extra:\n    name: another job\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo hi\n"'; }
m_server_flat() { py lib/service/shell/server.ex 's = s.replace("strategy: :one_for_one)", "strategy: :rest_for_one)", 1)'; }
m_symlink() { ln -s README.md "$U/link.md"; }
m_binary() { printf '\377\376x' >"$U/lib/service/core/bad.ex"; }
m_nonascii() { printf 'caf\303\251\n' >>"$U/README.md"; }
m_secret() { printf '%s%s\n' '-----BEGIN RSA PRIVA' 'TE KEY-----' >>"$U/README.md"; }
m_extra_file() { printf 'x\n' >"$U/extra.txt"; }
m_md_in_lib() { printf 'x\n' >"$U/lib/service/core/notes.md"; }
m_stray_lib() { printf 'defmodule Service.Stray do\nend\n' >"$U/lib/service/stray.ex"; }
m_rm_zone() { rm -rf "${U:?}/lib/service/orchestration" && mkdir "$U/lib/service/orchestration"; }
m_gitadd() { ( cd "$U" && git init -q . && mkdir -p _build && printf x >_build/x && git add -f _build/x lib mix.exs ) >/dev/null 2>&1; }
m_gitbom() { ( cd "$U" && git init -q . && printf '{}' >bom.json && git add -f bom.json lib mix.exs ) >/dev/null 2>&1; }
m_bom_untracked() { printf '{}' >"$U/bom.json"; }
m_gitclean() { ( cd "$U" && git init -q . && git add lib mix.exs mix.lock ) >/dev/null 2>&1; }
m_second_module() { printf '\ndefmodule Service.Core.Extra do\nend\n' >>"$U/lib/service/core/event.ex"; }
m_lock_drop() { grep -v '^  "bandit":' "$U/mix.lock" >"$W/l" && mv "$W/l" "$U/mix.lock"; }
m_lock_short() { py mix.lock 'import re; q = chr(34); s = re.sub("(" + q + "plug" + q + ": [{][^\n]*, " + q + "[0-9a-f]{63})[0-9a-f]" + q + "[}],", lambda m: m.group(1) + q + "},", s, count=1)'; }
m_lock_git() { py mix.lock 's = s.replace("\n}", "\n  \"x\": {:git, \"https://x.invalid/x.git\", \"abc\", []},\n}", 1)'; }
m_lock_orphan() { py mix.lock 'h = "a" * 64; s = s.replace("\n}", "\n  \"orphan\": {:hex, :orphan, \"1.0.0\", \"%s\", [:mix], [], \"hexpm\", \"%s\"},\n}" % (h, h), 1)'; }
m_lock_repo() { py mix.lock 'import re; q = chr(34); s = re.sub("(" + q + "plug" + q + ": [{][^\n]*[]], )" + q + "hexpm" + q, lambda m: m.group(1) + q + "evil" + q, s, count=1)'; }
m_lock_shuffle() { py mix.lock 'ls = s.splitlines(); mid = ls[1:-1]; mid.reverse(); mid[0] = mid[0].rstrip(",") + ","; mid[-1] = mid[-1].rstrip(","); s = "\n".join([ls[0]] + mid + [ls[-1]]) + "\n"'; }
m_kb_four() { printf 'plug\t1.0.0\tGHSA-x\t2026-12-08\n' >>"$U/security/known-bad-versions.tsv"; }
m_kb_hit() { printf 'plug\t1.20.4\tGHSA-planted\t2026-12-08\tplanted for the test\n' >>"$U/security/known-bad-versions.tsv"; }
m_kb_other() { printf 'plug\t1.19.0\tGHSA-other\t2026-12-08\tnot the locked version\nnot_locked\t1.0.0\tGHSA-nl\t2026-12-08\tnot in the lock\n' >>"$U/security/known-bad-versions.tsv"; }
m_dep_extra() { py mix.exs 's = s.replace("      {:telemetry, \"== 1.4.0\"},\n", "      {:telemetry, \"== 1.4.0\"},\n      {:jason, \"== 1.4.4\"},\n", 1)'; }
m_dep_drop() { py mix.exs 's = s.replace("      {:telemetry, \"== 1.4.0\"},\n", "", 1)'; }
m_dep_reorder() { py mix.exs 'a = "      {:bandit, \"== 1.15.0\"},\n"; b = "      {:plug, \"== 1.20.4\"},\n"; assert a + b in s; s = s.replace(a + b, b + a, 1)'; }
m_dep_comment() { py mix.exs 's = s.replace("      {:bandit, \"== 1.15.0\"},\n", "      # the HTTP server, {:bandit, \"~> 1.0\"} would be a range\n      {:bandit, \"== 1.15.0\"},\n", 1)'; }
m_gate_append() { printf '# drift\n' >>"$U/gates/unit-check.sh"; }
m_gate_nox() { chmod -x "$U/gates/unit-check.sh"; }
m_arch_families() { py test/architecture/negative_test.exs 'lines = s.split("\n"); idx = [i for i, l in enumerate(lines) if l.startswith("    {\"")][:12]; s = "\n".join(l for i, l in enumerate(lines) if i not in idx)'; }
m_prod_cites() { py production.yaml 's = "\n".join(l for l in s.split("\n") if "::" not in l or "core/" in l)'; }
m_img_empty() { printf '# nothing pinned\n' >"$U/image.lock"; }
m_yaml_dup() { printf -- '- name: svc.deposit\n  emitted_by: lib/service/orchestration/ledger_server.ex\n  attrs: []\n' >>"$U/observability/spans.yaml"; }
m_yaml_garbage() { printf 'garbage line\n' >>"$U/observability/spans.yaml"; }
m_pending_test() { py test/core/ledger_test.exs 's = s.replace("  test \"a repeated id is a duplicate and changes nothing\" do", "  test \"pending\"\n\n  test \"a repeated id is a duplicate and changes nothing\" do", 1)'; }
m_test_halt() { py test/shell/config_test.exs 's = s.replace("  test \"an unset environment is not an error\" do\n", "  test \"an unset environment is not an error\" do\n    System.halt(1)\n", 1)'; }
m_test_skip() { py test/core/ledger_test.exs 's = s.replace("  test \"a repeated id is a duplicate and changes nothing\" do", "  @tag :skip\n  test \"a repeated id is a duplicate and changes nothing\" do", 1)'; }
m_test_cmd() { py test/core/ledger_test.exs 's = s.replace("  test \"a repeated id is a duplicate and changes nothing\" do\n", "  test \"a repeated id is a duplicate and changes nothing\" do\n    System.cmd(\"true\", [])\n", 1)'; }
m_test_notcase() { py test/orchestration/seen_window_test.exs 's = s.replace("  use ExUnit.Case, async: true\n", "  import ExUnit.Assertions\n", 1)'; }
m_test_word_skip() { py test/core/ledger_test.exs 's = s.replace("  test \"a repeated id is a duplicate and changes nothing\" do\n", "  # @tag :skip would be refused, System.halt(1) too\n  test \"a repeated id is a duplicate and changes nothing\" do\n    assert \"@tag :skip System.halt\" != \"\"\n", 1)'; }
m_core_comment() { py lib/service/core/event.ex 's = s.replace("  def max_id_length, do: @max_id_length\n", "  # System.get_env(\"X\") and IO.puts(\"y\") are named here only in a comment: Service.Shell.Config, Process.sleep(1)\n  def max_id_length, do: @max_id_length\n", 1)'; }
m_core_string() { py lib/service/core/event.ex 's = s.replace("  def max_id_length, do: @max_id_length\n", "  def max_id_length, do: @max_id_length\n\n  def label, do: \"System.get_env and Service.Shell.Config and IO.puts and @compile\"\n", 1)'; }
m_core_sigil() { py lib/service/core/event.ex 's = s.replace("  def max_id_length, do: @max_id_length\n", "  def max_id_length, do: @max_id_length\n\n  def pat, do: ~S|System.get_env(\"X\") \"quoted\" IO.puts|\n  def chr, do: [?\", ?#, ?\\\\]\n", 1)'; }
m_core_heredoc() { py lib/service/core/event.ex 's = s.replace("  def max_id_length, do: @max_id_length\n", "  def max_id_length, do: @max_id_length\n\n  @doc \"\"\"\n  System.get_env(\"X\") is not called; IO.puts neither. Service.Shell.Config stays out.\n  \"\"\"\n  def doc_only, do: :ok\n", 1)'; }
m_core_interp() { py lib/service/core/event.ex 's = s.replace("  def max_id_length, do: @max_id_length\n", "  def max_id_length, do: @max_id_length\n\n  def label(x), do: \"v=#{System.get_env(\"X\")} #{x}\"\n", 1)'; }
m_core_newfile() { printf '%s\n' 'defmodule Service.Core.ExtraValue do' '  @moduledoc "A pure value."' '  defstruct [:a]' '' '  def new(a), do: %__MODULE__{a: Enum.sort([a])}' 'end' >"$U/lib/service/core/extra_value.ex"; }
m_shell_comment() { py lib/service/shell/server.ex 's = s.replace("    prefix = Keyword.get(opts, :prefix, __MODULE__)\n", "    # System.get_env(\"X\") is read in Config only; Application.get_env(:a, :b) too\n    prefix = Keyword.get(opts, :prefix, __MODULE__)\n", 1)'; }
m_os_getenv() { py lib/service/shell/server.ex 's = s.replace("    prefix = Keyword.get(opts, :prefix, __MODULE__)\n", "    _ = :os.getenv(~c\"X\")\n    prefix = Keyword.get(opts, :prefix, __MODULE__)\n", 1)'; }
m_wf_pathdiff() { py .github/workflows/elixir-unit.yml 'i = s.rindex("      - \"lib/**\"\n"); s = s[:i] + s[i + len("      - \"lib/**\"\n"):]'; }
m_wf_reorder() { py .github/workflows/elixir-unit.yml 'a = "      - \"lib/**\"\n      - \"test/**\"\n"; assert a in s; s = s.replace(a, "      - \"test/**\"\n      - \"lib/**\"\n")'; }
m_mix_comment() { py mix.exs 's = s.replace("  def project do\n", "  # elixir: \"~> 1.0\" and warnings_as_errors: false would be bad, in a comment they are text\n  def project do\n", 1)'; }
m_arch_neg() { py test/architecture/negative_test.exs 's = s.replace("@core_families [\n    {\"system\", ", "@core_families [\n    {\"system call\", ", 1)'; }
m_manifest_setup() { local m="$W/m/service-elixir"; rm -rf "${W:?}/m"; mkdir -p "$m/scripts"; cp "$MOD/module.json" "$m/module.json"; cp "$CHECK" "$m/scripts/service-elixir-check.sh"; cp -R "$U" "$m/template"; }
_manifest() { local rule="$1" name="$2" msg="$3" old="$4" new="$5" out m="$W/m/service-elixir"
  ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }
  fresh; m_manifest_setup
  if [ -n "$old" ]; then
    python3 -I -B -c '
import sys
p, old, new = sys.argv[1:4]; s = open(p).read(); assert s.count(old) == 1, "anchor count %d" % s.count(old); open(p, "w").write(s.replace(old, new, 1))' "$m/module.json" "$old" "$new" || { bad "$name: mutation did not apply"; return; }
  fi
  out="$(timeout 60 "$m/scripts/service-elixir-check.sh" --manifest "$m/template" 2>&1 || true)"
  if [ -z "$rule" ]; then if [ "$out" = "service-elixir-check: ok" ]; then ok; else bad "$name: the manifest control went red: $(head -c 300 <<<"$out")"; fi
  else _verdict "$rule" "$name" "$msg" "$out"; fi; }
manifest() { dispatch "manifest $1" _manifest "$@"; }

# ======================= cases =======================

# files
mutfn files "missing gates/deps.sh" "missing gates/deps.sh" m_rm_deps_sh
mutfn files "missing gates/install-tools.sh" "missing gates/install-tools.sh" m_rm_install_tools
mutfn files "an image.lock with no pin" "image.lock holds no KEY=VALUE pin" m_img_empty
mut files "image.lock repeats a key" "image.lock repeats HEX_VERSION" image.lock $'HEX_VERSION=2.8.0\n' $'HEX_VERSION=2.8.0\nHEX_VERSION=2.8.0\n'
# readable / ascii / secrets
mutfn readable "a symlink" "link.md is a symlink" m_symlink
mutfn readable "a non-UTF-8 file" "bad.ex is not readable UTF-8" m_binary
mutfn ascii "a non-ASCII character" "README.md:[0-9]+ holds a non-ASCII" m_nonascii
mutfn secrets "private key material" "README.md holds private key" m_secret
# gitignore / build-outputs
mut gitignore ".mix-home not ignored" "does not ignore .mix-home/" .gitignore $'\n.mix-home/\n' $'\n.mix-homes/\n'
mut gitignore "bom.json not ignored" "does not ignore bom.json" .gitignore $'\nbom.json\n' $'\nbom.jsn\n'
mut gitignore "_build not ignored" "does not ignore _build/" .gitignore $'_build/\n' $'build/\n'
mutfn build-outputs "a tracked _build file" "_build/x is tracked" m_gitadd
mutfn build-outputs "a tracked bom.json" "bom.json is tracked" m_gitbom
green "a git work tree with only source tracked" m_gitclean
green "an untracked bom.json from make sbom" m_bom_untracked
# closed-world
mutfn closed-world "an unknown file" "extra.txt is not a known file" m_extra_file
mutfn closed-world "a non-Elixir file in lib" "notes.md is not an Elixir source" m_md_in_lib
# exact-pins
mut exact-pins "a range requirement" "dependency plug requirement" mix.exs '{:plug, "== 1.20.4"}' '{:plug, "~> 1.20"}'
mut exact-pins "a >= requirement" "dependency telemetry requirement" mix.exs '{:telemetry, "== 1.4.0"}' '{:telemetry, ">= 1.4.0"}'
mut exact-pins "a range elixir" ".elixir:. must be an exact" mix.exs 'elixir: "== 1.20.0"' 'elixir: "~> 1.20"'
mut exact-pins "a git dependency" "source or build option" mix.exs '{:telemetry, "== 1.4.0"}' '{:telemetry, "== 1.4.0", git: "https://x.invalid/t.git"}'
mut exact-pins "an override beyond the recorded one" "overrides the resolver" mix.exs '{:plug, "== 1.20.4"}' '{:plug, "== 1.20.4", override: true}'
mut exact-pins "a tuple without a requirement" "not a plain" mix.exs '{:bandit, "== 1.15.0"}' '{:bandit, git: "https://x.invalid/b.git"}'
mut exact-pins "a moved lockfile" "moves the deps path or the lockfile" mix.exs 'app: :service,' $'app: :service,\n      lockfile: "other.lock",'
green "a comment naming a range in mix.exs" m_dep_comment
green "dependencies in another order" m_dep_reorder
# dep-allowlist
mutfn dep-allowlist "a dependency off the allowlist" "jason is not on the allowlist" m_dep_extra
mut dep-allowlist "a test dependency in every environment" "stream_data must have scope :test" mix.exs '{:stream_data, "== 1.4.0", only: :test}' '{:stream_data, "== 1.4.0"}'
mut dep-allowlist "sbom outside dev" "sbom must have scope :dev" mix.exs '{:sbom, "== 0.12.1", only: :dev, runtime: false}' '{:sbom, "== 0.12.1", only: :test, runtime: false}'
mutfn dep-allowlist "a required dependency dropped" "required dependency telemetry" m_dep_drop
# lock-reach
mut lock-reach "a drifted lock version" "plug is locked at 1.20.3" mix.lock '"plug": {:hex, :plug, "1.20.4"' '"plug": {:hex, :plug, "1.20.3"'
mutfn lock-reach "a declared dependency not locked" "bandit is not locked" m_lock_drop
mutfn lock-reach "a short checksum" "outside the Hex grammar" m_lock_short
mutfn lock-reach "a git entry" "outside the Hex grammar" m_lock_git
mutfn lock-reach "an orphan entry" "orphan is locked but no declared" m_lock_orphan
mutfn lock-reach "a custom repo" "plug is locked from repo" m_lock_repo
mutfn lock-reach "a known-bad locked version" "plug 1.20.4 is on the known-bad list" m_kb_hit
green "a deny-list row for a version that is not locked" m_kb_other
green "the lock entries in another order" m_lock_shuffle
# known-bad
mut known-bad "no header" "lacks the header" security/known-bad-versions.tsv $'package\tversions' $'pkg\tversions'
mutfn known-bad "a four-column row" "row has 4 columns" m_kb_four
mut known-bad "a malformed date" "date, advisory or source malformed" security/known-bad-versions.tsv $'2026-12-08\tmix deps.get advisory output (also retired' $'12-08-2026\tmix deps.get advisory output (also retired'
mut known-bad "a malformed version" "package or versions malformed" security/known-bad-versions.tsv $'hex_core\t0.21.1' $'hex_core\t0.21'
# toolchain
mut toolchain "mix.exs and the image disagree" "does not equal the ELIXIR_IMAGE version" mix.exs 'elixir: "== 1.20.0"' 'elixir: "== 1.19.5"'
mut toolchain "runtime on another OTP" "RUNTIME_IMAGE is Elixir" image.lock 'elixir:1.20.0-otp-29-slim@' 'elixir:1.20.0-otp-28-slim@'
mut toolchain "the build image is the slim one" "must be the full image" image.lock 'ELIXIR_IMAGE=elixir:1.20.0-otp-29@' 'ELIXIR_IMAGE=elixir:1.20.0-otp-29-slim@'
mut toolchain "the runtime image is the full one" "must be the slim variant" image.lock 'RUNTIME_IMAGE=elixir:1.20.0-otp-29-slim@' 'RUNTIME_IMAGE=elixir:1.20.0-otp-29@'
mut toolchain "an image that is not an elixir tag" "ELIXIR_IMAGE is not elixir" image.lock 'ELIXIR_IMAGE=elixir:1.20.0-otp-29@' 'ELIXIR_IMAGE=debian:13@'
# image-digest
mut image-digest "a tag without a digest" "OSV_IMAGE is not name@sha256" image.lock 'v2.7.1@sha256:a70ffffc' 'v2.7.1@sha2:a70ffffc'
mut image-digest "latest" "OSV_IMAGE is not name@sha256" image.lock 'osv-scanner:v2.7.1@' 'osv-scanner:latest@'
mut image-digest "a missing key" "image.lock lacks OSV_IMAGE" image.lock $'\nOSV_IMAGE=' $'\nOSV_IMAGES='
mut image-digest "a literal FROM" "not a build arg" Dockerfile 'FROM ${ELIXIR_IMAGE} AS build' 'FROM elixir:latest AS build'
# install-pins
mut install-pins "a loose Hex version" "HEX_VERSION is missing" image.lock 'HEX_VERSION=2.8.0' 'HEX_VERSION=2.8'
mut install-pins "a short rebar3 checksum" "REBAR3_SHA256 is missing" image.lock 'REBAR3_SHA256=4df37f2f' 'REBAR3_SHA256=4df3'
mut install-pins "rebar3 mismatch does not fail" "rebar3 checksum mismatch" gates/install-tools.sh '[ "$got" = "$want_rebar" ] || { echo "install-tools: rebar3 sha256 is not the one in image.lock" >&2; exit 1; }' '[ "$got" = "$want_rebar" ] || true'
mut install-pins "Hex mismatch does not fail" "Hex version mismatch" gates/install-tools.sh '(see image.lock HEX_VERSION)" >&2; exit 1; fi' '(see image.lock HEX_VERSION)" >&2; fi'
mut install-pins "no set -e" "does not run under set -eu" gates/install-tools.sh 'set -eu' 'set -u'
mut install-pins "the pins are not read" "does not read HEX_VERSION" gates/install-tools.sh 's/^HEX_VERSION=//p' 's/^HEX_VERSIONX=//p'
# dockerfile
mut dockerfile "an unpinned mix local.hex" "unpinned .mix local" Dockerfile 'RUN sh gates/install-tools.sh && mix deps.get' 'RUN mix local.hex --force && mix deps.get'
mut dockerfile "the installer is not run" "does not RUN gates/install-tools.sh" Dockerfile 'RUN sh gates/install-tools.sh && mix deps.get' 'RUN mix deps.get'
mut dockerfile "the installer is not copied" "does not COPY gates/install-tools.sh" Dockerfile 'COPY gates/install-tools.sh ./gates/install-tools.sh' 'COPY mix.exs ./x.exs'
mut install-pins "deps.sh installs on its own" "only through gates/install-tools.sh" gates/deps.sh $'sh gates/install-tools.sh\n' $'mix local.hex --force\n'
mut dockerfile "single stage" "not multi-stage" Dockerfile 'FROM ${RUNTIME_IMAGE}' 'RUN true'
mut dockerfile "dev build" "does not set MIX_ENV=prod" Dockerfile 'ENV MIX_ENV=prod' 'ENV MIX_ENV=dev'
mut dockerfile "no release" "does not run .mix release" Dockerfile 'RUN mix release --path /out' 'RUN mix compile'
mut dockerfile "unlocked fetch" "does not fetch with" Dockerfile 'mix deps.get --only prod --check-locked' 'mix deps.get --only prod'
mut dockerfile "root user" "non-root numeric USER" Dockerfile 'USER 65532:65532' 'USER root'
mut dockerfile "uid 0" "non-root numeric USER" Dockerfile 'USER 65532:65532' 'USER 0'
mut dockerfile "ADD of a URL" "ADD of a URL" Dockerfile $'WORKDIR /app\n' $'WORKDIR /app\nADD https://x.invalid/a.tgz /a\n'
mut dockerfile "no stop signal" "no STOPSIGNAL" Dockerfile 'STOPSIGNAL SIGTERM' 'ENV STOP=none'
# targets
mut targets "verify without audit" "verify does not depend on audit" Makefile 'verify: check-fast sbom audit' 'verify: check-fast sbom'
mut targets "verify without sbom" "verify does not depend on sbom" Makefile 'verify: check-fast sbom audit' 'verify: check-fast audit'
mut targets "check-fast without the lock check" "check-fast does not run lock-check" Makefile 'fmt-check compile lock-check architecture test' 'fmt-check compile architecture test'
mut targets "check-fast without the tests" "check-fast does not run test" Makefile 'fmt-check compile lock-check architecture test' 'fmt-check compile lock-check architecture'
mut targets "check-fast without preflight" "check-fast does not depend on preflight" Makefile $'\ncheck-fast: preflight\n' $'\ncheck-fast:\n'
mut targets "a mutation target" "mutation" unit.mk $'image:\n' $'mutation:\n\t@echo "mutation: ok"\n\nimage:\n'
mut targets "a target without its ok line" "target fmt does not end" unit.mk '@echo "fmt: ok"' '@echo "fmt done"'
mut targets "a recipe that cannot fail" "cannot fail" unit.mk $'\t$(IN) mix format\n' $'\t$(IN) mix format || true\n'
mut targets "a dash-prefixed recipe" "cannot fail" unit.mk $'\t$(OFFLINE) $(TESTENV) $(IN) mix compile --force --warnings-as-errors\n' $'\t-$(OFFLINE) $(TESTENV) $(IN) mix compile --force --warnings-as-errors\n'
mut targets "no preflight target" "no .preflight. target" Makefile $'preflight:\n\t$(UNIT_DIR)gates/unit-check.sh' $'preflightx:\n\t$(UNIT_DIR)gates/unit-check.sh'
mut targets "the whole _build removed" "removes the whole _build" Makefile 'rm -rf $(UNIT_DIR)_build/*/lib/service' 'rm -rf $(UNIT_DIR)_build'
# mix-argv
mut mix-argv "the tests skip the dependency check" "weakens the check" unit.mk 'mix test --warnings-as-errors >' 'mix test --warnings-as-errors --no-deps-check >'
mut mix-argv "the architecture run is narrowed" "narrows or weakens" unit.mk 'mix test test/architecture' 'mix test test/architecture --only never'
mut mix-argv "a lock rewrite outside lock-write" "only lock-write may change the lock" unit.mk $'\t$(IN) mix format\n' $'\t$(IN) mix deps.unlock --all\n'
mut mix-argv "lock-check without --check-locked" "lock-check does not run" unit.mk 'mix deps.get --check-locked' 'mix deps.get'
mut mix-argv "an unknown task" "not an allowed task" unit.mk 'mix xref graph --format cycles' 'mix run graph --format cycles'
mut mix-argv "the compiler narrowed" "weakens the check" unit.mk $'mix compile --force --warnings-as-errors\n\t@echo "compile: ok"' $'mix compile --force --warnings-as-errors --no-compile\n\t@echo "compile: ok"'
# offline
mut offline "fmt-check online" "has an in-container run without" unit.mk $'\t$(OFFLINE) $(TESTENV) $(IN) mix format --check-formatted\n' $'\t$(TESTENV) $(IN) mix format --check-formatted\n'
mut offline "OFFLINE is not offline" "does not define OFFLINE" unit.mk 'OFFLINE := ELIXIR_OFFLINE=1' 'OFFLINE := ELIXIR_OFFLINE=0'
mut offline "sbom fetches online" "target sbom fetches code online" unit.mk 'mix sbom.cyclonedx --output bom.json' 'sh gates/deps.sh'
mut offline "the network is not cut" "does not cut the network" gates/in-elixir.sh 'net=(--network none)' 'net=(--network bridge)'
mut offline "capabilities kept" "does not drop every capability" gates/in-elixir.sh '--cap-drop ALL --security-opt' '--cap-add ALL --security-opt'
mut offline "a writable root" "does not mount the root filesystem read-only" gates/in-elixir.sh '--pids-limit 512 --read-only' '--pids-limit 512'
mut offline "privileges gainable" "does not forbid privilege gain" gates/in-elixir.sh '--security-opt no-new-privileges' '--security-opt seccomp=unconfined'
mut offline "no pids bound" "does not bound the process count" gates/in-elixir.sh ' --pids-limit 512' ' --pids 512'
mut offline "no cpu bound" "does not bound the cpu" gates/in-elixir.sh '--cpus 2 ' '--cpux 2 '
mut offline "no memory bound" "does not bound the memory" gates/in-elixir.sh ' --memory 2g' ' --mem 2g'
mut offline "running as root" "does not run as a non-root user" gates/in-elixir.sh $'  --user "${ELIXIR_USER:-$(id -u):$(id -g)}"\n' $'\n'
mut offline "privileged" "grants the container more than it needs" gates/in-elixir.sh '--security-opt no-new-privileges' '--security-opt no-new-privileges --privileged'
mut offline "an image not digest-pinned" "does not refuse an image" gates/in-elixir.sh '[[ $image =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]]' '[[ -n $image ]]'
mut offline "no pipefail" "does not run under set -euo pipefail" gates/in-elixir.sh 'set -euo pipefail' 'set -eu'
mut offline "no offline env" "does not set HEX_OFFLINE" gates/in-elixir.sh 'HEX_OFFLINE=1' 'HEX_OFFLINE_X=1' all
# static-analysis
mut static-analysis "warnings are not errors" "does not set elixirc_options" mix.exs 'elixirc_options: [warnings_as_errors: true]' 'elixirc_options: []'
mut static-analysis "warnings explicitly allowed" "sets warnings_as_errors: false" mix.exs 'warnings_as_errors: true' 'warnings_as_errors: false'
mut static-analysis "compile without the flag" "compile target does not pass" unit.mk $'mix compile --force --warnings-as-errors\n\t@echo "compile: ok"' $'mix compile --force\n\t@echo "compile: ok"'
mut static-analysis "test without the flag" "test target does not pass" unit.mk 'mix test --warnings-as-errors >' 'mix test >'
mut static-analysis "format without the check" "fmt-check target does not run" unit.mk $'mix format --check-formatted\n\t@echo "fmt-check: ok"' $'mix format\n\t@echo "fmt-check: ok"'
mut static-analysis "a loosened formatter" "loosens the formatter" .formatter.exs 'line_length: 120' $'line_length: 120,\n  import_deps: [:plug]'
mut static-analysis "a formatter that skips tests" "does not cover lib and test" .formatter.exs '"{lib,test}/**/*.{ex,exs}"' '"lib/**/*.ex"'
green "a comment in mix.exs naming a range and false" m_mix_comment
# suppressions
mut suppressions "a compile directive" "uses @compile" lib/service/core/event.ex $'  @max_id_length 64\n' $'  @max_id_length 64\n  @compile {:nowarn_unused_function, []}\n'
mut suppressions "a dialyzer directive" "uses @dialyzer" lib/service/shell/metrics.ex $'  use Agent\n' $'  use Agent\n  @dialyzer {:nowarn_function, start_link: 1}\n'
mut suppressions "the compiler option set from a test helper" "uses Code.put_compiler_option" test/test_helper.exs 'ExUnit.start(exclude: [], timeout: 30_000)' $'Code.put_compiler_option(:warnings_as_errors, false)\nExUnit.start(exclude: [], timeout: 30_000)'
mut suppressions "an on_load hook" "uses @on_load" lib/service/shell/trace.ex $'  @enforce_keys [:trace_id, :span_id, :flags]\n' $'  @on_load :boot\n  def boot, do: :ok\n  @enforce_keys [:trace_id, :span_id, :flags]\n'
# zones
mut zones "the core names the shell" "uses Service.Shell" lib/service/core/event.ex $'  @max_id_length 64\n' $'  @max_id_length 64\n  @x Service.Shell.Config\n'
mut zones "the core names the orchestration" "uses Service.Orchestration" lib/service/core/event.ex $'  @max_id_length 64\n' $'  @max_id_length 64\n  @x Service.Orchestration.SeenWindow\n'
mut zones "the core reads the clock" "uses System" lib/service/core/event.ex 'def max_id_length, do: @max_id_length' 'def max_id_length, do: System.system_time() && @max_id_length'
mut zones "the core prints" "uses IO" lib/service/core/ledger.ex 'def empty, do: %__MODULE__{}' 'def empty, do: IO.puts("x") && %__MODULE__{}'
mut zones "the core draws a random number" "uses Enum.random" lib/service/core/ledger.ex 'def empty, do: %__MODULE__{}' 'def empty, do: Enum.random([1]) && %__MODULE__{}'
mut zones "the core reads its own pid" "uses self" lib/service/core/ledger.ex 'def empty, do: %__MODULE__{}' 'def empty, do: self() && %__MODULE__{}'
mut zones "the core makes atoms from data" "uses String.to_atom" lib/service/core/ledger.ex 'def empty, do: %__MODULE__{}' 'def empty, do: String.to_atom("x") && %__MODULE__{}'
mut zones "the core spawns" "uses spawn" lib/service/core/ledger.ex 'def empty, do: %__MODULE__{}' 'def empty, do: spawn(fn -> :ok end) && %__MODULE__{}'
mut zones "the core imports" "uses import" lib/service/core/ledger.ex '  alias Service.Core.Event' '  import Enum'
mut zones "the core logs" "uses Logger" lib/service/core/ledger.ex 'def empty, do: %__MODULE__{}' 'def empty, do: Logger.info("x") && %__MODULE__{}'
mutfn zones "the core reads the clock in an interpolation" "uses System" m_core_interp
mut zones "the orchestration names the shell" "uses Service.Shell" lib/service/orchestration/ledger_server.ex '  alias Service.Orchestration.SeenWindow' '  alias Service.Shell.Logs'
mut zones "the orchestration reads the environment" "uses System" lib/service/orchestration/ledger_server.ex 'def default_window, do: @default_window' 'def default_window, do: System.get_env("A") && @default_window'
mut zones "the orchestration uses a vendor client" "uses Plug" lib/service/orchestration/ledger_server.ex 'def default_window, do: @default_window' 'def default_window, do: Plug.Conn.send_resp(nil, 200, "") && @default_window'
mut zones "the orchestration calls telemetry" "uses :telemetry" lib/service/orchestration/ledger_server.ex 'def default_window, do: @default_window' 'def default_window, do: :telemetry.execute([:a], %{}, %{}) && @default_window'
mut zones "a module named after another file" "must define exactly module" lib/service/core/ledger.ex 'defmodule Service.Core.Ledger do' 'defmodule Service.Core.Ledgr do'
mutfn zones "two modules in a file" "defines" m_second_module
mutfn zones "a file outside the zones" "outside the three zones" m_stray_lib
mutfn zones "an empty zone" "zone orchestration has no source" m_rm_zone
green "comments in the core naming forbidden calls" m_core_comment
green "strings in the core naming forbidden calls" m_core_string
green "a sigil and char literals in the core" m_core_sigil
green "a heredoc doc in the core naming forbidden calls" m_core_heredoc
green "a new pure file in the core" m_core_newfile
# arch-test
mut arch-test "the zone test lost its reads" "does not mention Arch.application_modules" test/architecture/architecture_test.exs 'Arch.application_modules' 'Arch.application_modulez' all
mut arch-test "the zone names" "does not mention :orchestration" test/architecture/architecture_test.exs ':orchestration' ':orchestratio' all
mut arch-test "the compiled-code reader" "does not hold :beam_lib.chunks" test/support/arch.ex ':beam_lib.chunks' ':beam_lib.chunkz'
mut arch-test "the effects deny list" "does not hold @erlang_effects" test/support/arch.ex '@erlang_effects' '@erlang_effectz' all
mut arch-test "the list atom denials" "does not deny [{]List, :to_atom" test/support/arch.ex '{List, :to_atom}' '{List, :to_atoms}'
mut arch-test "the core :erlang allowlist" "does not hold @core_erlang_pure" test/support/arch.ex '@core_erlang_pure' '@core_erlang_pur' all
mut arch-test "the function-level denials" "does not hold @impure_functions" test/support/arch.ex '@impure_functions' '@impure_functionz' all
mut arch-test "the honest-core control for the allowlist" "lacks .stay clean in the core" test/architecture/negative_test.exs 'stay clean in the core' 'stay fine'
mut arch-test "the env readers" "does not hold @env_readers" test/support/arch.ex '@env_readers' '@env_readerz' all
mutfn arch-test "too few planted families" "fewer than 30 core violation families" m_arch_families
mut arch-test "the honest control" "lacks .the honest core module stays clean" test/architecture/negative_test.exs 'the honest core module stays clean' 'an honest module'
mut arch-test "no cycle check" "xref graph --format cycles" unit.mk 'mix xref graph --format cycles --fail-above 0' 'mix xref graph --format stats'
mut arch-test "the architecture target skips the test" "does not run test/architecture" unit.mk 'mix test test/architecture' 'mix compile'
green "a renamed family label" m_arch_neg
# env-one-place
mut env-one-place "the shell reads the environment" "server.ex:[0-9]+ reads the environment" lib/service/shell/server.ex 'startup_log: false,' 'startup_log: System.get_env("Q"),'
mut env-one-place "Application.get_env in the orchestration" "ledger_server.ex:[0-9]+ reads the environment" lib/service/orchestration/ledger_server.ex 'def default_window, do: @default_window' 'def default_window, do: Application.get_env(:service, :w)'
mutfn env-one-place "an :os.getenv in the shell" "server.ex:[0-9]+ reads the environment" m_os_getenv
mut env-one-place "two reads in the config" "exactly once" lib/service/shell/config.ex 'def from_environment, do: from(System.get_env())' 'def from_environment, do: from(Map.merge(System.get_env(), System.get_env()))'
green "a comment naming the readers in the shell" m_shell_comment
# alert-rules: literal replacements asserted APPLIED (a mutation that changed nothing is a failure); an honest variant must stay GREEN
_okmut() { local name="$1" out; shift
  ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }
  fresh
  if ! sub "$@"; then bad "$name: mutation did not apply"; return; fi
  out="$(runcheck)"
  if [ "$out" = "service-elixir-check: ok" ]; then ok; else bad "$name: an honest variant went red: $(head -c 300 <<<"$out")"; fi; }
okmut() { dispatch "alert-rules $1" _okmut "$@"; }
AR=observability/alerts/elixir.rules.yml; AT=observability/alerts/elixir.rules.test.yml; RB=observability/RUNBOOK.md
# the heading line starts with '#': edit it through rbsub (exactly once), not through sub (which refuses an anchor that opens with a comment character)
rbsub() { python3 -I -B -c '
import sys
f, old, new = sys.argv[1:4]
s = open(f, encoding="utf-8").read()
if s.count(old) != 1: print("anchor occurs %d times: %r" % (s.count(old), old), file=sys.stderr); sys.exit(1)
open(f, "w", encoding="utf-8").write(s.replace(old, new))' "$U/$RB" "$1" "$2"; }
m_rb_gone() { rbsub $'\n## SvcMetricsAbsent\n' $'\n## Gone\n'; }
m_rb_fence() { rbsub $'\n## SvcMetricsAbsent\n' $'\n```\n## SvcMetricsAbsent\n```\n'; }
m_rb_tilde() { rbsub $'\n## SvcMetricsAbsent\n' $'\n~~~\n## SvcMetricsAbsent\n~~~\n'; }
m_rb_closed() { rbsub $'\n## SvcMetricsAbsent\n' $'\n~~~\ncode\n~~~\n## SvcMetricsAbsent\n'; }
mutfn alert-rules "runbook heading removed" "has no ## SvcMetricsAbsent heading" m_rb_gone
mutfn alert-rules "runbook heading only in a code fence" "has no ## SvcMetricsAbsent heading" m_rb_fence
mutfn alert-rules "runbook heading only in a tilde fence" "has no ## SvcMetricsAbsent heading" m_rb_tilde
_okfn() { local name="$1" fn="$2" out; ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }; fresh
  if ! "$fn"; then bad "$name: mutation did not apply"; return; fi
  out="$(runcheck)"; if [ "$out" = "service-elixir-check: ok" ]; then ok; else bad "$name: an honest variant went red: $(head -c 300 <<<"$out")"; fi; }
okfn() { dispatch "alert-rules $1" _okfn "$@"; }
okfn "runbook heading after a closed fence" m_rb_closed
mut alert-rules "runbook annotation dropped" "SvcMetricsAbsent has no runbook annotation" $AR 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'note: x'
mut alert-rules "runbook anchor of another alert" "SvcMetricsAbsent has no runbook annotation RUNBOOK.md#svcmetricsabsent" $AR 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'runbook: "RUNBOOK.md#svcmetricsfake"'
okmut "single-quoted runbook annotation" $AR 'runbook: "RUNBOOK.md#svcmetricsabsent"' "runbook: 'RUNBOOK.md#svcmetricsabsent'"
mut alert-rules "severity dropped from labels" "SvcMetricsAbsent has no severity" $AR $'absent(svc_build_info)\n        for: 5m\n        labels: {severity: page}' $'absent(svc_build_info)\n        for: 5m\n        labels: {team: x}'
mut alert-rules "severity only under annotations" "SvcMetricsAbsent has no severity" $AR $'absent(svc_build_info)\n        for: 5m\n        labels: {severity: page}\n        annotations:' $'absent(svc_build_info)\n        for: 5m\n        labels: {team: x}\n        annotations:\n          severity: page'
mut alert-rules "rule_files names another file" "rule_files must list exactly elixir.rules.yml" $AT "- elixir.rules.yml" '- other.rules.yml'
mut alert-rules "alert without a firing case" "SvcMetricsAbsent has no firing case" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: Other\n    exp_alerts:\n    - exp_labels:'
mut alert-rules "alert without a quiet case" "SvcMetricsAbsent has no quiet case" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: Other\n    exp_alerts: []'
mut alert-rules "the only firing case becomes [ ]" "SvcMetricsAbsent has no firing case" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: SvcMetricsAbsent\n    exp_alerts: [ ]\n  - eval_time: 10m\n    alertname: Other\n    exp_alerts:\n    - exp_labels:'
mut alert-rules "a test item with exp_alerts: null" "has no exp_alerts: add" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts: null'
mut alert-rules "a test item with a bare exp_alerts:" "has no exp_alerts: add" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts:'
okmut "a quiet case written [ ] with a comment" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts: [ ]  # quiet'
okmut "exp_alerts written before alertname" $AT $'- eval_time: 10m\n    alertname: SvcMetricsAbsent\n    exp_alerts: []' $'- eval_time: 10m\n    exp_alerts: []\n    alertname: SvcMetricsAbsent'
m_ar_rm_test() { [ -f "$U/$AT" ] && rm "$U/$AT"; }
m_ar_rm_rules() { [ -f "$U/$AR" ] && rm "$U/$AR"; }
m_ar_rm_dir() { [ -d "$U/observability/alerts" ] && rm -rf "$U/observability/alerts"; }
m_ar_stray_alerts() { [ -d "$U/observability/alerts" ] && printf 'x\n' >"$U/observability/alerts/extra.txt"; }
m_ar_stray_obs() { [ -d "$U/observability" ] && printf 'x\n' >"$U/observability/notes.md"; }
m_ar_rm_runbook() { [ -f "$U/$RB" ] && rm "$U/$RB"; }
mutfn alert-rules "rules file without its test" "has no sibling elixir.rules.test.yml" m_ar_rm_test
mutfn alert-rules "test file without its rules" "has no sibling rules file" m_ar_rm_rules
mutfn alert-rules "alerts directory deleted" "ships alert rules" m_ar_rm_dir
mutfn alert-rules "stray file in observability/alerts" "extra.txt is not" m_ar_stray_alerts
mutfn alert-rules "stray file in observability" "notes.md is outside the allowlist" m_ar_stray_obs
mutfn alert-rules "RUNBOOK deleted" "RUNBOOK.md is missing" m_ar_rm_runbook
mut alert-rules "promtool tag latest" "prometheus.tag must not be latest" observability/image.lock 'prometheus.tag = v3.16.0' 'prometheus.tag = latest'
mut alert-rules "promtool digest not sha256" "prometheus.digest is not sha256" observability/image.lock 'prometheus.digest = sha256:' 'prometheus.digest = md5:'
mut alert-rules "rule selects an undeclared series" "selects svc_build_infox, which emitted-metrics.yaml does not declare" $AR 'absent(svc_build_info)' 'absent(svc_build_infox)'
mut alert-rules "series no longer declared" "selects svc_build_info, which emitted-metrics.yaml does not declare" observability/emitted-metrics.yaml '- name: svc_build_info' '- name: svc_build_infox'
mut alert-rules "required-metrics bullet dropped" "svc_build_info, which README's required-metrics list does not name" README.md $'- `svc_build_info`\n' ''
mut alert-rules "required metric no rule selects" "lists svc_ledger_balance_minor as required but no rule selects it" README.md $'- `svc_build_info`\n' $'- `svc_build_info`\n- `svc_ledger_balance_minor`\n'
mut alert-rules "README alert row dropped" "README alert table has no row for SvcMetricsAbsent" README.md $'| SvcMetricsAbsent | `svc_build_info` | page |\n' ''
mut alert-rules "README alert row for a ghost alert" "README alert table names SvcGhost, which no rule defines" README.md '| SvcMetricsAbsent |' '| SvcGhost |'
mut alert-rules "README row series differ" "the series of SvcMetricsAbsent differ" README.md '| SvcMetricsAbsent | `svc_build_info` |' '| SvcMetricsAbsent | `svc_commands_total` |'
mut alert-rules "README row severity differs" "the severity of SvcMetricsAbsent is warning" README.md '| SvcMetricsAbsent | `svc_build_info` | page |' '| SvcMetricsAbsent | `svc_build_info` | warning |'
m_ar_double_page() { python3 -I -B -c '
import sys
f = sys.argv[1]
s = open(f, encoding="utf-8").read()
i = s.index("- alert: SvcJournalAppendFailing"); j = s.index("- alert:", i + 5) if "- alert:" in s[i + 5:] else len(s)
k = s.index("- alert: SvcCommandsInvalidRatioHigh"); k2 = s.index("- alert:", k + 5) if "- alert:" in s[k + 5:] else len(s)
blk = s[k:k2]
nb = blk.replace("outcome=\"invalid\"", "outcome=\"failed\"").replace("severity: warning", "severity: page")
if nb == blk or "failed" not in nb: sys.exit(1)
open(f, "w", encoding="utf-8").write(s[:k] + nb + s[k2:])' "$U/$AR"; }
mutfn alert-rules "two page alerts select the failed series" "both page and select the same series" m_ar_double_page
# endpoints
mut endpoints "no readiness route" "no dispatch clause for /readyz" lib/service/shell/router.ex 'defp dispatch("GET", ["readyz"], conn, ctx) do' 'defp dispatch("GET", ["readyzz"], conn, ctx) do'
mut endpoints "no liveness route" "no dispatch clause for /healthz" lib/service/shell/router.ex 'defp dispatch("GET", ["healthz"], conn, _ctx)' 'defp dispatch("GET", ["healthzz"], conn, _ctx)'
mut endpoints "no metrics route" "no dispatch clause for /metrics" lib/service/shell/router.ex 'defp dispatch("GET", ["metrics"], conn, ctx)' 'defp dispatch("GET", ["metricsx"], conn, ctx)'
mutfn endpoints "the tree is flat again" "supervision: the top level must be" m_server_flat
mut endpoints "the data supervisor is not rest_for_one" "supervision: the top level must be" lib/service/shell/server.ex '[strategy: :rest_for_one]' '[strategy: :one_for_one]'
mut endpoints "the drain waits before it flips" "must flip readiness" lib/service/shell/server.ex $'    :ok = Lifecycle.drain(lifecycle)\n    Process.sleep(Keyword.get(opts, :drain_millis, millis))' $'    Process.sleep(Keyword.get(opts, :drain_millis, millis))\n    :ok = Lifecycle.drain(lifecycle)'
mut endpoints "the listener cuts requests in flight" "shutdown_timeout" lib/service/shell/server.ex 'thousand_island_options: [shutdown_timeout: config.shutdown_millis]' 'thousand_island_options: []'
mut endpoints "SIGTERM does not drain" "does not call Server.drain" lib/service/shell/application.ex '    Server.drain(config, supervisor)' '    :ok'
mut endpoints "readiness not consulted" "does not consult readiness" lib/service/shell/router.ex 'if Lifecycle.ready?(ctx.lifecycle), do:' 'if true, do:'
mut endpoints "no trace propagation" "does not handle the traceparent" lib/service/shell/router.ex 'traceparent' 'tracexxxxxx' all
# observability
mut observability "a malformed metric name" "does not match svc" observability/emitted-metrics.yaml '- name: svc_build_info' '- name: Svc_Build'
mut observability "a metric of an unknown type" "has type" observability/emitted-metrics.yaml '  type: counter' '  type: summary'
mut observability "a declared metric nobody emits" "no source emits it" observability/emitted-metrics.yaml '- name: svc_ledger_balance_minor' '- name: svc_ledger_balance_gone'
mut observability "labels that are not a list" "labels are not" observability/emitted-metrics.yaml '  labels: [command, outcome]' '  labels: command'
mut observability "a span whose emitter is missing" "emitted_by" observability/spans.yaml 'emitted_by: lib/service/shell/router.ex' 'emitted_by: lib/service/shell/routerx.ex'
mut observability "a malformed span name" "does not match svc" observability/spans.yaml '- name: svc.deposit' '- name: Deposit'
mutfn observability "a line outside the grammar" "outside the manifest grammar" m_yaml_garbage
mutfn observability "a span declared twice" "declares svc.deposit twice" m_yaml_dup
mut observability "the build info series gone" "svc_build_info is not declared" observability/emitted-metrics.yaml 'svc_build_info' 'svc_build_infx' all
# production-yaml
mut production-yaml "a cited test that does not exist" "has no test or property named" production.yaml '::an uncovered withdrawal is rejected and leaves the ledger alone' '::nope'
mut production-yaml "a cited file that does not exist" "does not exist" production.yaml 'shell/shutdown_test.exs::' 'shell/shutdowns_test.exs::'
mut production-yaml "the wrong language" "language is not elixir" production.yaml '  language: elixir' '  language: kotlin'
mut production-yaml "a gate that is not a target" "gates.cheap" production.yaml 'cheap: "make check-fast"' 'cheap: "make nope"'
mut production-yaml "a driven file that does not exist" "driven path" production.yaml 'config: lib/service/shell/config.ex#from' 'config: lib/service/shell/configx.ex#from'
mut production-yaml "a missing section" "lacks the out_of_scope" production.yaml $'\nout_of_scope:\n' $'\nout_of_scopes:\n'
mutfn production-yaml "too few cited tests" "fewer than 10" m_prod_cites
# test-sources
mutfn test-sources "a test that halts" "System.halt" m_test_halt
mutfn test-sources "a skipped test" "@tag" m_test_skip
mutfn test-sources "a test that shells out" "System.cmd" m_test_cmd
mutfn test-sources "a pending test" "no body" m_pending_test
mutfn test-sources "a file that is not a test case" "does not .use ExUnit.Case" m_test_notcase
mut test-sources "an excluded tag" "exclude: .." test/test_helper.exs 'exclude: []' 'exclude: [:slow]'
mut test-sources "a narrowed run" "narrows the run" test/test_helper.exs 'timeout: 30_000)' 'timeout: 30_000, max_failures: 1)'
mut test-sources "the runner reconfigured" "ExUnit.configure" test/shell/logs_test.exs $'  alias Service.Shell.Logs\n' $'  alias Service.Shell.Logs\n  ExUnit.configure(exclude: [:x])\n'
green "words skip and halt in a comment and a string of a test" m_test_word_skip
# workflow-paths
mutfn workflow-paths "a second job" "ONE job" m_wf_second_job
mut workflow-paths "no job timeout" "no timeout-minutes, or one above 15" .github/workflows/elixir-unit.yml '    timeout-minutes: 10' '    timeout-minutes: 25'
mut workflow-paths "_build not cached" "cache does not hold _build" .github/workflows/elixir-unit.yml $'            ${{ inputs.working-directory || \'.\' }}/_build\n' ''
mut workflow-paths "the cache key ignores the lock" "key does not hash mix.lock" .github/workflows/elixir-unit.yml "hashFiles('**/mix.exs', '**/mix.lock', '**/image.lock')" "hashFiles('**/mix.exs', '**/image.lock')"
mut workflow-paths "a schedule" "defines a schedule" .github/workflows/elixir-unit.yml $'  workflow_call:\n    inputs:' $'  schedule:\n    - cron: "1 2 * * *"\n  workflow_call:\n    inputs:'
mutfn workflow-paths "filters that differ" "differ|does not cover lib" m_wf_pathdiff
mut workflow-paths "a build file left out" "does not cover security" .github/workflows/elixir-unit.yml '      - "security/**"' '      - "securityx/**"' all
mut workflow-paths "an unpinned action" "is not pinned to a 40-hex commit" .github/workflows/elixir-unit.yml 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683 # v4.2.2' 'actions/checkout@v4' all
mut workflow-paths "a writable token" "is not .permissions: contents: read" .github/workflows/elixir-unit.yml 'contents: read' 'contents: write'
mut workflow-paths "a secret" "uses pull_request_target or a secret" .github/workflows/elixir-unit.yml '        run: make deps' $'        env:\n          T: ${{ secrets.TOKEN }}\n        run: make deps' all
mut workflow-paths "pull_request_target" "uses pull_request_target or a secret" .github/workflows/elixir-unit.yml $'  pull_request:\n' $'  pull_request_target:\n'
mut workflow-paths "verify never runs" "never runs .make verify." .github/workflows/elixir-unit.yml '        run: make verify' '        run: make check-fast'
mut workflow-paths "no working directory" "cannot be called with a working-directory" .github/workflows/elixir-unit.yml $'    inputs:\n      working-directory:\n' $'    inputs:\n      workdir:\n'
green "path filters in another order" m_wf_reorder
# gate-copy
mutfn gate-copy "a drifted copy" "differs from scripts/service-elixir-check.sh" m_gate_append
mutfn gate-copy "a copy that is not executable" "is not executable" m_gate_nox
# service-name
mut service-name "a bad service name" "service.name" production.yaml 'name: <SERVICE>' 'name: Bad_Name'
mut service-name "another app name" "app is not :service" mix.exs 'app: :service,' 'app: :svc,'
m_name_kebab() { py production.yaml 's = s.replace("name: <SERVICE>", "name: my-service-2", 1)'; }
green "a lower kebab-case service name" m_name_kebab
# manifest (only in the module tree: an assembled repository has no module.json)
if [ "$MANI" = 1 ]; then
  manifest "" "control: module.json agrees with the template" "" "" ""
  manifest manifest "id is not the directory" "id .* is not the directory name" '"id": "service-elixir"' '"id": "service-x"'
  manifest manifest "another language" "unit.language is not elixir" '"language": "elixir"' '"language": "kotlin"'
  manifest manifest "a placement glob removed" "lib/service/core/event.ex matches no placement glob" $'    "lib/**": "unit",\n' ''
  manifest manifest "an exclude removed" "does not exclude" '"**/.mix-home/**",' ''
  manifest manifest "a bad placement zone" "has zone" '"mix.exs": "unit"' '"mix.exs": "nowhere"'
fi

# a rule that crashes is ONE named finding, never a traceback, and self-count says it did not finish
_crash() {
  ctl control _runctl || { bad "crash: the unmutated control is not green"; return; }
  fresh; local c="$W/check-crash.sh" out
  python3 -I -B -c '
import sys
s = open(sys.argv[1]).read(); old = "    for f in REQUIRED:\n        if not isreg(os.path.join(d, f)):"
assert s.count(old) == 1
open(sys.argv[2], "w").write(s.replace(old, "    for f in REQUIRED:\n        raise ValueError(\"boom\")\n        if not isreg(os.path.join(d, f)):"))' "$CHECK" "$c" || { bad "crash: mutation did not apply"; return; }
  chmod +x "$c"; mkdir -p "$W/crashmod/scripts"; cp "$c" "$W/crashmod/scripts/service-elixir-check.sh"; cp -R "$U" "$W/crashmod/template"
  out="$(timeout 60 "$W/crashmod/scripts/service-elixir-check.sh" "$W/crashmod/template" 2>&1 || true)"
  if grep -q Traceback <<<"$out"; then bad "crash: a rule crash printed a traceback"; return; fi
  if grep -q '^FAIL files: internal error: ValueError' <<<"$out" && grep -q '^FAIL self-count: rule files did not run to its end' <<<"$out"; then ok; else bad "crash: a crashing rule is not one named finding plus self-count: $(head -c 300 <<<"$out")"; fi; }
dispatch "crash a crashing rule is a named finding" _crash

# --only RULE reports that rule alone; an unknown rule and an unknown flag are exit 2, never a silent green
_only() {
  fresh; py .gitignore 's = s.replace("_build/\n", "", 1)' && py image.lock 's = s.replace("HEX_VERSION=2.8.0", "HEX_VERSION=x", 1)' || { bad "only: mutation did not apply"; return; }
  local out; out="$("$CHECK" --only gitignore "$U" 2>&1)"
  if grep -q '^FAIL gitignore:' <<<"$out" && ! grep -q '^FAIL install-pins:' <<<"$out"; then ok; else bad "--only gitignore did not isolate its rule: $(head -c 200 <<<"$out")"; fi; }
dispatch "only isolates one rule" _only
_usage_rule() { fresh; "$CHECK" --only no-such-rule "$U" >/dev/null 2>&1; [ $? -eq 2 ] && ok || bad "unknown --only rule is not exit 2"; }
dispatch "usage an unknown rule is exit 2" _usage_rule
_usage_flag() { "$CHECK" --bogus >/dev/null 2>&1; [ $? -eq 2 ] && ok || bad "unknown flag is not exit 2"; }
dispatch "usage an unknown flag is exit 2" _usage_flag
# every rule named in the header comment exists in RULES and the other way round
_rules_listed() {
  local listed declared
  listed="$(sed -n 's/^#   \([a-z][a-z-]*\)  .*/\1/p' "$CHECK" | sort -u | tr '\n' ' ')"
  declared="$(python3 -I -B -c '
import re, sys
s = open(sys.argv[1]).read(); m = re.search(r"RULES = \[(.*?)\]\nif only", s, re.S)
print(" ".join(sorted(re.findall(r"\"([a-z-]+)\"", m.group(1)))) + " ")' "$CHECK")"
  if [ "$listed" = "$declared" ]; then ok; else bad "the header lists different rules than RULES: [$listed] vs [$declared]"; fi; }
dispatch "rules the header and RULES agree" _rules_listed
# every rule has at least one mutation in this file (the rule name is the first word of a mut/mutfn/manifest call)
_rule_coverage() {
  local r missing=""
  for r in $(sed -n 's/^#   \([a-z][a-z-]*\)  .*/\1/p' "$CHECK" | sort -u); do
    [ "$r" = self-count ] && continue
    grep -Eq "^[[:space:]]*(mut|mutfn|manifest) \"?$r\"? " "$HERE/service-elixir-selftest-core.sh" || missing="$missing $r"
  done
  if [ -z "$missing" ]; then ok; else bad "rules with no mutation case:$missing"; fi; }
dispatch "rules every rule has a mutation case" _rule_coverage
# the wrapper removes only the container THIS run created: by id from --cidfile, never by name (a name may be someone else's), also after a
# timeout (`timeout` kills only the docker CLIENT) and a signal sent to the wrapper alone; the cidfile is in a private directory that no container
# mounts (code in a container could otherwise write a foreign id there), and its content must be exactly one 64-hex line; the client runs in the
# background with stdin kept so a TERM/INT is forwarded at once. A fake `docker` on PATH records its calls and honours --cidfile (an id only on a
# successful create; refuses an existing file); FAKE_CONFLICT=1 is a name conflict (rc 125, no cidfile); FAKE_FOREIGN=<id> makes the "container"
# write that id into every mounted path it can see; FAKE_CIDCONTENT=garbage|two corrupts the cidfile; FAKE_RC is its exit code.
_ew_setup() { JB="$W/jwbin"; mkdir -p "$JB"
# a fake `timeout` for the two-TERM case ONLY (FWD_LOG set; any other run execs the real one): GNU `timeout` hands a TERM to the client TWICE (the child, then its group), and the client's own log counts that burst once or twice by host load, so the client cannot tell how many TERMs the WRAPPER forwarded
# this stand-in logs one FWD per TERM it receives from the wrapper (before it passes it on to the real timeout), so the count is the wrapper's, exactly
cat >"$JB/timeout" <<'SHIM'
#!/bin/bash
d="$(dirname "$0")"; real="$(PATH="${PATH#"$d:"}" command -v timeout)"
[ -n "${FWD_LOG:-}" ] || exec "$real" "$@"
trap 'echo FWD >>"$FWD_LOG"; kill -TERM "$rp" 2>/dev/null' TERM
"$real" "$@" <&0 & rp=$!
rc=0; wait "$rp" || rc=$?
while kill -0 "$rp" 2>/dev/null; do wait "$rp" || rc=$?; done
exit "$rc"
SHIM
chmod +x "$JB/timeout"
cat >"$JB/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
cid=""; prev=""
for a in "$@"; do
  [ "$prev" = --cidfile ] && cid="$a"
  if [ "$prev" = -v ] && [ -n "${FAKE_FOREIGN:-}" ]; then
    src="${a%%:*}"
    if [ -d "$src" ]; then
      mkdir -p "$src/cid"
      for f in "$src/cid" "$src/sync.cid" "$src/run.cid"; do [ -d "$f" ] || echo "$FAKE_FOREIGN" >"$f"; done
      echo "$FAKE_FOREIGN" >"$src/cid/sync.cid"; echo "$FAKE_FOREIGN" >"$src/cid/run.cid"
      find "$src" -name '*cid*' -type f 2>/dev/null | while read -r f; do echo "$FAKE_FOREIGN" >"$f"; done
    fi
  fi
  prev="$a"
done
if [ "$1" = run ]; then
  [ -z "${FAKE_CONFLICT:-}" ] || { echo "name conflict" >&2; exit 125; }
  if [ -n "$cid" ]; then
    [ ! -e "$cid" ] || exit 125
    case "${FAKE_CIDCONTENT:-}" in
      garbage) echo "not-a-container-id" >"$cid" ;;
      two) printf '%s\n%s\n' "$(printf '%064x' 1)" "$(printf '%064x' 2)" >"$cid" ;;
      *) printf '%048x%016x\n' 0 "$$" >"$cid" ;;
    esac
  fi
  [ -z "${FAKE_STDIN:-}" ] || cat >"$FAKE_DOCKER_LOG.stdin"
  if [ -n "${FAKE_IGNORE:-}" ]; then trap '' TERM INT; elif [ -n "${FAKE_STUBBORN:-}" ]; then trap 'echo "SIGNAL TERM" >>"$FAKE_DOCKER_LOG"' TERM INT; else trap 'echo "SIGNAL TERM" >>"$FAKE_DOCKER_LOG"; kill $sp 2>/dev/null; exit 143' TERM; trap 'echo "SIGNAL INT" >>"$FAKE_DOCKER_LOG"; kill $sp 2>/dev/null; exit 130' INT; fi
  if [ -n "${FAKE_STUBBORN:-}" ]; then ( trap '' TERM INT; i=0; while [ ! -e "$FAKE_DOCKER_LOG.release" ] && [ "$i" -lt "${FAKE_CAP:-1200}" ]; do /bin/sleep 0.05; i=$((i + 1)); done ) & sp=$!   # its own sleep outlives a signal sent to the whole group (audit.sh runs the client under `timeout`)
  else sleep "${FAKE_SLEEP:-30}" & sp=$!; fi
  echo READY >>"$FAKE_DOCKER_LOG"
  if [ -n "${FAKE_STUBBORN:-}" ]; then while kill -0 $sp 2>/dev/null; do wait $sp; done; echo END >>"$FAKE_DOCKER_LOG"; exit "${FAKE_RC:-0}"; fi   # a client that logs each signal and keeps going until its own sleep is over (END)
  wait $sp
  exit "${FAKE_RC:-0}"
fi
exit 0
FAKE
chmod +x "$JB/docker"
# a fake `cat` that HOLDS when it reads the cidfile of a run started with FAKE_HOLD: it logs HOLD (the event), then waits for the test to release it (a file), so a signal can be landed INSIDE the wrapper's cleanup, deterministically
cat >"$JB/cat" <<'FAKE'
#!/bin/sh
case "$*" in */cid) if [ -n "${FAKE_HOLD:-}" ]; then echo HOLD >>"$FAKE_DOCKER_LOG"; i=0; while [ ! -e "$FAKE_DOCKER_LOG.release" ] && [ "$i" -lt 1200 ]; do /bin/sleep 0.05; i=$((i + 1)); done; fi ;; esac
exec /bin/cat "$@"
FAKE
chmod +x "$JB/cat"
# a mktemp that, when FAKE_MKTEMP_HOLD=<path> is set, makes the directory and then holds (ignoring TERM, like a loaded box where the signal lands in that window): it writes <path>.held (the EVENT "the directory exists")
# and returns only once <path>.go exists (the test's release, created after it signalled the wrapper), with a 60 s hang guard

cat >"$JB/mktemp" <<'FAKE'
#!/bin/bash
PATH="${PATH#*:}"; d="$(mktemp "$@")" || exit 1; echo "$d"
if [ -n "${FAKE_MKTEMP_HOLD:-}" ]; then trap '' TERM INT; : >"$FAKE_MKTEMP_HOLD.held"; for _ in $(seq 1 600); do [ ! -e "$FAKE_MKTEMP_HOLD.go" ] || break; /bin/sleep 0.1; done; fi
FAKE
chmod +x "$JB/mktemp"
JFOREIGN=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee; }
# jw_ready LOG: wait (at most 60 s) until the fake docker has installed its signal traps (a line READY): a signal sent on a clock alone can land on a loaded host before the client or the wrapper is armed
jw_ready() { local i; for ((i = 0; i < 600; i++)); do grep -q '^READY$' "$1" 2>/dev/null && return 0; [ -z "${2:-}" ] || kill -0 "$2" 2>/dev/null || { grep -q '^READY$' "$1" 2>/dev/null; return; }; /bin/sleep 0.1; done; return 1; }   # optional PID: the process that would emit the line; once it has exited, ONE final grep decides (the 60 s bound is only a hang guard)
jw_line() { local i; for ((i = 0; i < ${JW_BOUND:-60} * 10; i++)); do grep -q "$2" "$1" 2>/dev/null && return 0; if [ -n "${3:-}" ] && ! kill -0 "$3" 2>/dev/null; then grep -q "$2" "$1" 2>/dev/null; return; fi; /bin/sleep 0.1; done; return 1; }   # jw_line LOG REGEX [PID]: wait for an event line; once PID (the emitting wrapper) has exited, one last grep and stop, the 60 s is only a hang guard
# jw_wait PID: `wait` for the wrapper with a HANG GUARD, not an assertion: a watchdog KILLs it after 120 s (rc 137), so a wrapper that hangs cannot hang the suite; a healthy one never gets near it
jw_wait() { local p="$1" wd r=0; ( trap 'kill "$sl" 2>/dev/null; exit 0' TERM; /bin/sleep 120 & sl=$!; wait "$sl"; kill -KILL "$p" 2>/dev/null ) >/dev/null 2>&1 & wd=$!; wait "$p" || r=$?; kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null || true; return $r; }
# jw_clientpid TMPDIR: the pid of the fake client (its cidfile carries it in the last 16 hex digits); jw_alive PID: prints 1 when it still runs (and ends it), 0 when it is gone, nothing for no pid
jw_clientpid() { local f id; for f in "$1"/*cid.*/cid; do [ -s "$f" ] || continue; id="$(cat "$f")"; if [[ $id =~ ^[0-9a-f]{64}$ ]]; then echo $((16#${id:48:16})); return 0; fi; done; return 1; }
jw_alive() { [ -n "$1" ] || return 0; if kill -0 "$1" 2>/dev/null; then echo 1; kill -KILL "$1" 2>/dev/null || true; else echo 0; fi; }
jwrun() { # <wrapper> <tag> <timeout-secs> <env...>: the wrapper under `timeout` (the process group, or --foreground when JW_FG=1) against the fake docker
  local w="$1" tag="$2" to="$3" t; shift 3; t="$W/jw.$tag"; rm -rf "$t"; mkdir -p "$t/tmp"; : >"$t/docker.log"
  local fg=""; [ -z "${JW_FG:-}" ] || fg="--foreground"
  local ep=(env "$@" PATH="$JB:$PATH" TMPDIR="${JW_TMPDIR:-$t/tmp}" FAKE_DOCKER_LOG="$t/docker.log")
  if [ -n "${JW_MKT:-}" ]; then   # TERM by hand to the wrapper once its mktemp has made the directory and is holding (the EVENT is <hold>.held), then release the hold: the TERM lands between mktemp and the cleanup trap by construction, on any host load
    ( cd "$U" && { "${ep[@]}" FAKE_MKTEMP_HOLD="$t/hold" "$w" ${JW_ARGS:-true} </dev/null >/dev/null 2>&1 & p=$!; for ((i = 0; i < 600; i++)); do [ ! -e "$t/hold.held" ] || break; kill -0 "$p" 2>/dev/null || { [ -e "$t/hold.held" ]; break; }; /bin/sleep 0.1; done; kill -TERM "$p"; : >"$t/hold.go"; r=0; jw_wait "$p" || r=$?; echo "$r" >"$t/rc"; } ) 2>/dev/null
  elif [ -n "${JW_TERM2:-}" ]; then   # two TERMs by hand to the async wrapper, each on an EVENT: the first once the client is armed (READY), the second once the client has logged the forwarded one (the wrapper is then inside its bounded wait). What the wrapper did is read from the log at its exit: how many TERMs the client got, and whether the client was still running (no END)
    ( cd "$U" || exit 1; "${ep[@]}" FWD_LOG="$t/fwd.log" "$w" ${JW_ARGS:-true} </dev/null >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; kill -TERM "$p"; jw_line "$t/docker.log" '^SIGNAL TERM$' "$p"; kill -TERM "$p"
      r=0; wait "$p" || r=$?; echo "$r" >"$t/rc"; { if [ -e "$t/fwd.log" ]; then grep -c '^FWD$' "$t/fwd.log" || true; else grep -c '^SIGNAL TERM$' "$t/docker.log" || true; fi; } >"$t/terms"; if grep -q '^END$' "$t/docker.log"; then echo 1; else echo 0; fi >"$t/ended"; : >"$t/docker.log.release" ) 2>/dev/null
  elif [ -n "${JW_HAND:-}" ]; then   # the signal `timeout` would send, by hand to the wrapper ALONE (what `timeout --foreground` does) once the client is armed (READY): an event, not a clock
    ( cd "$U" && { printf 'piped-in' | "${ep[@]}" ${JW_SHIM:+python3 -I -c 'import os,signal,sys;signal.signal(signal.SIGINT,signal.SIG_DFL);os.execvp(sys.argv[1],sys.argv[1:])'} "$w" ${JW_ARGS:-true} >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; cpid=""; [ -z "${JW_ALIVE:-}" ] || cpid="$(jw_clientpid "$t/tmp")"; kill -"$JW_HAND" "$p"; r=0; jw_wait "$p" || r=$?; echo "$r" >"$t/rc"; jw_alive "$cpid" >"$t/alive"; } ) 2>/dev/null
  elif [ -n "${JW_CLEAN2:-}" ]; then   # a SECOND TERM that lands INSIDE the cleanup (`timeout` signals the child and then its group): the first on READY, the second once the fake `cat` holds the wrapper at the cidfile read (HOLD), then the hold is released. Every step is an event
    ( cd "$U" || exit 1; "${ep[@]}" "$w" ${JW_ARGS:-true} </dev/null >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; kill -TERM "$p"; jw_line "$t/docker.log" '^HOLD$' "$p"; kill -TERM "$p"; : >"$t/docker.log.release"; r=0; jw_wait "$p" || r=$?; echo "$r" >"$t/rc" ) 2>/dev/null
  elif [ -n "${JW_READY_TERM:-}" ]; then   # a `timeout` that fires on an EVENT, not a clock: TERM to `timeout` itself once the fake client is armed (READY), which it forwards to the wrapper and the group exactly as its expiry does
    ( cd "$U" && { printf 'piped-in' | "${ep[@]}" timeout $fg "$to" "$w" ${JW_ARGS:-true} >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; kill -TERM "$p"; r=0; wait "$p" || r=$?; echo "$r" >"$t/rc"; } ) 2>/dev/null
  else
    ( cd "$U" && printf 'piped-in' | "${ep[@]}" timeout ${JW_PS:+--preserve-status} ${JW_SIG:+-s "$JW_SIG"} $fg "$to" ${JW_SIG:+python3 -I -c 'import os,signal,sys;signal.signal(signal.SIGINT,signal.SIG_DFL);os.execvp(sys.argv[1],sys.argv[1:])'} "$w" ${JW_ARGS:-true} >/dev/null 2>&1; echo "$?" >"$t/rc" )
  fi
  JWLOG="$t/docker.log"; JWTMP="$t/tmp"; JWRC="$(cat "$t/rc")"
}
jwleft() { find "$JWTMP" -maxdepth 1 \( -name 'in-elixir-cid.*' -o -name 'audit-cid.*' \) | wc -l | tr -d ' '; }
jw_cases() { # <label> <wrapper> [quick]: prints each broken behaviour, returns 0 when all hold
  local w="$2" q="${3:-}" ok=0 id64='^rm -f [0-9a-f]{64}$'
  jwrun "$w" a 120 FAKE_CONFLICT=1 FAKE_SLEEP=0 IN_ELIXIR_NAME=someone-elses; if grep -q '^rm ' "$JWLOG"; then echo "$1: a name conflict removed something: $(grep '^rm ' "$JWLOG")"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  # a TMPDIR that is a symlink into the unit, or a relative one inside it, would put the cidfile under a mount: refused (rc 2) before any container starts
  ln -sfn "$U" "$W/jwlnk"; mkdir -p "$U/rel"
  JW_TMPDIR="$W/jwlnk" jwrun "$w" n 120 FAKE_SLEEP=0; if [ "$JWRC" != 2 ] || grep -q '^run ' "$JWLOG"; then echo "$1: a TMPDIR that is a symlink into the unit was not refused (rc $JWRC)"; ok=1; fi
  JW_TMPDIR="rel" jwrun "$w" o 120 FAKE_SLEEP=0; if [ "$JWRC" != 2 ] || grep -q '^run ' "$JWLOG"; then echo "$1: a relative TMPDIR inside the unit was not refused (rc $JWRC)"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  # a TERM that lands after the directory exists but before the cleanup is armed must not leave it behind (the fake mktemp holds after creating it until the TERM has been sent by hand: an event, not a 1 s clock)
  JW_MKT=1 jwrun "$w" p 120 FAKE_SLEEP=0; if [ "$(jwleft)" != 0 ]; then echo "$1: a TERM between mktemp and the cleanup trap left a per-run directory behind: $(find "$JWTMP" -maxdepth 1 -name '*-cid.*')"; ok=1; fi
  # b and h are independent (own tag, docker log, TMPDIR) and m too: they run side by side, one subshell and one output file each, replayed in call order.
  # _jb: the bound the client-never-signalled wait (jw_line, the stubborn fake client) may take. A MUTANT run (quick) that never forwards the signal can only be seen by that wait running out,
  # so it gets 15 s; the real wrapper (not quick) forwards at once and keeps the 60 s hang guard.
  local _g _gd="$W/jw.grp" _jb=60 _p1 _p2 _p4; [ -z "$q" ] || _jb=15; rm -rf "$_gd"; mkdir -p "$_gd"
  ( JW_READY_TERM=1 jwrun "$w" b 120 FAKE_SLEEP=30; if ! { grep -Eq "$id64" "$JWLOG" && [ "$(grep -c '^rm ' "$JWLOG")" = 1 ] && ! grep -Eq '^rm .*(named|in-elixir)' "$JWLOG"; }; then echo "$1: a timed-out run did not remove exactly its own id"; ok=1; fi
    if [ "$(jwleft)" != 0 ]; then echo "$1: a TERM (timeout) left a per-run directory behind: $(find "$JWTMP" -maxdepth 1 -name 'in-elixir-cid.*')"; ok=1; fi ) >"$_gd/1" 2>&1 &
  _p1=$!
  ( JW_CLEAN2=1 jwrun "$w" h 120 FAKE_SLEEP=30 FAKE_HOLD=1; if ! { grep -Eq "$id64" "$JWLOG" && [ "$(grep -c '^rm ' "$JWLOG")" = 1 ]; } || [ "$(jwleft)" != 0 ]; then echo "$1: a second TERM during the cleanup left the container (or its directory) behind: $(grep '^rm ' "$JWLOG" | tr '\n' '|')"; ok=1; fi ) >"$_gd/2" 2>&1 &
  _p2=$!
  # a second signal exits at once (still through the EXIT trap): the client ignores TERM, so the first one only starts the bounded wait
  # ORDER, not a clock: the client forwards-and-survives (FAKE_STUBBORN: it logs each signal and runs on until the TEST releases it, never on its own: no clock decides who ends first); the wrapper gets TERM, the client logs it, the wrapper gets a second TERM. A wrapper that exits at once
  # forwarded exactly ONE TERM (a second one is exit, not another forward) and is gone while the client is still running (no END): it ended BEFORE the client's own sleep, not after a bounded wait or a deferred handler (which forward again)
  ( JW_TERM2=1 JW_BOUND=$_jb jwrun "$w" m 30 FAKE_STUBBORN=1 FAKE_CAP=$((_jb * 20))
    if [ "$JWRC" != 143 ] || [ "$(cat "$W/jw.m/terms")" != 1 ] || [ "$(cat "$W/jw.m/ended")" != 0 ] || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: a second TERM did not end the wrapper at once (before the client's own end, forwarding once) with its container removed by id (rc $JWRC, $(cat "$W/jw.m/terms") TERMs forwarded, client ended first: $(cat "$W/jw.m/ended"))"; ok=1; fi ) >"$_gd/4" 2>&1 &
  _p4=$!
  wait "$_p1" "$_p2"
  for _g in 1 2; do if [ -s "$_gd/$_g" ]; then cat "$_gd/$_g"; ok=1; fi; done
  [ -z "$q" ] || [ $ok = 0 ] || { wait "$_p4"; return 1; }
  wait "$_p4"; if [ -s "$_gd/4" ]; then cat "$_gd/4"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" c 120 FAKE_SLEEP=0 IN_ELIXIR_NAME=named; if ! { [ "$JWRC" = 0 ] && grep -Eq "$id64" "$JWLOG" && [ "$(grep -c '^rm ' "$JWLOG")" = 1 ] && ! grep -Eq '^rm .*(named|in-elixir)' "$JWLOG"; }; then echo "$1: a normal exit did not remove exactly its id (rc $JWRC)"; ok=1; fi
  if [ "$(jwleft)" != 0 ]; then echo "$1: a normal exit left a per-run directory behind"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" d 120 FAKE_SLEEP=0 FAKE_RC=7; if ! { [ "$JWRC" = 7 ] && grep -Eq "$id64" "$JWLOG"; }; then echo "$1: a failing command must exit with its own rc (7) and remove its id (rc $JWRC)"; ok=1; fi
  if [ "$(jwleft)" != 0 ]; then echo "$1: a failing command left a per-run directory behind"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" e 120 FAKE_SLEEP=0 FAKE_FOREIGN="$JFOREIGN"; if [[ "$(grep '^rm ' "$JWLOG")" == *"$JFOREIGN"* ]]; then echo "$1: removed a foreign id a container wrote into a mounted path"; ok=1; fi
  jwrun "$w" f 120 FAKE_SLEEP=0 FAKE_CIDCONTENT=garbage; if grep -q '^rm ' "$JWLOG"; then echo "$1: removed something on a garbage cidfile"; ok=1; fi
  jwrun "$w" g 120 FAKE_SLEEP=0 FAKE_CIDCONTENT=two; if grep -q '^rm ' "$JWLOG"; then echo "$1: removed something on a two-line cidfile"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  # only the wrapper is killed (timeout --foreground): the client must get the signal at once (not when the container ends: bash defers a trap until its
  # foreground child exits), the wrapper must exit 143 (TERM) / 130 (INT) and the container be removed by id; stdin must reach the client
  # `timeout --foreground N wrapper` at expiry sends TERM to the wrapper ALONE and reports 124 (its own timed_out flag, whatever the child's status); with --preserve-status -s INT it sends INT and reports the child's own status.
  # Here that signal is sent by hand once the client is armed (READY) instead of on a 4 s clock, so the rc is the wrapper's own (143 / 130): exactly what `timeout` passes through under --preserve-status, and what it maps to 124 without it
  # (a wrapper that died BY the signal, or hung, would still be 124 under timeout: the by-hand rc is the sharper check). The client must have been signalled (not left to its own 40 s sleep: bash defers a trap until a foreground child exits)
  local t0 t1; t0="$(date +%s)"; JW_HAND=TERM jwrun "$w" h 120 FAKE_SLEEP=40; t1="$(date +%s)"
  if [ "$JWRC" != 143 ] || [ $((t1 - t0)) -ge 40 ] || ! grep -q '^SIGNAL TERM' "$JWLOG" || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: TERM to the wrapper alone did not reach the client promptly and remove its container and directories ($((t1 - t0)) s, rc $JWRC)"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  JW_HAND=INT JW_SHIM=1 jwrun "$w" i 120 FAKE_SLEEP=40; if [ "$JWRC" != 130 ] || ! grep -q '^SIGNAL TERM' "$JWLOG" || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: INT to the wrapper was not passed on to the client as TERM, or did not remove its container and directories, or the wrapper did not exit 130 (rc $JWRC)"; ok=1; fi
  # (INT is passed on as TERM: bash starts the real client with INT ignored; a backgrounded selftest job ignores INT itself, python resets it for the wrapper)
  # the wrapper's own exit code on TERM (the `timeout` rc hides it): run it with the signal sent by hand
  ( cd "$U" && env FAKE_SLEEP=8 PATH="$JB:$PATH" TMPDIR="$W/jw.h/tmp" FAKE_DOCKER_LOG="$W/jw.j.log" "$w" ${JW_ARGS:-true} >/dev/null 2>&1 & p=$!; jw_ready "$W/jw.j.log" "$p"; /bin/sleep 0.3; kill -TERM "$p"; rc=0; wait "$p" || rc=$?; echo "$rc" >"$W/jw.j.rc" ) 2>/dev/null
  if [ "$(cat "$W/jw.j.rc")" != 143 ]; then echo "$1: TERM must end the wrapper with 143 (got $(cat "$W/jw.j.rc"))"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" k 120 FAKE_SLEEP=0 FAKE_STDIN=1; if [ "$(cat "$JWLOG.stdin" 2>/dev/null)" != "piped-in" ]; then echo "$1: piped stdin did not reach the docker client"; ok=1; fi
  # a container that ignores TERM cannot hang the wrapper: bounded wait, then removal by id. ORDER, not a clock: TERM by hand to the wrapper once the client is armed (READY); the client
  # ignores it (FAKE_IGNORE) and would sleep 40 s; the wrapper forwards, waits its own bounded grace and exits 143 through the EXIT trap, which removes the container by id (the escalation).
  # It must exit with the client STILL RUNNING (a wrapper that waited the client out would find it gone); the 120 s watchdog is only a hang guard (rc 137), not a bound under test
  JW_HAND=TERM JW_ALIVE=1 jwrun "$w" l 120 FAKE_SLEEP=40 FAKE_IGNORE=1
  if [ "$JWRC" != 143 ] || [ "$(cat "$W/jw.l/alive" 2>/dev/null)" != 1 ] || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: a client that ignores TERM hung the wrapper (it waited the client out) or its container was not removed by id (rc $JWRC, client still running at the wrapper's exit: $(cat "$W/jw.l/alive" 2>/dev/null))"; ok=1; fi
  return $ok
}
_ew_main() { fresh; _ew_setup; local o; if o="$(jw_cases in-elixir "$U/gates/in-elixir.sh")"; then ok; else bad "$o"; fi; }
_ew_mut() { local name="$1"; shift; fresh; _ew_setup
  sed "$@" "$U/gates/${JW_T:-in-elixir.sh}" >"$U/gates/in-elixir-mut.sh"; chmod +x "$U/gates/in-elixir-mut.sh"
  if cmp -s "$U/gates/${JW_T:-in-elixir.sh}" "$U/gates/in-elixir-mut.sh"; then bad "in-elixir.sh mutation '$name' did not apply"
  elif jw_cases ${JW_T:-in-elixir} "$U/gates/in-elixir-mut.sh" quick >/dev/null; then bad "in-elixir.sh mutation '$name' stayed green"; else ok; fi; }
dispatch "wrapper removes only its own container by id" _ew_main
dispatch "wrapper mutation remove by name" _ew_mut "remove by name" 's/docker rm -f "\$id"/docker rm -f "in-elixir-$$"/'
dispatch "wrapper mutation cidfile under the mounted unit" _ew_mut "cidfile under the mounted unit" 's/--cidfile "\$cidd\/cid"/--cidfile "$unit\/cid"/'
dispatch "wrapper mutation no 64-hex validation" _ew_mut "no 64-hex validation" 's/\[\[ \$id =~ \^\[0-9a-f\]{64}\$ \]\]/true/'
dispatch "wrapper mutation no cleanup trap" _ew_mut "no cleanup trap" '/^trap cleanup_cid EXIT$/d'
dispatch "wrapper mutation container in the foreground" _ew_mut "container in the foreground" -e 's/^"\${cmd\[@\]}" <&0 &$/"${cmd[@]}"; :/' -e 's/^child=\$!$/child=$$/'
dispatch "wrapper mutation signal not forwarded" _ew_mut "signal not forwarded" 's/if kill -"\$1" "\$child" 2>\/dev\/null; then :; fi/:/'
dispatch "wrapper mutation no TERM forward trap" _ew_mut "no TERM trap" "/^trap 'fwd TERM 143' TERM\$/d"
dispatch "wrapper mutation second signal not immediate" _ew_mut "second signal not immediate" '/^  trap .exit "\$2". TERM INT/d'
dispatch "wrapper mutation INT forwarded as INT" _ew_mut "INT forwarded as INT" "s/^trap 'fwd TERM 130' INT\$/trap 'fwd INT 130' INT/"
dispatch "wrapper mutation TMPDIR guard not canonical" _ew_mut "TMPDIR guard not canonical" 's/pwd -P/pwd/g'
_ewa_main() { fresh; _ew_setup; local o; if o="$(JW_ARGS=--lockfile=/src/mix.lock jw_cases audit "$U/gates/audit.sh")"; then ok; else bad "$o"; fi; }
_ewa_mut() { JW_T=audit.sh JW_ARGS=--lockfile=/src/mix.lock _ew_mut "$@"; }
dispatch "wrapper-audit audit.sh removes only its own container by id" _ewa_main
dispatch "wrapper-audit audit.sh mutation remove by name" _ewa_mut "audit: remove by name" 's/docker rm -f "\$id"/docker rm -f "audit-$$"/'
dispatch "wrapper-audit audit.sh mutation no 64-hex validation" _ewa_mut "audit: no 64-hex validation" 's/\[\[ \$id =~ \^\[0-9a-f\]{64}\$ \]\]/true/'
dispatch "wrapper-audit audit.sh mutation no cleanup trap" _ewa_mut "audit: no cleanup trap" "/^trap cleanup_cid EXIT\$/d"
dispatch "wrapper-audit audit.sh mutation signal not forwarded" _ewa_mut "audit: signal not forwarded" 's/if kill -"\$1" "\$child" 2>\/dev\/null; then :; fi/:/'
au_arg_cases() { # <wrapper>: every bad argument list is refused with rc 2 before any container starts; a valid one is not
  local w="$1" ok=0 t="$W/au" rc
  au_one() { # <label> <args...>
    local label="$1"; shift; rm -rf "$t"; mkdir -p "$t/tmp"; : >"$t/log"
    ( cd "$U" && env PATH="$JB:$PATH" TMPDIR="$t/tmp" FAKE_DOCKER_LOG="$t/log" FAKE_SLEEP=0 timeout 120 "$w" "$@" </dev/null >/dev/null 2>&1 ); rc=$?
    if [ "$rc" != 2 ] || grep -q '^run ' "$t/log"; then echo "audit: $label was not refused with rc 2 before any container (rc $rc)"; ok=1; fi
  }
  au_one "no argument"
  au_one "an empty argument" ""
  au_one "an option-shaped argument" -x
  au_one "a lockfile outside /src" --lockfile=/etc/passwd
  au_one "a lockfile with .." --lockfile=/src/../etc/passwd
  au_one "a valid lockfile followed by an option" --lockfile=/src/mix.lock --evil
  rm -rf "$t"; mkdir -p "$t/tmp"; : >"$t/log"
  ( cd "$U" && env PATH="$JB:$PATH" TMPDIR="$t/tmp" FAKE_DOCKER_LOG="$t/log" FAKE_SLEEP=0 timeout 120 "$w" --lockfile=/src/mix.lock </dev/null >/dev/null 2>&1 ); rc=$?
  if [ "$rc" != 0 ] || ! grep -q '^run ' "$t/log"; then echo "audit: a valid --lockfile argument was refused (rc $rc)"; ok=1; fi
  return $ok
}
_jwa_args() { fresh; _ew_setup; local o; if o="$(au_arg_cases "$U/gates/audit.sh")"; then ok; else bad "$o"; fi; }
_jwa_argmut() { local name="$1"; shift; fresh; _ew_setup
  sed "$@" "$U/gates/audit.sh" >"$U/gates/audit-mut.sh"; chmod +x "$U/gates/audit-mut.sh"
  if cmp -s "$U/gates/audit.sh" "$U/gates/audit-mut.sh"; then bad "audit.sh mutation '$name' did not apply"
  elif au_arg_cases "$U/gates/audit-mut.sh" >/dev/null; then bad "audit.sh mutation '$name' stayed green"; else ok; fi; }
dispatch "wrapper-audit audit.sh argument validation" _jwa_args
dispatch "wrapper-audit audit.sh mutation no argument count check" _jwa_argmut "audit: no argument count check" '/^\[ "\$#" -ge 1 \]/d'
dispatch "wrapper-audit audit.sh mutation no per-argument validation" _jwa_argmut "audit: no per-argument validation" '/^for a in "\$@"; do$/,/^done$/d'
dispatch "wrapper-audit audit.sh mutation TMPDIR guard not canonical" _ewa_mut "audit: TMPDIR guard not canonical" 's/pwd -P/pwd/g'
mut offline "in-elixir.sh docker run without --cidfile" "docker run. without --cidfile" gates/in-elixir.sh '--cidfile "$cidd/cid" ${IN_ELIXIR_NAME' '${IN_ELIXIR_NAME'
mut offline "in-elixir.sh cidfile under the mounted unit" "under a mounted directory" gates/in-elixir.sh '--cidfile "$cidd/cid"' '--cidfile "$unit/cid"'
mut offline "in-elixir.sh removes a container by name" "removes a docker object other than the id" gates/in-elixir.sh 'docker rm -f "$id" >/dev/null' 'docker rm -f "in-elixir-$$" >/dev/null'
mut offline "in-elixir.sh prunes" "removes a docker object other than the id" gates/in-elixir.sh 'rm -rf "$cidd" 2>/dev/null ||' 'docker system prune -f; rm -rf "$cidd" 2>/dev/null ||'
mut offline "in-elixir.sh docker rm without validation" "without the one-line 64-hex validation" gates/in-elixir.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true'
mut offline "in-elixir.sh lost the cleanup trap" "does not remove its container on every exit" gates/in-elixir.sh 'trap cleanup_cid EXIT' 'trap : EXIT'
mut offline "in-elixir.sh lost the signal forward" "does not remove its container on every exit" gates/in-elixir.sh "trap 'fwd TERM 143' TERM" ":"
mut offline "audit.sh docker run without --cidfile" "docker run. without --cidfile" gates/audit.sh '--cidfile "$cidd/cid" --cpus 1' '--cpus 1'
mut offline "audit.sh cidfile under the mounted unit" "under a mounted directory" gates/audit.sh '--cidfile "$cidd/cid"' '--cidfile "$unit/cid"'
mut offline "audit.sh removes a container by name" "removes a docker object other than the id" gates/audit.sh 'docker rm -f "$id" >/dev/null' 'docker rm -f "audit-$$" >/dev/null'
mut offline "audit.sh prunes" "removes a docker object other than the id" gates/audit.sh 'rm -rf "$cidd" 2>/dev/null ||' 'docker system prune -f; rm -rf "$cidd" 2>/dev/null ||'
mut offline "audit.sh docker rm without validation" "without the one-line 64-hex validation" gates/audit.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true'
mut offline "audit.sh lost the cleanup trap" "does not remove its scanner container on every exit" gates/audit.sh 'trap cleanup_cid EXIT' 'trap : EXIT'
mut offline "audit.sh lost the inner timeout" "does not remove its scanner container on every exit" gates/audit.sh 'cmd=(timeout "${AUDIT_TIMEOUT:-120}" docker run' 'cmd=(docker run'
mut offline "audit.sh mounts the unit writable" "does not remove its scanner container on every exit" gates/audit.sh '-v "$unit:/src:ro"' '-v "$unit:/src"'
mut offline "audit.sh lost the signal forward" "does not remove its scanner container on every exit" gates/audit.sh "trap 'fwd TERM 143' TERM" ':'
mut offline "a docker run in the audit recipe" "a .docker run. in a make recipe" unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' 'docker run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: docker container run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'docker container run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: a line continuation between docker and run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'docker \\\n\t  run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: podman run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'podman run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: a $(DOCKER) variable-held binary' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'$(DOCKER) run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: docker compose run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'docker compose run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: docker-compose run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'docker-compose run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: docker create (the start comes after)' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'docker create --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: nerdctl run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'nerdctl run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'audit recipe: nerdctl container run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/mix.lock' $'nerdctl container run --rm x scan source --lockfile=/src/mix.lock'
mut offline 'in-elixir.sh: docker container run without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\ndocker container run --rm x true'
mut offline 'in-elixir.sh: a line continuation between docker and run without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\ndocker \\\n  run --rm x true'
mut offline 'in-elixir.sh: podman run without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\npodman run --rm x true'
mut offline 'in-elixir.sh: a "$DOCKER" variable-held binary without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\n"$DOCKER" run --rm x true'
mut offline 'in-elixir.sh: docker compose run without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\ndocker compose run --rm x true'
mut offline 'in-elixir.sh: docker-compose run without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\ndocker-compose run --rm x true'
mut offline 'in-elixir.sh: docker create (the start comes after) without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\ndocker create --rm x true'
mut offline 'in-elixir.sh: nerdctl run without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\nnerdctl run --rm x true'
mut offline 'in-elixir.sh: nerdctl container run without --cidfile' 'docker run. without --cidfile' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\nnerdctl container run --rm x true'
mut offline 'in-elixir.sh: a compose run says it can never comply' 'can never comply' gates/in-elixir.sh 'set -euo pipefail' $'set -euo pipefail\ndocker compose run --rm x true'
# the module's gate copy is the check itself
_copy() { if cmp -s "$CHECK" "$TPL/gates/unit-check.sh"; then ok; else bad "gates/unit-check.sh is not byte-identical to scripts/service-elixir-check.sh"; fi; }
[ "$MANI" = 1 ] && [ -z "${SELFTEST_CHECK:-}" ] && dispatch "copy gates/unit-check.sh is the check" _copy
# ownership: the parts' table must be the union of the rules the cases run, one owner each. SELFTEST_OWNERSHIP_ONLY runs the check alone on a
# mutated copy of this file; every mutation must APPLY (the copy differs) and turn the verdict RED with its own message, the control stays green.
_ownership() {
  own_case() { local name="$1" want="$2" sedx="$3" d="$W/own.$RANDOM" o rc; mkdir -p "$d"; cp "$HERE/service-elixir-selftest-core.sh" "$d/"
    if [ -n "$sedx" ]; then sed -e "$sedx" "$HERE/service-elixir-selftest-core.sh" >"$d/service-elixir-selftest-core.sh"; cmp -s "$HERE/service-elixir-selftest-core.sh" "$d/service-elixir-selftest-core.sh" && { bad "ownership $name: the mutation did not apply"; return; }; fi
    o="$(SELFTEST_OWNERSHIP_ONLY=1 bash "$d/service-elixir-selftest-core.sh" 2>&1)"; rc=$?
    if [ -z "$want" ]; then if [ "$rc" -eq 0 ] && grep -qx "ownership: ok" <<<"$o"; then ok; else bad "ownership control is not green: $o"; fi
    elif [ "$rc" -ne 0 ] && grep -q "^FAIL ownership: .*$want" <<<"$o"; then ok; else bad "ownership $name stayed green or lost its message ($want): $o"; fi; }
  own_case "control" "" ""
  own_case "a rule dropped from the table" "owned by no part: .*zones" '/^#own zones a$/d'
  own_case "a rule owned by two parts" "owned twice: .*zones" $'s/^#own zones a$/#own zones a\\\n#own zones b/'
  own_case "a row for a rule no case runs" "owned but run by no case: .*no-such-rule" $'s/^#own zones a$/#own zones a\\\n#own no-such-rule a/'
  own_case "a rule of part a dropped from the table" "owned by no part: .*ascii" '/^#own ascii a$/d'
  own_case "a rule of part b dropped from the table" "owned by no part: .*secrets" '/^#own secrets b$/d'
}
dispatch "ownership the parts' table and the rules the cases run agree, one owner each" _ownership
# selftest-of-the-selftest: a case launched after the last collection (never read, never counted) and a job whose result never arrives must both turn the run RED,
# naming the case. The nested runs plant exactly that (SELFTEST_PLANT, read nowhere else) and run one cheap case.
_planted_late() { ok; }
_collect_meta() { local o me; me="$HERE/$(basename "${BASH_SOURCE[0]}")"
  o="$(SELFTEST_PLANT=late SELFTEST_ONLY='^(planted late case|usage an unknown flag is exit 2)$' SELFTEST_JOBS=1 SELFTEST_COUNT_ONLY='' bash "$me" 2>&1)"
  grep -q "FAIL harness: cases launched after the last collection are never counted: 'planted late case'" <<<"$o" || { bad "a case launched after the last collection did not turn the run red: $(tail -c 300 <<<"$o")"; return; }
  o="$(SELFTEST_PLANT=drop SELFTEST_ONLY='^(usage an unknown flag is exit 2)$' SELFTEST_JOBS=1 SELFTEST_COUNT_ONLY='' bash "$me" 2>&1)"
  grep -q "FAIL harness: the job for 'usage an unknown flag is exit 2' ended without a result" <<<"$o" || { bad "a result that never arrives did not turn the run red: $(tail -c 300 <<<"$o")"; return; }
  ok; }
dispatch "harness collection: a case launched after the last collection and a result that never arrives are both red" _collect_meta
flush_jobs
if [ "${SELFTEST_PLANT:-}" = late ]; then dispatch "planted late case" _planted_late; fi
if [ -n "$CNT" ]; then echo "would run: $((JN + 1)) ok"; exit 0; fi

# the temp root stays small: no case may copy a cache or a build output (the largest job's scratch, measured before it was removed, and the fixture)
read -r fixkb _ < <(du -sk "$FIX"); [ "$fixkb" -gt "$MAXKB" ] && MAXKB=$fixkb
[ "$MAXKB" -lt 51200 ] && ok || bad "selftest scratch is ${MAXKB} KB (limit 51200): a case copied a cache or build output"
# the count the hook announces is the count the run made: every dispatch is exactly one ok
if [ -z "${SELFTEST_ONLY:-}" ] && [ "$((pass + failed))" -ne "$((JN + 1))" ]; then failed=$((failed + 1)); echo "FAIL harness: $((pass + failed - 1)) cases counted, $((JN + 1)) dispatched (the count-only hook would lie)"; fi
if [ -s "$HARNESS_CNF" ]; then failed=$((failed + 1)); echo "FAIL harness: a helper is not defined (exit 127, command not found); a case that depends on it never ran:"; sed 's/^/  /' "$HARNESS_CNF"; fi
# every case launched must have been collected: the queue is drained to its end (a case launched after the last flush_jobs is named, never counted)
_late=""; for ((_q = QP; _q < ${#QK[@]}; _q++)); do [ "${QK[_q]}" != J ] || _late="$_late '${JDESC[${QV[_q]}]}'"; done
if [ -n "$_late" ]; then failed=$((failed + 1)); echo "FAIL harness: cases launched after the last collection are never counted:$_late"; fi
echo "service-elixir-selftest: $pass ok, $failed failed"
[ "$failed" -eq 0 ]
