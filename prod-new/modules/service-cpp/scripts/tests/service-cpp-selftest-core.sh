#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2030,SC2031
# service-cpp-selftest-core.sh (run as service-cpp-{a,b}-selftest.sh): drives service-cpp-check.sh against the real template (green control) and
# against one mutation per rule. Every case asserts that the mutation APPLIED (a vacuous edit is a failure)
# and that the check goes RED with that rule's name AND the failure message. Hermetic, seconds.
#   SELFTEST_CHECK=PATH      run another copy of the check (the neuter script uses it)
#   SELFTEST_ONLY=REGEX      run only the cases whose call text (rule and label) matches; fails when it matches none
#   SELFTEST_PART=a|b        run the cases of the rules the ownership table below gives that part (set by the wrappers; SELFTEST_ONLY wins)
#   SELFTEST_JOBS=N          pool width (default nproc, at most 4; 1 = serial)
#   The pool's control lock is a noclobber file create, not `mkdir`: the CI image's mkdir (uutils coreutils 0.10.0) is not atomic under parallel callers.
#   SELFTEST_ANNOUNCE_ONLY=1 print the `manifest cases:` line and stop
#   SELFTEST_COUNT_ONLY=1    print `would run: N ok` (the number of cases the full run counts as ok: every dispatch below is exactly one, plus the scratch-size case) and stop; counted by the SAME dispatch calls
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detach
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
CHECK="${SELFTEST_CHECK:-$MOD/scripts/service-cpp-check.sh}"
if [ -f "$MOD/module.json" ]; then MANI=1; echo "manifest cases: run"; else MANI=0; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0
CNT=${SELFTEST_COUNT_ONLY:-}
TPL="$MOD/template"; [ -d "$TPL" ] || TPL="$MOD"
# ---- PARTS. The repo runs this engine as service-cpp-{a,b}-selftest.sh (the whole took ~86 s of CI median, over the 60 s a suite may take);
# each wrapper sets SELFTEST_PART and runs this file. A part runs the rules the table below gives it: every rule (the first word of a
# case's call text) owned by EXACTLY ONE part. A rule the source runs (a `mut`/`mutfn` first word or a `dispatch "<rule> ..."`) that no row
# owns, a row whose rule no case uses, and a rule owned twice are each a FAIL in EVERY part, so a rule cannot fall out of the union unnoticed.
# SELFTEST_ONLY (set, a regex over the call text) wins over SELFTEST_PART; neither set = every case (the module's single suite).
# `control` runs in every part and is owned by none. SELFTEST_OWNERSHIP_ONLY=1 prints the ownership verdict and stops (the suite runs it on mutated copies of this file).
#own arch-test b
#own ascii b
#own build-outputs b
#own closed-world b
#own copy b
#own crash b
#own dockerfile a
#own endpoints a
#own env-one-place b
#own exhaustive-kind b
#own files b
#own gate-copy b
#own gitignore b
#own green a
#own hardening a
#own harness b
#own http-limits b
#own image-digest b
#own isolation a
#own manifest b
#own noexec b
#own observability a
#own only b
#own ownership b
#own presets b
#own production-yaml b
#own readable b
#own recovery-rules a
#own rules b
#own sanitizers b
#own secrets b
#own service-name b
#own sources-listed b
#own standard b
#own suppressions b
#own targets a
#own test-sources a
#own tests-judged b
#own toolchain b
#own usage b
#own warnings a
#own workflow-paths b
#own wrapper b
#own zero-deps a
#own zones b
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
  if sj_out="$(sj_ownership "$HERE/service-cpp-selftest-core.sh")"; then echo "ownership: ok"; exit 0; else echo "FAIL ownership: $sj_out"; exit 1; fi
fi
if [ -z "${SELFTEST_ONLY:-}" ] && [ -n "${SELFTEST_PART:-}" ]; then
  case "$SELFTEST_PART" in a|b) :;; *) echo "service-cpp-selftest: SELFTEST_PART must be a or b" >&2; exit 2;; esac
  sj_rules="$(grep -E "^#own [a-z0-9-]+ $SELFTEST_PART\$" "$HERE/service-cpp-selftest-core.sh" | awk '{print $2}' | paste -sd'|' -)"
  [ -n "$sj_rules" ] || { echo "service-cpp-selftest: part $SELFTEST_PART owns no rule" >&2; exit 2; }
  SELFTEST_ONLY="^(control|$sj_rules)( |\$)"
fi
# Cases are hermetic and tiny: never run on the host (a runaway must die with a container).
if [ -z "$CNT" ] && [ ! -e /.dockerenv ] && [ -z "${SELFTEST_ALLOW_HOST:-}" ] && [ "${GITHUB_ACTIONS:-}" != true ]; then echo "service-cpp-selftest: run it inside ps-ci:26.04 with -e TMPDIR=/tmp (SELFTEST_ALLOW_HOST=1 overrides; a hosted GitHub runner is a throwaway VM and is let through)" >&2; exit 2; fi
W="$(mktemp -d "${TMPDIR:-/tmp}/service-cpp-selftest.XXXXXX")"
pass=0; failed=0
cleanup() {
  local p
  for p in "${JP[@]:-}"; do [ -z "$p" ] || kill "$p" 2>/dev/null; done   # a run cut short leaves no job behind
  case $W in */service-cpp-selftest.*) rm -rf -- "$W" ;; esac
}
trap cleanup EXIT
# ONE pristine fixture, without any cache or build output; every case copies this, never the live template.
FIX="$W/fixture"; mkdir "$FIX"; ( cd "$TPL" && tar -c --exclude=build --exclude=.cache --exclude=.git . ) | ( cd "$FIX" && tar -x )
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
    import re; t = line.lstrip(); return not (t.startswith("//") or (t.startswith("#") and not re.match(r"#\s*(include|pragma|if|ifdef|ifndef|endif|define|else|elif)\b", t)))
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
_runctl() { fresh; local out; out="$(runcheck)"; [ "$out" = "service-cpp-check: ok" ] || { printf '%s\n' "$out"; return 1; }; }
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
  out="$(runcheck)"; if [ "$out" = "service-cpp-check: ok" ]; then ok; else bad "honest variant '$name' went red: $(head -c 300 <<<"$out")"; fi; }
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
            import re; t = line.lstrip(); live = live or not (t.startswith("//") or (t.startswith("#") and not re.match(r"#\s*(include|pragma|if|ifdef|ifndef|endif|define|else|elif)\b", t)))
        assert live, "anchor only in comments: %r" % old[:60]
        return S(str.replace(self, old, new, count))
p = sys.argv[1]; s = S(open(p, encoding="utf-8").read()); o = str(s)
exec(sys.argv[2])
assert str(s) != o, "the python edit changed nothing"
open(p, "w", encoding="utf-8").write(s)' "$U/$1" "$2"; }
# ---- mutations (each is a function that edits $U and returns 0 when it applied) -------------------------------------------
m_rm_file() { [ -f "$U/$1" ] && rm "${U:?}/$1"; }
m_rm_tests_tidy() { m_rm_file tests/.clang-tidy; }
m_h_trivial() { py cmake/hardening.txt 's = s.replace("-ftrivial-auto-var-init=zero\n", "", 1)'; }
m_h_arm_atomics() { printf -- '-mbranch-protection=standard\n-mno-outline-atomics\n' >"$U/cmake/hardening-aarch64.txt"; }
m_h_bti() { py gates/hardening-check.py 's = s.replace("if \"BTI\" not in notes or \"PAC\" not in notes:", "if \"PAC\" not in notes:", 1)'; }
m_h_asserts() { py gates/hardening-check.py 's = s.replace("\"-D_GLIBCXX_ASSERTIONS\", ", "", 1)'; }
m_h_trivial_check() { py gates/hardening-check.py 's = s.replace("\n                     \"-ftrivial-auto-var-init=zero\"):", "):", 1)'; }
m_df_noread() { py Dockerfile 's = s.replace("RUN python3 gates/hardening-check.py build/release/service build/release\n", "", 1)'; }
m_df_nocopy() { py Dockerfile 's = s.replace("COPY gates/hardening-check.py ./gates/hardening-check.py\n", "", 1)'; }
m_t_image() { py Makefile 's = s.replace("fuzz sbom image", "fuzz sbom", 1)'; }
m_t_tidytests() { py Makefile 's = s.replace("tidy tidy-tests asan", "tidy asan", 1)'; }
m_t_tt_fuzz() { py unit.mk 's = s.replace("-p build/fuzz", "-p build/dev", 1)'; }
m_i_ro_unit() { py gates/in-toolchain.sh 's = s.replace("mounts=(-v \"$unit:/work:ro\" -v \"$unit/build:/work/build\")", "mounts=(-v \"$unit:/work\" -v \"$unit/build:/work/build\")", 1)'; }
m_i_fix_dirs() { py gates/in-toolchain.sh 's = s.replace("for d in src tests fuzz; do", "for d in src tests fuzz gates; do", 1)'; }
m_i_orphan() { py gates/in-toolchain.sh 's = s.replace("exec \"${cmd[@]}\"", "exec timeout 600 \"${cmd[@]}\"\n# docker run --rm\ntimeout 5 docker run --rm x", 1)'; }
m_i_rm() { py gates/in-toolchain.sh 's = s.replace("exec \"${cmd[@]}\"", "docker rm -f \"${IN_TOOLCHAIN_NAME:-x}\"\nexec \"${cmd[@]}\"", 1)'; }
m_i_cid() { py gates/in-toolchain.sh 's = s.replace("--cap-drop ALL --security-opt", "--cidfile /tmp/cid --cap-drop ALL --security-opt", 1)'; }
m_i_fix_test() { py unit.mk 's = s.replace("\t$(CLANG) bash gates/run-tests.sh build/dev/service_tests\n", "\t$(UNIT_DIR)gates/in-toolchain.sh --fix clang bash gates/run-tests.sh build/dev/service_tests\n", 1)'; }
m_i_fix_fmt() { py unit.mk 's = s.replace("$(UNIT_DIR)gates/in-toolchain.sh --fix clang sh -c", "$(CLANG) sh -c", 1)'; }
m_i_image_net() { py unit.mk 's = s.replace("docker build --network none ", "docker build ", 1)'; }
m_p_enomem() { py src/shell/server.cpp 's = s.replace(" || err == ENOMEM", "", 1)'; }
m_p_backoff() { py src/shell/server.cpp 's = s.replace("std::this_thread::sleep_for(std::chrono::milliseconds(100));", "(void)0;", 1)'; }
m_p_readyz() { py src/shell/server.cpp 's = s.replace("std::string_view(\"GET /readyz\")", "std::string_view(\"GET /readyx\")", 1)'; }
m_p_probeworkers() { py src/shell/server.cpp 's = s.replace("probe_workers", "probe_workerz")'; }
m_o_acceptmetric() { py src/shell/metrics.cpp 's = s.replace("# TYPE svc_accept_errors_total counter", "# TYPE svc_accept_errors_total gauge", 1)'; }
m_o_acceptyaml() { py observability/emitted-metrics.yaml 's = s.replace("- name: svc_accept_errors_total", "- name: svc_accept_errors", 1)'; }
m_ln_build() { ln -s .. "$U/build"; }
m_ln_cache() { ln -s .. "$U/.cache"; }
m_ln_git() { ln -s .. "$U/.git"; }
m_file_build() { printf 'x\n' >"$U/build"; }
m_p_cap_check() { py src/shell/server.cpp 's = s.replace("while (held < kTriageHardCap) {", "while (true) {", 1)'; }
m_p_two_step() { py src/shell/server.cpp 's = s.replace("if (in_triage_.compare_exchange_weak(held, held + 1)) {", "if ((in_triage_.store(held + 1), true)) {", 1)'; }
m_p_peak_store() { py src/shell/server.cpp 's = s.replace("!triage_peak_.compare_exchange_weak(peak, held)", "!(triage_peak_.store(held), true)", 1)'; }
m_p_seam_in_main() { py src/shell/main.cpp 's = s.replace("  options.on_accept_error =", "  options.accept_fn = nullptr;\n  options.on_accept_error =", 1)'; }
m_p_seam_arrow() { py src/shell/main.cpp 's = s.replace("  options.on_accept_error =", "  auto* via_pointer = &options;\n  via_pointer->on_probe_begin = nullptr;\n  options.on_accept_error =", 1)'; }
m_p_seam_designated() { py src/shell/main.cpp 's = s.replace("  options.on_accept_error =", "  const shell::ServerOptions seeded{.accept_fn = nullptr};\n  (void)seeded;\n  options.on_accept_error =", 1)'; }
m_p_seam_comment() { py src/shell/main.cpp 's = s.replace("  options.on_accept_error =", "  // options.accept_fn = ... is for tests only; so is options.on_probe_begin = ...\n  options.on_accept_error =", 1)'; }
m_o_triage_type() { py src/shell/metrics.cpp 's = s.replace("# TYPE svc_triage_pending gauge", "# TYPE svc_triage_pending counter", 1)'; }
m_p_cap_dec() { py src/shell/server.cpp 's = s.replace("        in_triage_.fetch_sub(1);\n        enqueue_probe(pn.fd);", "        enqueue_probe(pn.fd);", 1)'; }
m_p_cap_dec_stop() { py src/shell/server.cpp 's = s.replace("      in_triage_.fetch_sub(1);\n      enqueue_ordinary(pn.fd);", "      enqueue_ordinary(pn.fd);", 1)'; }
m_p_short_read() { py src/shell/server.cpp 's = s.replace("  if (got != n) {", "  if (false) {", 1)'; }
m_p_closing() { py src/shell/server.cpp 's = s.replace("closing = stopping_.load();", "closing = false;", 1)'; }
m_h_noplt_other() { py cmake/warnings.txt 's = s.replace("-Werror\n", "-fno-plt\n-Werror\n", 1)'; }
m_h_noplt_cmake() { py CMakeLists.txt 's = s.replace("set(common_compile ${WARNINGS} ${WARNINGS_EXTRA})", "set(common_compile ${WARNINGS} ${WARNINGS_EXTRA} -fno-plt)", 1)'; }
m_h_noplt_preset() { py CMakePresets.json 's = s.replace("\"CMAKE_CXX_FLAGS_RELEASE\": \"-O2 -DNDEBUG\"", "\"CMAKE_CXX_FLAGS_RELEASE\": \"-O2 -DNDEBUG -fno-plt\"", 1)'; }
m_h_noplt_comment() { py cmake/warnings.txt 's = s.replace("-Werror\n", "# -fno-plt is refused, here only text\n-Werror\n", 1)'; }
m_h_noplt() { py cmake/hardening.txt 's = s.replace("-fPIE\n", "-fPIE\n-fno-plt\n", 1)'; }
m_p_triage_sleep() { py src/shell/server.cpp 's = s.replace("    poll(fds.data(), fds.size(), timeout_ms);", "    poll(fds.data(), fds.size(), timeout_ms);\n    std::this_thread::sleep_for(std::chrono::milliseconds(5));", 1)'; }
m_p_probe_wait() { py src/shell/server.cpp 's = s.replace("  const ParseResult parsed = parse_request(std::string_view(buf.data(), len));", "  wait_fd(fd, POLLIN, Clock::now() + options_.probe_deadline);\n  const ParseResult parsed = parse_request(std::string_view(buf.data(), len));", 1)'; }
m_p_probe_query() { py src/shell/server.cpp 's = s.replace(" || !complete->request.query.empty()", "", 1)'; }
m_p_probe_prefix() { py src/shell/server.cpp 's = s.replace("      if (seen.find(\"\\r\\n\\r\\n\") != std::string_view::npos) {", "      if (true) {", 1)'; }
m_p_probe_deadline() { py src/shell/server.hpp 's = s.replace("probe_deadline{250}", "probe_deadline{1000}", 1)'; }
m_e_probe_var() { py src/shell/config.cpp 's = s.replace("\"SVC_PROBE_PORT\"", "\"SVC_PROBE_PRT\"")'; }
m_i_realdir() { py gates/in-toolchain.sh 's = s.replace("real_dir build\n", "", 1)'; }
m_i_envfix() { py gates/in-toolchain.sh 's = s.replace("[ -z \"${IN_TOOLCHAIN_FIX+x}\" ] || ", "", 1)'; }
m_rm_sbom() { m_rm_file gates/sbom.py; }
m_rm_clean_fixture() { m_rm_file tests/archfixtures/clean/bad.cpp; }
m_img_junk() { printf 'not a pin\n' >>"$U/image.lock"; }
m_symlink() { ln -s README.md "$U/link.md"; }
m_binary() { printf '\377\376x' >"$U/src/core/bad.cpp"; }
m_nonascii() { printf 'caf\303\251\n' >>"$U/README.md"; }
m_secret() { printf '%s%s\n' '-----BEGIN RSA PRIVA' 'TE KEY-----' >>"$U/README.md"; }
m_extra_file() { printf 'x\n' >"$U/extra.txt"; }
m_md_in_core() { printf 'x\n' >"$U/src/core/notes.md"; }
m_gitadd() { ( cd "$U" && git init -q . && mkdir -p build && printf x >build/x && git add -f build/x src CMakeLists.txt ) >/dev/null 2>&1; }
m_gitclean() { ( cd "$U" && git init -q . && git add src CMakeLists.txt cmake ) >/dev/null 2>&1; }
m_build_untracked() { mkdir -p "$U/build/dev" && printf 'x' >"$U/build/dev/service" && printf '{}' >"$U/build/dev/compile_commands.json"; }
m_stray_cpp() { printf 'int stray = 1;\n' >"$U/src/shell/stray.cpp"; }
m_src_ghost() { printf 'core src/core/ghost.cpp\n' >>"$U/cmake/sources.txt"; }
m_src_dup() { printf 'core src/core/event.cpp\n' >>"$U/cmake/sources.txt"; }
m_src_comment() { printf '# a note\n' >>"$U/cmake/sources.txt"; }
m_src_junk() { printf 'core\n' >>"$U/cmake/sources.txt"; }
m_tsv_row() { printf 'zlib\t1.3.1\thttps://example.invalid/zlib.tar.gz\t%064d\n' 0 >>"$U/security/third-party.tsv"; }
m_tsv_header() { printf '# empty\n' >"$U/security/third-party.tsv"; }
m_gitmodules() { printf '[submodule "x"]\n' >"$U/.gitmodules"; }
m_cmake_comment() { printf '# FetchContent and find_package(OpenSSL) are refused; here they are only text\n' >>"$U/CMakeLists.txt"; }
m_inc_curl() { py src/shell/trace.cpp 's = s.replace("#include <algorithm>\n", "#include <algorithm>\n#include <curl/curl.h>\n", 1)'; }
m_inc_own() { py src/shell/trace.cpp 's = s.replace("#include <algorithm>\n", "#include <algorithm>\n#include \"nope.hpp\"\n", 1)'; }
m_inc_string() { py src/shell/trace.cpp 's = s.replace("#include <algorithm>\n", "#include <algorithm>\n// #include <curl/curl.h> is refused\n", 1)'; }
m_img_tag() { py image.lock 's = s.replace("CLANG_IMAGE=silkeh/clang:21@sha256:cd9e833405086e545d1029fa6dc421ccba3d9a0448fc7435f5fe854b1efe3cb1", "CLANG_IMAGE=silkeh/clang:21", 1)'; }
m_img_latest() { py image.lock 's = s.replace("GCC_IMAGE=gcc:15@", "GCC_IMAGE=gcc:latest@", 1)'; }
m_img_key() { printf 'EXTRA_IMAGE=x@sha256:%064d\n' 0 >>"$U/image.lock"; }
m_df_from() { py Dockerfile 's = s.replace("FROM ${CLANG_IMAGE} AS build", "FROM debian:13 AS build", 1)'; }
m_cmake_min() { py CMakeLists.txt 's = s.replace("cmake_minimum_required(VERSION 3.28)", "cmake_minimum_required(VERSION 3.40)", 1)'; }
m_tc_nocmake() { py gates/toolchain-check.sh 's = s.replace("CMAKE_VERSION", "CMAKE_VERSIO")'; }
m_json() { py CMakePresets.json "$1"; }
m_pre_ninja() { py CMakePresets.json 's = s.replace("\"name\": \"tsan\",\n      \"displayName\": \"ThreadSanitizer\",\n      \"generator\": \"Unix Makefiles\"", "\"name\": \"tsan\",\n      \"displayName\": \"ThreadSanitizer\",\n      \"generator\": \"Ninja\"", 1)'; }
m_pre_bindir() { py CMakePresets.json 's = s.replace("\"name\": \"fuzz\",\n      \"displayName\": \"libFuzzer targets with ASan + UBSan (Clang)\",\n      \"generator\": \"Unix Makefiles\",\n      \"binaryDir\": \"${sourceDir}/build/${presetName}\"", "\"name\": \"fuzz\",\n      \"displayName\": \"libFuzzer targets with ASan + UBSan (Clang)\",\n      \"generator\": \"Unix Makefiles\",\n      \"binaryDir\": \"${sourceDir}/out\"", 1)'; }
m_pre_compiler() { py CMakePresets.json 's = s.replace("\"CMAKE_BUILD_TYPE\": \"RelWithDebInfo\", \"CMAKE_CXX_FLAGS_RELWITHDEBINFO\": \"-O1 -g\" }", "\"CMAKE_BUILD_TYPE\": \"RelWithDebInfo\", \"CMAKE_CXX_FLAGS_RELWITHDEBINFO\": \"-O1 -g\", \"CMAKE_CXX_COMPILER\": \"g++\" }", 1)'; }
m_pre_nobuild() { py CMakePresets.json 's = s.replace("    { \"name\": \"tsan\", \"configurePreset\": \"tsan\" },\n", "", 1)'; }
m_pre_nopreset() { py CMakePresets.json 's = s.replace("\"name\": \"asan-ubsan\",\n      \"displayName\"", "\"name\": \"asan-ubsan-x\",\n      \"displayName\"", 1)'; }
m_w_werror_mid() { py cmake/warnings.txt 's = s.replace("-Werror\n", "-Werror\n-Wfloat-equal\n", 1)'; }
m_w_no() { py cmake/warnings.txt 's = s.replace("-Werror\n", "-Wno-unused\n-Werror\n", 1)'; }
m_w_junk() { py cmake/warnings.txt 's = s.replace("-Wall\n", "-Wall -Wextra\n", 1)'; }
m_w_gcc_list() { py cmake/warnings-gcc.txt 's = s.replace("-Wuseless-cast\n", "", 1)'; }
m_w_clang_list() { py cmake/warnings-clang.txt 's = s.replace("-Wthread-safety\n", "", 1)'; }
m_w_cmake_extra() { py CMakeLists.txt 's = s.replace("set(common_compile ${WARNINGS} ${WARNINGS_EXTRA})", "set(common_compile ${WARNINGS})", 1)'; }
m_w_target() { py CMakeLists.txt 's = s.replace("target_compile_options(service PRIVATE ${common_compile})", "target_compile_options(service PRIVATE -O1)", 1)'; }
m_w_permissive() { py gates/gcc-leg.sh 's = s.replace("cxx=(g++ -std=c++23 -O1 -g -pthread", "cxx=(g++ -std=c++23 -fpermissive -O1 -g -pthread", 1)'; }
m_w_comment() { py cmake/warnings.txt 's = s.replace("-Werror\n", "# -Wno-error is refused, here only text\n-Werror\n", 1)'; }
m_h_clash() { py cmake/hardening.txt 's = s.replace("-fstack-clash-protection\n", "", 1)'; }
m_h_now() { py cmake/hardening-link.txt 's = s.replace("-Wl,-z,now\n", "", 1)'; }
m_h_arm() { printf -- '-mbranch-protection=pac-ret\n' >"$U/cmake/hardening-aarch64.txt"; }
m_h_x86() { printf -- '-fcf-protection=none\n' >"$U/cmake/hardening-x86_64.txt"; }
m_h_apply() { py CMakeLists.txt 's = s.replace("  svc_read_list(hardening-link.txt HARDEN_LINK)\n", "", 1)'; }
m_h_check() { py gates/hardening-check.py 's = s.replace("fail(\"fortify\"", "fail(\"fortif\"", 1)'; }
m_h_pac() { py gates/hardening-check.py 's = s.replace("if \"BTI\" not in notes or \"PAC\" not in notes:", "if False:", 1)'; }
m_s_leaks() { py unit.mk 's = s.replace("detect_leaks=1:abort_on_error=0,UBSAN_OPTIONS", "detect_leaks=0:abort_on_error=0,UBSAN_OPTIONS", 1)'; }
m_s_preset() { py unit.mk 's = s.replace("cmake --preset asan-ubsan > /dev/null", "cmake --preset dev > /dev/null", 1)'; }
m_s_tsan() { py unit.mk 's = s.replace("TSAN_OPTIONS=halt_on_error=1:second_deadlock_stack=1", "TSAN_OPTIONS=second_deadlock_stack=1", 1)'; }
m_s_recover() { py CMakeLists.txt 's = s.replace("-fno-sanitize-recover=all -fno-omit-frame-pointer -g)\n  list(APPEND common_link -fsanitize=address,undefined)", "-fsanitize-recover=all -fno-omit-frame-pointer -g)\n  list(APPEND common_link -fsanitize=address,undefined)", 1)'; }
m_s_cap() { py gates/in-toolchain.sh 's = s.replace("--cap-drop ALL --security-opt no-new-privileges", "--cap-drop ALL --cap-add SYS_PTRACE --security-opt no-new-privileges", 1)'; }
m_s_seccomp() { py gates/in-toolchain.sh 's = s.replace("--cpus 2 --memory 4g", "--cpus 2 --security-opt seccomp=unconfined --memory 4g", 1)'; }
m_s_fuzz() { py unit.mk 's = s.replace("bash gates/fuzz-smoke.sh $(FUZZ_SECONDS)", "true", 1)'; }
m_s_supp() { printf 'leak:x\n' >"$U/asan.supp"; }
m_df_user() { py Dockerfile 's = s.replace("USER 65532:65532", "USER root", 1)'; }
m_df_stop() { py Dockerfile 's = s.replace("STOPSIGNAL SIGTERM\n", "", 1)'; }
m_df_apt() { py Dockerfile 's = s.replace("WORKDIR /src\n", "WORKDIR /src\nRUN apt-get update\n", 1)'; }
m_df_tests() { py Dockerfile 's = s.replace(" -DSVC_TESTS=OFF", "", 1)'; }
m_df_preset() { py Dockerfile 's = s.replace("cmake --preset release", "cmake --preset dev", 1)'; }
m_df_entry() { py Dockerfile 's = s.replace("ENTRYPOINT [\"/app/service\"]", "ENTRYPOINT [\"/bin/sh\"]", 1)'; }
m_df_single() { py Dockerfile 's = s.replace("FROM ${RUNTIME_IMAGE}\n", "", 1)'; }
m_t_verify() { py Makefile 's = s.replace("verify: check-fast gcc-test tidy tidy-tests asan tsan hardening fuzz sbom image", "verify: check-fast gcc-test tidy tidy-tests asan hardening fuzz sbom image", 1)'; }
m_t_audit() { printf '\naudit:\n\t@echo "audit: ok"\n' >>"$U/unit.mk"; }
m_t_order() { py Makefile 's = s.replace("toolchain fmt-check compile test architecture", "compile toolchain fmt-check test architecture", 1)'; }
m_t_echo() { py unit.mk 's = s.replace("\t@echo \"sbom: ok\"\n", "", 1)'; }
m_t_true() { py unit.mk 's = s.replace("$(GCC) bash gates/gcc-leg.sh\n", "$(GCC) bash gates/gcc-leg.sh || true\n", 1)'; }
m_t_clean() { py unit.mk 's = s.replace("cmake --build build/dev --clean-first -j2", "cmake --build build/dev -j2", 1)'; }
m_t_pre() { py Makefile 's = s.replace("check-fast: preflight\n", "check-fast:\n", 1)'; }
m_t_minus() { py unit.mk 's = s.replace("\t$(CLANG) python3 -I -B gates/arch-check.py\n", "\t-$(CLANG) python3 -I -B gates/arch-check.py\n", 1)'; }
m_i_net() { py gates/in-toolchain.sh 's = s.replace("--network none --read-only", "--read-only", 1)'; }
m_i_ro() { py gates/in-toolchain.sh 's = s.replace("--network none --read-only --tmpfs", "--network none --tmpfs", 1)'; }
m_i_caps() { py gates/in-toolchain.sh 's = s.replace("--cap-drop ALL --security-opt", "--security-opt", 1)'; }
m_i_pids() { py gates/in-toolchain.sh 's = s.replace("--cpus 2 --memory 4g --pids-limit 512", "--cpus 2 --memory 4g", 1)'; }
m_i_user() { py gates/in-toolchain.sh 's = s.replace("--user \"${CPP_USER:-$(id -u):$(id -g)}\"", "--user \"0:0\"", 1)'; }
m_i_bare() { py unit.mk 's = s.replace("$(UNIT_DIR)gates/in-toolchain.sh --fix clang sh -c", "clang-format -i src/core/event.cpp; true", 1)'; }
m_j_regex() { py gates/run-tests.sh 's = s.replace("^tests: [1-9][0-9]* run, 0 failed, 0 skipped$", "^tests: [0-9]* run, 0 failed, 0 skipped$", 1)'; }
m_j_main() { py tests/main.cpp 's = s.replace("(run > 0 && failed == 0 && registry.skipped == 0)", "(failed == 0 && registry.skipped == 0)", 1)'; }
m_j_asan() { py unit.mk 's = s.replace("bash gates/run-tests.sh build/asan-ubsan/service_tests", "build/asan-ubsan/service_tests", 1)'; }
m_j_gcc() { py gates/gcc-leg.sh 's = s.replace("grep -Eq '"'"'^tests: [1-9][0-9]* run, 0 failed, 0 skipped$'"'"'", "grep -Eq '"'"'ok'"'"'", 1)'; }
m_u_pragma() { printf '#pragma GCC diagnostic ignored "-Wconversion"\n' >>"$U/src/shell/logs.cpp"; }
m_u_bare() { printf '// NOLINT\n' >>"$U/src/shell/metrics.cpp"; }
m_u_begin() { printf '// NOLINTBEGIN(x)\n' >>"$U/src/shell/metrics.cpp"; }
m_u_core() { printf '// NOLINT(readability-x)\n' >>"$U/src/core/event.cpp"; }
m_u_nosan() { printf '__attribute__((no_sanitize("address"))) void unsanitized();\n' >>"$U/src/shell/router.hpp"; }
m_u_ok() { printf '// NOLINTNEXTLINE(readability-x): a named check with a reason\nvoid named_suppression();\n// pragma and no_sanitize are only words here\n' >>"$U/src/shell/metrics.cpp"; }
m_z_chrono() { py src/core/event.hpp 's = s.replace("#include <cstddef>\n", "#include <chrono>\n#include <cstddef>\n", 1)'; }
m_z_shell() { py src/orchestration/ledger_service.hpp 's = s.replace("#include \"orchestration/telemetry.hpp\"\n", "#include \"orchestration/telemetry.hpp\"\n#include \"shell/metrics.hpp\"\n", 1)'; }
m_z_posix() { py src/orchestration/seen_window.hpp 's = s.replace("#include <cstddef>\n", "#include <cstddef>\n#include <unistd.h>\n", 1)'; }
m_z_mutable() { py src/core/ledger.hpp 's = s.replace("  std::int64_t balance_{0};", "  mutable std::int64_t balance_{0};", 1)'; }
m_z_ns() { py src/core/ledger.hpp 's = s.replace("namespace service::core {", "namespace service::cor {", 1)'; }
m_z_chrono_use() { printf 'namespace service::orchestration {\nvoid planted() { (void)std::chrono::steady_clock::now(); }\n}  // namespace service::orchestration\n' >>"$U/src/orchestration/seen_window.cpp"; }
m_z_new() { printf 'namespace service::core {\nint* planted() { return new int(1); }\n}  // namespace service::core\n' >>"$U/src/core/outcome.cpp"; }
m_z_virtual() { py src/core/event.hpp 's = s.replace("struct Event {", "struct Event {\n  virtual ~Event() = default;", 1)'; }
m_z_comment() { printf '// <chrono>, getenv, new, throw and std::thread are forbidden here\nnamespace service::core {\nconstexpr const char* kForbiddenWords = "getenv new throw std::thread <chrono>";\nconstexpr const char* kRaw = R"(delete try catch)";\n}  // namespace service::core\n' >>"$U/src/core/outcome.cpp"; }
m_a_chrono() { py gates/arch-check.py 's = s.replace("ALLOWED_STD = {\"cstdint\",", "ALLOWED_STD = {\"chrono\", \"cstdint\",", 1)'; }
m_a_vector() { py gates/arch-check.py 's = s.replace("ALLOWED_STD = {\"cstdint\",", "ALLOWED_STD = {\"vector\", \"cstdint\",", 1)'; }
m_a_fixture() { local f="$U/tests/archfixtures/calls_getenv/bad.cpp"; { printf '// expect: none\n'; tail -n +2 "$f"; } >"$W/fx" && mv "$W/fx" "$f"; }
m_a_pattern() { py gates/arch-check.py 's = s.replace("|__cxa_throw|__cxa_allocate_exception", "|__cxa_allocate_exception", 1)'; }
m_a_analyse() { py gates/arch-check.py 's = s.replace("    check_symbols(tu, where)\n\n\ndef core_units", "\n\ndef core_units", 1)'; }
m_a_unitmk() { py unit.mk 's = s.replace("\t$(CLANG) python3 -I -B gates/arch-check.py --fixtures\n", "", 1)'; }
m_a_unclean() { printf '// getenv\n' >>"$U/tests/archfixtures/clean/bad.cpp"; }
m_a_std() { py gates/arch-check.py 's = s.replace("FLAGS = [\"-std=c++23\"", "FLAGS = [\"-std=c++20\"", 1)'; }
m_e_logs() { printf 'namespace service::shell {\nconst char* planted() { return std::getenv("X"); }\n}  // namespace service::shell\n' >>"$U/src/shell/logs.cpp"; }
m_e_two() { py src/shell/config.cpp 's = s.replace("    if (const char* value = std::getenv(key); value != nullptr) {  // NOLINT(concurrency-mt-unsafe)", "    (void)std::getenv(\"X\");  // NOLINT(concurrency-mt-unsafe)\n    if (const char* value = std::getenv(key); value != nullptr) {  // NOLINT(concurrency-mt-unsafe)", 1)'; }
m_e_range() { py src/shell/config.cpp 's = s.replace("100000, 1, 1000000)", "100000, 1, 10000000)", 1)'; }
m_e_cap() { py src/orchestration/seen_window.hpp 's = s.replace("kMaxWindow = 1'"'"'000'"'"'000", "kMaxWindow = 10'"'"'000'"'"'000", 1)'; }
m_e_var() { py src/shell/config.cpp 's = s.replace("\"SVC_JOURNAL_FILE\"", "\"SVC_JOURNAL_FIL\"")'; }
m_e_comment() { printf '// std::getenv and setenv are only words in a comment; so is "getenv" in a string\nnamespace service::shell {\nconstexpr const char* kWord = "getenv";\n}  // namespace service::shell\n' >>"$U/src/shell/logs.cpp"; }
m_p_route() { py src/shell/router.cpp 's = s.replace("if (path == \"/metrics\") {", "if (path == \"/metricz\") {", 1)'; }
m_p_ready() { py src/shell/router.cpp 's = s.replace("return ledger_.recovered() ? text(200, \"ready\\n\") : text(503, \"recovering\\n\");", "return text(200, \"ready\\n\");", 1)'; }
m_p_balance() { py src/shell/router.cpp 's = s.replace("return balance ? text(200, std::to_string(*balance) + \"\\n\") : text(503, \"recovering\\n\");", "return text(200, \"0\\n\");", 1)'; }
m_p_apply() { py src/orchestration/ledger_service.cpp 's = s.replace("  if (!recovered()) {\n    return std::unexpected(ServiceError::NotRecovered);\n  }\n  const std::string command(", "  const std::string command(", 1)'; }
m_p_order() { py src/shell/main.cpp 's = s.replace("shell::Server::start(options", "shell::Server::start (options", 1)'; }
m_p_drain() { py src/shell/main.cpp 's = s.replace("lifecycle.draining.store(true);", "lifecycle.draining.store(false);", 1)'; }
m_p_failrec() { py src/shell/main.cpp 's = s.replace("ledger.fail_recovery();", "(void)0;")'; }
m_p_nosigpipe() { py src/shell/server.cpp 's = s.replace("MSG_NOSIGNAL", "0")'; }
m_p_trace() { py src/shell/router.cpp 's = s.replace("trace_from_header(request.traceparent, ids_)", "trace_from_header(\"\", ids_)", 1)'; }
m_r_add() { py src/orchestration/ledger_service.cpp 's = s.replace("candidate.replay(event.id);", "candidate.add(event.id);", 1)'; }
m_r_window() { py src/orchestration/ledger_service.cpp 's = s.replace("rebuilt.decide(event, false)", "rebuilt.decide(event, candidate.contains(event.id))", 1)'; }
m_r_once() { py src/orchestration/ledger_service.cpp 's = s.replace("state_.load(std::memory_order_acquire) != State::Unrecovered", "state_.load(std::memory_order_acquire) == State::Failed", 1)'; }
m_r_failed() { py src/orchestration/ledger_service.cpp 's = s.replace("      state_.store(State::Failed, std::memory_order_release);\n      return std::unexpected(RecoveryError::refused", "      return std::unexpected(RecoveryError::refused", 1)'; }
m_r_swap() { py src/orchestration/ledger_service.cpp 's = s.replace("seen_ = std::move(candidate);", "seen_ = candidate;", 1)'; }
m_r_positive() { py src/orchestration/ledger_service.hpp 's = s.replace("== State::Recovered", "!= State::Failed", 1)'; }
m_r_replay() { py src/orchestration/seen_window.cpp 's = s.replace("order_.erase(it);", "(void)it;", 1)'; }
m_r_amount() { py src/orchestration/recovery_error.cpp 's = s.replace("return \"recovery failed\";", "return \"recovery failed: amount\";", 1)'; }
m_r_test() { py tests/test_recovery.cpp 's = s.replace("TEST(recovery_runs_once)", "TEST(recovery_runs_twice)", 1)'; }
m_r_dup() { py src/orchestration/journal.cpp 's = s.replace("the sequence number repeats an earlier record", "seq", 1)'; }
m_k_default() { py src/core/outcome.cpp 's = s.replace("    case Outcome::Invalid:\n      return \"invalid\";\n  }", "    default:\n      return \"invalid\";\n  }", 1)'; }
m_k_fallback() { py src/core/ledger.cpp 's = s.replace("    default:\n      return std::unexpected(DomainError::UnknownKind);", "    default:\n      break;", 1)'; }
m_k_journal() { py src/orchestration/journal.cpp 's = s.replace("    } else {\n      return fault(record, \"the event kind is unknown\");\n    }", "    } else {\n      kind = core::Kind::Withdraw;\n    }", 1)'; }
m_k_test() { py tests/test_core.cpp 's = s.replace("an_unknown_kind_is_refused_never_treated_as_a_withdrawal", "an_unknown_kind_is_refused", 1)'; }
m_k_live() { py tests/test_service.cpp 's = s.replace("an_unknown_kind_on_the_live_path_is_invalid_never_a_withdrawal", "an_unknown_kind_live", 1)'; }
m_l_body() { py src/shell/http_parser.hpp 's = s.replace("kMaxBodyBytes = 1024;", "kMaxBodyBytes = 1000000;", 1)'; }
m_l_strcpy() { printf 'namespace service::shell {\nvoid planted(char* a, const char* b) { strcpy(a, b); }\n}  // namespace service::shell\n' >>"$U/src/shell/logs.cpp"; }
m_l_501() { py src/shell/http_parser.cpp 's = s.replace("return err(501, \"transfer codings are not supported\");", "return err(400, \"transfer codings are not supported\");", 1)'; }
m_l_chars() { py src/shell/http_parser.cpp 's = s.replace("std::from_chars(value.data()", "std::strtoul(value.data()", 1)'; }
m_l_seeds() { rm "$U"/fuzz/corpus/http/get-healthz "$U"/fuzz/corpus/http/chunked; }
m_l_entry() { py fuzz/fuzz_journal.cpp 's = s.replace("LLVMFuzzerTestOneInput", "FuzzOne")'; }
m_l_method() { py src/shell/http_parser.cpp 's = s.replace("method != \"GET\" && method != \"POST\"", "false", 1)'; }
m_o_dup() { printf -- '- name: svc.deposit\n  emitted_by: src/orchestration/ledger_service.cpp\n  attrs: []\n' >>"$U/observability/spans.yaml"; }
m_o_garbage() { printf 'garbage line\n' >>"$U/observability/spans.yaml"; }
m_o_unemitted() { printf -- '\n- name: svc_extra_total\n  type: counter\n  labels: []\n  note: x\n' >>"$U/observability/emitted-metrics.yaml"; }
m_o_badname() { py observability/emitted-metrics.yaml 's = s.replace("- name: svc_ledger_balance_minor", "- name: ledger_balance", 1)'; }
m_o_type() { py observability/emitted-metrics.yaml 's = s.replace("  type: counter\n  labels: [command, outcome]", "  type: histogram\n  labels: [command, outcome]", 1)'; }
m_o_info() { py observability/emitted-metrics.yaml 's = s.replace("- name: svc_build_info", "- name: svc_buildinfo", 1)'; }
m_o_emitter() { py observability/spans.yaml 's = s.replace("emitted_by: src/shell/router.cpp", "emitted_by: src/core/event.cpp", 1)'; }
m_o_type_src() { py src/shell/metrics.cpp 's = s.replace("# TYPE svc_commands_total counter", "# TYPE svc_commands_total gauge", 1)'; }
m_y_test() { py production.yaml 's = s.replace("test_core.cpp::an_uncovered_withdrawal_is_rejected_and_leaves_the_ledger_alone", "test_core.cpp::an_uncovered_withdrawal_is_rejected_and_leaves_the_ledger_alones", 1)'; }
m_y_file() { py production.yaml 's = s.replace("test_server.cpp::the_listener_answers_503_before_recovery_and_serves_after", "test_servers.cpp::the_listener_answers_503_before_recovery_and_serves_after", 1)'; }
m_y_lang() { py production.yaml 's = s.replace("  language: cpp\n", "  language: elixir\n", 1)'; }
m_y_gate() { py production.yaml 's = s.replace("cheap: \"make check-fast\"", "cheap: \"make nothing\"", 1)'; }
m_y_driven() { py production.yaml 's = s.replace("composition_root: src/shell/main.cpp#main", "composition_root: src/shell/main.cpp#nothing", 1)'; }
m_y_decline() { py production.yaml 's = s.replace("  - dependency_audit: >", "  - dependency_audi: >", 1)'; }
m_y_cites() { py production.yaml 's = "\n".join(l for l in s.split("\n") if "::" not in l or "test_core" in l)'; }
m_x_lane_taken() { py tests/test_server.cpp 's = s.replace("  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);  // the 24 stallers never reached a probe worker\n", "", 1)'; }
m_x_lane_taken_line_comment() { py tests/test_server.cpp 's = s.replace("  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);  // the 24 stallers never reached a probe worker\n", "  // CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);\n", 1)'; }
m_x_lane_taken_block_comment() { py tests/test_server.cpp 's = s.replace("  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);  // the 24 stallers never reached a probe worker\n", "  /* CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25); */\n", 1)'; }
m_x_lane_taken_string() { py tests/test_server.cpp 's = s.replace("  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);  // the 24 stallers never reached a probe worker\n", "  const char* quoted = \"CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);\";\n  (void)quoted;\n", 1)'; }
m_x_lane_answered_line_comment() { py tests/test_server.cpp 's = s.replace("  CHECK_EQ(app.server->probe_lane_answered(), answered0 + 25);\n", "  // CHECK_EQ(app.server->probe_lane_answered(), answered0 + 25);\n", 1)'; }
m_x_lane_extra_text() { py tests/test_server.cpp 's = s.replace("  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);  // the 24 stallers never reached a probe worker\n", "  // CHECK_EQ(app.server->probe_lane_taken(), taken0 + 99); is only a remark\n  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);  // the 24 stallers never reached a probe worker\n", 1)'; }
m_x_lane_served() { py tests/test_server.cpp 's = s.replace("  CHECK_EQ(app.server->probe_lane_answered(), answered0 + 25);\n", "", 1)'; }
m_x_exit() { printf '\nTEST(planted_exit) {\n  std::exit(1);\n}\n' >>"$U/tests/test_core.cpp"; }
m_x_skip() { printf '\nTEST(planted_skip) {\n  SKIP_TEST();\n}\n' >>"$U/tests/test_core.cpp"; }
m_x_dup() { printf '\nTEST(a_seen_id_is_a_duplicate) {\n}\n' >>"$U/tests/test_core.cpp"; }
m_x_rd() { printf '\nTEST(planted_rd) {\n  std::random_device rd;\n  (void)rd;\n}\n' >>"$U/tests/test_core.cpp"; }
m_x_seed() { py tests/test_journal.cpp 's = s.replace("std::mt19937_64 rng(testing::seed())", "std::mt19937_64 rng(42)", 1)'; }
m_x_envseed() { py tests/main.cpp 's = s.replace("\"TEST_SEED\"", "\"TEST_SEEDX\"", 1)'; }
m_x_if0() { printf '\n#if 0\nTEST(planted_dead) {\n}\n#endif\n' >>"$U/tests/test_core.cpp"; }
m_x_words() { printf '\n// exit(1) and SKIP_TEST() would be refused; here they are only words\nTEST(planted_words) {\n  const char* s = "exit(1) SKIP_TEST() random_device";\n  CHECK(s != nullptr);\n}\n' >>"$U/tests/test_core.cpp"; }
m_x_few() { py tests/test_http_parser.cpp 's = "#include \"harness.hpp\"\n"' && py tests/test_seen_window.cpp 's = "#include \"harness.hpp\"\n"' && py tests/test_journal.cpp 's = "#include \"harness.hpp\"\n"' && py tests/test_config.cpp 's = "#include \"harness.hpp\"\n"'; }
m_f_job() { py .github/workflows/cpp-unit.yml 's = s + "\n  extra:\n    name: another job\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo hi\n"'; }
m_f_sched() { py .github/workflows/cpp-unit.yml 's = s.replace("  workflow_call:\n", "  schedule:\n    - cron: \"0 0 * * *\"\n  workflow_call:\n", 1)'; }
m_f_pathdiff() { py .github/workflows/cpp-unit.yml 'i = s.rindex("      - \"fuzz/**\"\n"); s = s[:i] + s[i + len("      - \"fuzz/**\"\n"):]'; }
m_f_reorder() { py .github/workflows/cpp-unit.yml 'a = "      - \"src/**\"\n      - \"tests/**\"\n"; assert a in s; s = s.replace(a, "      - \"tests/**\"\n      - \"src/**\"\n")'; }
m_f_unpinned() { py .github/workflows/cpp-unit.yml 's = s.replace("actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683", "actions/checkout@v4", 1)'; }
m_f_timeout() { py .github/workflows/cpp-unit.yml 's = s.replace("timeout-minutes: 20", "timeout-minutes: 60", 1)'; }
m_f_key() { py .github/workflows/cpp-unit.yml 's = s.replace(", '"'"'**/image.lock'"'"'", "", 1)'; }
m_f_run() { py .github/workflows/cpp-unit.yml 's = s.replace("run: make verify", "run: make check-fast", 1)'; }
m_f_secret() { py .github/workflows/cpp-unit.yml 's = s.replace("        run: |\n          if [ -n", "        run: |\n          echo \"${{ secrets.TOKEN }}\" > /dev/null\n          if [ -n", 1)'; }
m_f_perm() { py .github/workflows/cpp-unit.yml 's = s.replace("permissions:\n  contents: read", "permissions:\n  contents: write", 1)'; }
m_f_cache() { py .github/workflows/cpp-unit.yml 's = s.replace("}}/build\n", "}}/out\n", 1)'; }
m_f_call() { py .github/workflows/cpp-unit.yml 's = s.replace("      working-directory:\n        description", "      workdir:\n        description", 1)'; }
m_g_append() { printf '# drift\n' >>"$U/gates/unit-check.sh"; }
m_g_nox() { chmod -x "$U/gates/unit-check.sh"; }
m_g_gate_nox() { chmod -x "$U/gates/arch-check.py"; }
m_n_name() { py production.yaml 's = s.replace("  name: <SERVICE>", "  name: Bad_Name", 1)'; }
m_n_kebab() { py production.yaml 's = s.replace("  name: <SERVICE>", "  name: ledger-svc", 1)'; }
m_n_project() { py CMakeLists.txt 's = s.replace("project(service LANGUAGES CXX)", "project(other LANGUAGES CXX)", 1)'; }
m_c_std() { py CMakeLists.txt 's = s.replace("set(CMAKE_CXX_STANDARD 23)", "set(CMAKE_CXX_STANDARD 20)", 1)'; }
m_c_ext() { py CMakeLists.txt 's = s.replace("set(CMAKE_CXX_EXTENSIONS OFF)", "set(CMAKE_CXX_EXTENSIONS ON)", 1)'; }
m_c_gcc() { py gates/gcc-leg.sh 's = s.replace("-std=c++23", "-std=c++20", 1)'; }
m_c_cc() { py CMakeLists.txt 's = s.replace("set(CMAKE_EXPORT_COMPILE_COMMANDS ON)\n", "", 1)'; }
m_c_format() { py src/shell/server.cpp 's = s.replace("#include <array>\n", "#include <array>\n#include <format>\n", 1)'; }
m_d_fetch() { printf 'include(FetchContent)\nFetchContent_Declare(x URL https://example.invalid/x.tar.gz)\n' >>"$U/CMakeLists.txt"; }
m_d_find() { printf 'find_package(OpenSSL REQUIRED)\n' >>"$U/CMakeLists.txt"; }
m_d_sub() { printf 'add_subdirectory(third_party)\n' >>"$U/CMakeLists.txt"; }
m_d_dl() { printf 'file(DOWNLOAD https://example.invalid/x /tmp/x)\n' >>"$U/CMakeLists.txt"; }

# ======================= cases =======================
# files
mutfn files "missing tests/.clang-tidy" "missing tests/.clang-tidy" m_rm_tests_tidy
mutfn hardening "no trivial auto var init" "hardening.txt lacks -ftrivial-auto-var-init=zero" m_h_trivial
mutfn hardening "aarch64 with the atomics workaround back" "is not exactly -mbranch-protection=standard" m_h_arm_atomics
mutfn hardening "the gate stops requiring BTI" "does not read .BTI. not in notes" m_h_bti
mutfn hardening "the gate stops reading _GLIBCXX_ASSERTIONS per unit" "does not read .-D_GLIBCXX_ASSERTIONS" m_h_asserts
mutfn hardening "the gate stops reading the trivial-init flag per unit" "does not read .-ftrivial-auto-var-init=zero" m_h_trivial_check
mutfn dockerfile "the shipped binary is not read" "does not READ the binary it ships" m_df_noread
mutfn dockerfile "the hardening check is not copied into the build" "does not READ the binary it ships" m_df_nocopy
mutfn targets "verify without the image" "verify does not depend on image" m_t_image
mutfn targets "verify without tidy-tests" "verify does not depend on tidy-tests" m_t_tidytests
mutfn targets "tidy-tests not reading the fuzz database" "tidy-tests does not analyse the tests" m_t_tt_fuzz
mutfn isolation "the unit bound read-write" "does not mount the unit read-only" m_i_ro_unit
mutfn isolation "the fix mode mounts more than the sources" "mounts something other than src, tests and fuzz" m_i_fix_dirs
mutfn isolation "timeout docker run" "orphan-prone pattern" m_i_orphan
mutfn isolation "removal by name" "orphan-prone pattern" m_i_rm
mutfn isolation "a cidfile" "orphan-prone pattern" m_i_cid
mutfn isolation "a gate in the fix mode" "target test uses --fix" m_i_fix_test
mutfn isolation "fmt outside the explicit fix mode" "fmt target does not run in the explicit fix mode" m_i_fix_fmt
mutfn isolation "an image build with a network" "image build does not run with --network none" m_i_image_net
mutfn endpoints "ENOMEM is not a back-off error" "lacks ENOMEM" m_p_enomem
mutfn endpoints "no accept back-off" "lacks std::this_thread::sleep_for" m_p_backoff
mutfn endpoints "readyz is not a probe" "lacks std::string_view" m_p_readyz
mutfn endpoints "no probe workers" "lacks probe_workers" m_p_probeworkers
mutfn observability "the accept metric loses its TYPE" "does not expose # TYPE svc_accept_errors_total counter" m_o_acceptmetric
mutfn observability "the accept metric is not declared as emitted" "svc_accept_errors is declared but" m_o_acceptyaml
mutfn readable "a symlink named build" "build is a symlink" m_ln_build
mutfn readable "a symlink named .cache" "\.cache is a symlink" m_ln_cache
mutfn readable "a symlink named .git" "\.git is a symlink" m_ln_git
mutfn closed-world "a regular file named build" "build is not a known file" m_file_build
mutfn hardening "-fno-plt back" "has -fno-plt" m_h_noplt
mutfn endpoints "no triage cap check" "does not admit to triage only while" m_p_cap_check
mutfn endpoints "triage admission as a load and a store" "triage admission is not ONE atomic compare-exchange" m_p_two_step
mutfn endpoints "the triage peak updated with a store" "triage peak is not raised with a compare-exchange" m_p_peak_store
mutfn suppressions "a test seam assigned in production code" "assigns a test seam" m_p_seam_in_main
mutfn suppressions "a test seam assigned through a pointer in production code" "assigns a test seam" m_p_seam_arrow
mutfn suppressions "a test seam in a designated initialiser in production code" "assigns a test seam" m_p_seam_designated
green "a test seam named in a comment of production code" m_p_seam_comment
mutfn observability "the triage gauge is exposed as a counter" "does not expose # TYPE svc_triage_pending gauge" m_o_triage_type
mutfn endpoints "the probe exit of triage leaks the cap" "does not decrement the triage counter" m_p_cap_dec
mutfn endpoints "the stop exit of triage leaks the cap" "does not decrement the triage counter" m_p_cap_dec_stop
mutfn endpoints "a short read is demoted" "does not close a connection whose head was only partly consumed" m_p_short_read
mutfn endpoints "a connection handed over after stop is queued" "does not close a connection handed over after stop" m_p_closing
mutfn hardening "-fno-plt in another flag list" "cmake/warnings.txt has -fno-plt" m_h_noplt_other
mutfn hardening "-fno-plt in CMakeLists.txt" "CMakeLists.txt has -fno-plt" m_h_noplt_cmake
mutfn hardening "-fno-plt in a preset" "CMakePresets.json has -fno-plt" m_h_noplt_preset
green "-fno-plt named only in a comment of a flag list" m_h_noplt_comment
mutfn endpoints "the triage thread sleeps" "triage thread has a blocking or polling-loop call" m_p_triage_sleep
mutfn endpoints "the probe lane waits on the client" "serve_probe must never wait on the client" m_p_probe_wait
mutfn endpoints "the probe lane accepts a query" "serve_probe must never wait on the client" m_p_probe_query
mutfn endpoints "a probe is a mere prefix" "classify must call a connection a probe only when its complete head" m_p_probe_prefix
mutfn endpoints "a long probe deadline" "probe deadline is missing or above 250 ms" m_p_probe_deadline
mutfn env-one-place "the probe port no longer read" "does not read SVC_PROBE_PORT" m_e_probe_var
mutfn isolation "build/ is not checked to be real" "lacks real_dir build" m_i_realdir
mutfn isolation "the fix mode read from the environment" "lacks \[ -z" m_i_envfix
mutfn files "missing gates/sbom.py" "missing gates/sbom.py" m_rm_sbom
mutfn files "missing the clean fixture" "missing tests/archfixtures/clean/bad.cpp" m_rm_clean_fixture
mut files "image.lock repeats a key" "image.lock repeats CLANG_VERSION" image.lock $'CLANG_VERSION=21.1.8\n' $'CLANG_VERSION=21.1.8\nCLANG_VERSION=21.1.8\n'
mutfn files "a line that is not a pin" "neither a comment nor KEY=VALUE" m_img_junk
# readable / ascii / secrets / gitignore / build-outputs / closed-world
mutfn readable "a symlink" "link.md is a symlink" m_symlink
mutfn readable "a non-UTF-8 file" "bad.cpp is not readable UTF-8" m_binary
mutfn ascii "a non-ASCII character" "README.md:[0-9]+ holds a non-ASCII" m_nonascii
mutfn secrets "private key material" "README.md holds private key" m_secret
mut gitignore "build/ is not ignored" "does not ignore build/" .gitignore $'build/\n' ''
mut gitignore "a bare core pattern hides src/core" "pattern core ignores src/core/event.cpp" .gitignore $'*.a\n' $'*.a\ncore\n'
mut gitignore ".cache/ is not ignored" "does not ignore .cache/" .gitignore $'.cache/\n' ''
mutfn build-outputs "a tracked build output" "build/x is tracked" m_gitadd
green "a git work tree with only source tracked" m_gitclean
green "an untracked build directory" m_build_untracked
mutfn closed-world "an unknown file" "extra.txt is not a known file" m_extra_file
mutfn closed-world "a markdown file in the core" "notes.md is not a known file" m_md_in_core
mutfn closed-world "a suppression file" "asan.supp is not a known file" m_s_supp
# sources-listed
mutfn sources-listed "a source nobody lists" "src/shell/stray.cpp is not listed" m_stray_cpp
mutfn sources-listed "a listed source that does not exist" "src/core/ghost.cpp is listed but does not exist" m_src_ghost
mutfn sources-listed "a source listed twice" "src/core/event.cpp is listed twice" m_src_dup
mutfn sources-listed "a line outside the grammar" "outside the grammar" m_src_junk
mut sources-listed "a role that does not match the directory" "has role shell but does not live in" cmake/sources.txt 'core src/core/event.cpp' 'shell src/core/event.cpp'
mut sources-listed "main with the library role" "has role shell: the library would define main twice" cmake/sources.txt 'main src/shell/main.cpp' 'shell src/shell/main.cpp'
green "a comment line in sources.txt" m_src_comment
# zero-deps
mutfn zero-deps "a third-party row" "lists 1 third-party" m_tsv_row
mutfn zero-deps "no header row" "lacks its header row" m_tsv_header
mutfn zero-deps "FetchContent in CMake" "uses FetchContent" m_d_fetch
mutfn zero-deps "find_package of a library" "uses find_package of something other than Threads" m_d_find
mutfn zero-deps "add_subdirectory" "uses add_subdirectory" m_d_sub
mutfn zero-deps "file(DOWNLOAD)" "uses file\(DOWNLOAD\)" m_d_dl
mutfn zero-deps "a git submodule" "\.gitmodules exists" m_gitmodules
mutfn zero-deps "an include outside the allowlist" "includes <curl/curl.h>, outside the standard library" m_inc_curl
mutfn zero-deps "an include of a file that is not here" "which is not a file of this unit" m_inc_own
green "a comment naming FetchContent in CMake" m_cmake_comment
green "a commented include" m_inc_string
# image-digest / toolchain
mutfn image-digest "a tag without a digest" "CLANG_IMAGE is not name" m_img_tag
mutfn image-digest "latest" "GCC_IMAGE is not name.*or is :latest" m_img_latest
mutfn image-digest "an unknown key" "unknown key EXTRA_IMAGE" m_img_key
mutfn image-digest "a Dockerfile FROM that names an image" "Dockerfile names an image directly" m_df_from
mut image-digest "a version that is not X.Y.Z" "CMAKE_VERSION is not X.Y.Z" image.lock 'CMAKE_VERSION=3.31.6' 'CMAKE_VERSION=3.31'
mut toolchain "the clang major differs from the tag" "CLANG_VERSION 20.1.8 is not of the major" image.lock 'CLANG_VERSION=21.1.8' 'CLANG_VERSION=20.1.8'
mut toolchain "the gcc major differs from the tag" "GCC_VERSION 14.2.0 is not of the major" image.lock 'GCC_VERSION=15.3.0' 'GCC_VERSION=14.2.0'
mutfn toolchain "a CMake minimum newer than the image" "newer than CMAKE_VERSION" m_cmake_min
mutfn toolchain "the toolchain check no longer compares CMake" "does not compare CMAKE_VERSION" m_tc_nocmake
mut toolchain "check-fast does not run the toolchain target" "check-fast does not run the toolchain target" Makefile 'toolchain fmt-check compile test architecture' 'fmt-check compile test architecture'
# standard
mutfn standard "C++20 instead of 23" "does not set CMAKE_CXX_STANDARD 23" m_c_std
mutfn standard "compiler extensions on" "CMAKE_CXX_EXTENSIONS is not OFF" m_c_ext
mutfn standard "the GCC leg on another standard" "gcc-leg.sh does not compile with -std=c\+\+23" m_c_gcc
mutfn standard "no compile_commands.json" "compile_commands.json is not exported" m_c_cc
mutfn standard "a header the two stdlibs do not both ship" "includes a header the pinned libstdc" m_c_format
# presets
mutfn presets "a preset on Ninja" "preset tsan generator is 'Ninja'" m_pre_ninja
mutfn presets "a preset outside build/" "preset fuzz binaryDir is not under build" m_pre_bindir
mutfn presets "a preset that moves the compiler" "sets CMAKE_CXX_COMPILER=g\+\+" m_pre_compiler
mutfn presets "a missing build preset" "no build preset for tsan" m_pre_nobuild
mutfn presets "a missing configure preset" "no configure preset asan-ubsan" m_pre_nopreset
mut presets "release without the hardening" "release does not set SVC_HARDEN ON" CMakePresets.json '"SVC_HARDEN": "ON"' '"SVC_HARDEN": "OFF"'
mut presets "tsan without the sanitizer" "tsan does not set SVC_SANITIZE to thread" CMakePresets.json '"SVC_SANITIZE": "thread"' '"SVC_SANITIZE": ""'
mut presets "fuzz without the targets" "fuzz does not set SVC_FUZZ ON" CMakePresets.json '"SVC_FUZZ": "ON"' '"SVC_FUZZ": "OFF"'
# warnings
mut warnings "-Wconversion removed" "lacks -Wconversion" cmake/warnings.txt $'-Wconversion\n' ''
mut warnings "-Werror removed" "lacks -Werror" cmake/warnings.txt $'-Werror\n' ''
mutfn warnings "-Werror not last" "-Werror is not the last line" m_w_werror_mid
mutfn warnings "a -Wno- flag" "cmake/warnings.txt weakens a warning" m_w_no
mutfn warnings "two flags on a line" "a line that is not one flag" m_w_junk
mutfn warnings "the GCC list lost a flag" "warnings-gcc.txt lacks -Wuseless-cast" m_w_gcc_list
mutfn warnings "the Clang list lost a flag" "warnings-clang.txt lacks -Wthread-safety" m_w_clang_list
mutfn warnings "CMake ignores the extra list" "does not read the warning lists" m_w_cmake_extra
mutfn warnings "a target without the warnings" "target service is not built with the common compile options" m_w_target
mutfn warnings "the GCC leg takes -fpermissive" "gcc-leg.sh weakens a warning" m_w_permissive
green "a comment naming -Wno-error" m_w_comment
# hardening
mutfn hardening "no stack clash protection" "hardening.txt lacks -fstack-clash-protection" m_h_clash
mutfn hardening "no BIND_NOW" "hardening-link.txt lacks -Wl,-z,now" m_h_now
mutfn hardening "another aarch64 flag" "is not exactly -mbranch-protection=standard" m_h_arm
mutfn hardening "another x86_64 flag" "is not exactly -fcf-protection=full" m_h_x86
mutfn hardening "the link list is not applied" "does not apply the hardening lists" m_h_apply
mutfn hardening "the fortify check renamed away" "has no .fortify. check" m_h_check
mutfn hardening "the hardening gate stops reading PAC" "does not read .PAC. not in notes" m_h_pac
mut hardening "no clean rebuild of the release binary" "does not rebuild from clean" unit.mk 'cmake --build build/release --clean-first -j2 --target service' 'cmake --build build/release -j2 --target service'
mut hardening "the gate does not run on the binary" "does not build the release preset and run hardening-check.py" unit.mk $'\t$(CLANG) python3 -I -B gates/hardening-check.py build/release/service build/release\n' ''
# sanitizers
mutfn sanitizers "leak detection off" "unit.mk weakens a sanitizer" m_s_leaks
mutfn sanitizers "asan runs another preset" "asan target does not build and run the whole suite under the asan-ubsan preset" m_s_preset
mutfn sanitizers "tsan does not halt" "tsan target does not build and run the whole suite under ThreadSanitizer" m_s_tsan
mutfn sanitizers "recovery switched on" "CMakeLists.txt weakens a sanitizer" m_s_recover
mutfn sanitizers "a capability added" "gates/in-toolchain.sh adds a privilege" m_s_cap
mutfn sanitizers "seccomp unconfined" "gates/in-toolchain.sh adds a privilege" m_s_seccomp
mutfn sanitizers "no fuzz smoke" "fuzz target does not build the fuzz preset and run gates/fuzz-smoke.sh" m_s_fuzz
# dockerfile
mutfn dockerfile "root user" "final stage does not end as a non-root numeric USER" m_df_user
mutfn dockerfile "no STOPSIGNAL" "no STOPSIGNAL SIGTERM" m_df_stop
mutfn dockerfile "a package manager in the build" "fetches from the network" m_df_apt
mutfn dockerfile "tests compiled into the image build" "-DSVC_TESTS=OFF is missing" m_df_tests
mutfn dockerfile "a build without the hardening preset" "does not use the release preset" m_df_preset
mutfn dockerfile "a shell entrypoint" "entrypoint is not the built service binary" m_df_entry
mutfn dockerfile "a single stage" "not multi-stage" m_df_single
# targets
mutfn targets "verify without tsan" "verify does not depend on tsan" m_t_verify
mutfn targets "an audit target" "a .audit. target exists" m_t_audit
mutfn targets "steps out of order" "runs its steps out of order" m_t_order
mutfn targets "a target without its ok line" "target sbom does not end with its own" m_t_echo
mutfn targets "a recipe that cannot fail" "has a recipe line that cannot fail" m_t_true
mutfn targets "a recipe line starting with a dash" "has a recipe line that cannot fail" m_t_minus
mutfn targets "compile without --clean-first" "compile does not rebuild from clean" m_t_clean
mutfn targets "check-fast without preflight" "check-fast does not depend on preflight" m_t_pre
# isolation
mutfn isolation "the network is not cut" "does not cut the network" m_i_net
mutfn isolation "the root is writable" "read-only root filesystem" m_i_ro
mutfn isolation "capabilities are not dropped" "does not drop every capability" m_i_caps
mutfn isolation "pids are not bounded" "does not bound the pids" m_i_pids
mutfn isolation "the container runs as root" "container user is not the caller" m_i_user
mutfn isolation "a recipe runs the host's clang-format" "recipe line runs outside the toolchain image" m_i_bare
# tests-judged
mutfn tests-judged "a summary that accepts zero tests" "does not require the runner's summary" m_j_regex
mutfn tests-judged "the runner exits 0 for zero tests" "does not exit non-zero for zero tests" m_j_main
mutfn tests-judged "asan not judged by the runner's summary" "asan target does not judge its run" m_j_asan
mutfn tests-judged "the GCC leg does not read the summary" "does not judge the run by the summary line" m_j_gcc
# suppressions
mutfn suppressions "a pragma that silences a diagnostic" "logs.cpp suppresses a diagnostic" m_u_pragma
mutfn suppressions "a bare NOLINT" "metrics.cpp has a NOLINT that names no check" m_u_bare
mutfn suppressions "a NOLINT region" "blanket NOLINTBEGIN" m_u_begin
mutfn suppressions "a NOLINT in the pure core" "event.cpp is a pure zone" m_u_core
mutfn suppressions "a sanitizer opt-out" "router.hpp suppresses a diagnostic, a sanitizer" m_u_nosan
mutfn suppressions "a suppression file" "asan.supp is a suppression file" m_s_supp
green "a named NOLINTNEXTLINE and words in a comment" m_u_ok
# zones
mutfn zones "the core includes <chrono>" "\(core\) includes <chrono" m_z_chrono
mutfn zones "the orchestration includes a shell header" "\(orchestration\) includes \"shell/metrics.hpp" m_z_shell
mutfn zones "the orchestration includes a POSIX header" "\(orchestration\) includes <unistd.h" m_z_posix
mutfn zones "the core holds mutable state" "holds mutable state" m_z_mutable
mutfn zones "a file outside its namespace" "does not open namespace service::core" m_z_ns
mutfn zones "the orchestration reads a clock" "uses an impure std name" m_z_chrono_use
mutfn zones "raw new in the core" "uses raw new/delete" m_z_new
mutfn zones "a virtual in the core" "holds mutable state, a lock" m_z_virtual
green "forbidden words in a comment, a string and a raw string of the core" m_z_comment
# arch-test
mutfn arch-test "chrono allowed in the core" "allows the impure header <chrono>" m_a_chrono
mutfn arch-test "an allowlist wider than the zones rule" "allows a header the zones rule does not" m_a_vector
mutfn arch-test "a fixture that expects nothing" "fixture calls_getenv does not start with" m_a_fixture
mutfn arch-test "the symbol pattern lost the throw" "does not name __cxa_throw" m_a_pattern
mutfn arch-test "analyse stops reading symbols" "analyse does not run the include, the source and the symbol checks" m_a_analyse
mutfn arch-test "the fixtures run is dropped" "does not run arch-check.py both" m_a_unitmk
mutfn arch-test "an unclean control" "clean control is not clean" m_a_unclean
mutfn arch-test "another standard" "does not compile with -std=c\+\+23" m_a_std
# env-one-place
mutfn env-one-place "getenv in the logs" "src/shell/logs.cpp reads the environment" m_e_logs
mutfn env-one-place "two getenv calls in the config" "must call getenv exactly once" m_e_two
mutfn env-one-place "the window range widened" "SVC_IDEMPOTENCY_WINDOW is not validated" m_e_range
mutfn env-one-place "the window cap widened" "default and cap are not 100000 and 1000000" m_e_cap
mutfn env-one-place "a variable no longer read" "does not read SVC_JOURNAL_FILE" m_e_var
green "getenv in a comment and a string of the shell" m_e_comment
# endpoints
mutfn endpoints "a route renamed" "has no route /metrics" m_p_route
mutfn endpoints "readiness that never refuses" "does not test draining, then a failed recovery, then the POSITIVE recovered state" m_p_ready
mutfn endpoints "a balance served before recovery" "/balance does not answer 503 unless the ledger is recovered" m_p_balance
mutfn endpoints "a command path with no recovery guard" "does not refuse with .if \(!recovered\(\)\)." m_p_apply
mutfn endpoints "the listener started out of order" "does not run in the order" m_p_order
mutfn endpoints "the drain flag dropped" "does not run in the order" m_p_drain
mutfn endpoints "a failed recovery not recorded" "does not record a failed recovery" m_p_failrec
mutfn endpoints "SIGPIPE not avoided" "lacks MSG_NOSIGNAL" m_p_nosigpipe
mutfn endpoints "the traceparent not continued" "does not continue and return the traceparent" m_p_trace
# recovery-rules
mutfn recovery-rules "a re-seen id left where it was" "does not put a re-seen id at its LAST occurrence" m_r_add
mutfn recovery-rules "the window decides a replay" "does not apply EVERY entry" m_r_window
mutfn recovery-rules "recovery may run again" "does not refuse unless the state is Unrecovered" m_r_once
mutfn recovery-rules "a refusal that does not mark the service failed" "does not fail recovery with its index and id and mark the service Failed" m_r_failed
mutfn recovery-rules "state swapped in piecemeal" "does not swap in the rebuilt state only after" m_r_swap
mutfn recovery-rules "recovered() as a negative test" "is not the positive test" m_r_positive
mutfn recovery-rules "a window replay that keeps the old position" "SeenWindow::replay does not remove the id" m_r_replay
mutfn recovery-rules "an amount in the recovery message" "never an amount" m_r_amount
mutfn recovery-rules "a recovery test removed" "the recovery test recovery_runs_once is missing" m_r_test
mutfn recovery-rules "the journal accepts a repeated sequence number" "does not refuse: repeats an earlier record" m_r_dup
# exhaustive-kind
mutfn exhaustive-kind "a default branch in the outcome labels" "outcome.cpp has a .default:. branch" m_k_default
mutfn exhaustive-kind "the core default no longer refuses" "must have exactly one .default:." m_k_fallback
mutfn exhaustive-kind "the decoder defaults to a withdrawal" "does not refuse an unknown event kind" m_k_journal
mutfn exhaustive-kind "the core unknown-kind test removed" "test an_unknown_kind_is_refused_never_treated_as_a_withdrawal is missing" m_k_test
mutfn exhaustive-kind "the live unknown-kind test removed" "live-path unknown kind test is missing" m_k_live
# http-limits
mutfn http-limits "a body cap raised" "kMaxBodyBytes is 1000000, above the cap" m_l_body
mutfn http-limits "strcpy" "logs.cpp calls strcpy" m_l_strcpy
mutfn http-limits "no 501 for chunked" "parser never answers 501" m_l_501
mutfn http-limits "integer parsing without from_chars" "lacks std::from_chars" m_l_chars
mutfn http-limits "a method allowlist removed" "lacks method != \"GET\"" m_l_method
mut http-limits "the seeds may be converted to LF" "does not mark fuzz/corpus/\*\* as -text" .gitattributes $'fuzz/corpus/** -text\n' ''
mutfn http-limits "seed corpus thinned" "fuzz/corpus/http holds fewer than 4 seeds" m_l_seeds
mutfn http-limits "a fuzz target without its entry point" "has no libFuzzer entry point" m_l_entry
# observability
mutfn observability "a span declared twice" "declares svc.deposit twice" m_o_dup
mutfn observability "a line outside the grammar" "outside the manifest grammar" m_o_garbage
mutfn observability "a metric nobody emits" "svc_extra_total is declared but src/shell/metrics.cpp does not emit it" m_o_unemitted
mutfn observability "a metric name outside the grammar" "does not match svc_" m_o_badname
mutfn observability "a metric type outside the set" "not counter or gauge" m_o_type
mutfn observability "svc_build_info not declared" "svc_build_info is not declared" m_o_info
mutfn observability "a span emitted by a file that does not create it" "does not create it" m_o_emitter
mutfn observability "the exposition lost a TYPE line" "does not expose # TYPE svc_commands_total counter" m_o_type_src
# production-yaml
mutfn production-yaml "a cited test that does not exist" "has no TEST named" m_y_test
mutfn production-yaml "a cited file that does not exist" "cited test file tests/test_servers.cpp does not exist" m_y_file
mutfn production-yaml "another language" "service.language is not cpp" m_y_lang
mutfn production-yaml "a gate that is not a target" "gates.cheap is not a make target" m_y_gate
mutfn production-yaml "a driven anchor that is not there" "driven anchor nothing" m_y_driven
mutfn production-yaml "the audit decline removed" "dependency-audit decline is not recorded" m_y_decline
mutfn production-yaml "too few cited tests" "cites [0-9]+ tests, fewer than 15" m_y_cites
# test-sources
mutfn test-sources "a probe-lane test that no longer asserts the taken delta" "does not assert the lane" m_x_lane_taken
mutfn test-sources "the taken assertion commented out with //" "does not assert the lane in its body" m_x_lane_taken_line_comment
mutfn test-sources "the taken assertion commented out with /* */" "does not assert the lane in its body" m_x_lane_taken_block_comment
mutfn test-sources "the taken assertion moved into a string literal" "does not assert the lane in its body" m_x_lane_taken_string
mutfn test-sources "the answered assertion commented out" "does not assert the lane in its body" m_x_lane_answered_line_comment
green "a remark that quotes an assertion beside the real one" m_x_lane_extra_text
mutfn test-sources "a probe-lane test that no longer asserts the served delta" "does not assert the lane" m_x_lane_served
mutfn test-sources "a test that exits" "uses a process-ending" m_x_exit
mutfn test-sources "a skipped test" "uses SKIP_TEST" m_x_skip
mutfn test-sources "a duplicate test name" "TEST name a_seen_id_is_a_duplicate is declared twice" m_x_dup
mutfn test-sources "a test seeded from the machine" "not the fixed one" m_x_rd
mutfn test-sources "a generator with its own seed" "test_journal.cpp does not seed its generator" m_x_seed
mutfn test-sources "the seed can no longer be replayed" "does not print the fixed seed" m_x_envseed
mutfn test-sources "a disabled test" "uses disabled code" m_x_if0
mutfn test-sources "the suite shrank" "below 60" m_x_few
green "forbidden words in a comment and a string of a test" m_x_words
# workflow-paths
mutfn workflow-paths "a second job" "must be ONE job" m_f_job
mutfn workflow-paths "a schedule" "defines a schedule" m_f_sched
mutfn workflow-paths "push and pull_request filters differ" "filters differ" m_f_pathdiff
mutfn workflow-paths "an action not pinned by commit" "is not pinned to a 40-hex commit" m_f_unpinned
mutfn workflow-paths "a timeout above the cap" "no timeout-minutes, or one above 25" m_f_timeout
mutfn workflow-paths "a cache key that ignores image.lock" "cache key does not hash image.lock" m_f_key
mutfn workflow-paths "the job runs check-fast only" "never runs .make verify." m_f_run
mutfn workflow-paths "a secret" "uses pull_request_target or a secret" m_f_secret
mutfn workflow-paths "a write token" "token is not .permissions: contents: read." m_f_perm
mutfn workflow-paths "a cache that does not hold build" "cache does not hold build" m_f_cache
mutfn workflow-paths "no working-directory input" "cannot be called with a working-directory" m_f_call
green "path filters in another order" m_f_reorder
# gate-copy / service-name
mutfn gate-copy "the gate copy drifted" "gates/unit-check.sh differs from scripts/service-cpp-check.sh" m_g_append
mutfn gate-copy "the gate copy not executable" "gates/unit-check.sh is not executable" m_g_nox
mutfn gate-copy "a gate not executable" "gates/arch-check.py is not executable" m_g_gate_nox
mutfn service-name "a bad service name" "not the <SERVICE> slot or lower kebab-case" m_n_name
mutfn service-name "another CMake project" "CMakeLists.txt project is not" m_n_project
green "a lower kebab-case service name" m_n_kebab
# the wrapper itself, run in dry mode (it validates, then prints the docker command instead of running it)
_wrap_refuse() { local name="$1" setup="$2" want="$3" args="$4" out rc
  ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }
  fresh; "$setup" || { bad "$name: the setup did not apply"; return; }
  # shellcheck disable=SC2086
  out="$(IN_TOOLCHAIN_DRY=1 "$U/gates/in-toolchain.sh" $args clang true 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ] && grep -q -e "$want" <<<"$out"; then ok; else bad "$name: expected exit 2 and '$want', got rc $rc: $(head -c 200 <<<"$out")"; fi; }
wrap_refuse() { dispatch "wrapper $1" _wrap_refuse "$@"; }
w_build_link() { ln -s .. "$U/build"; }
w_build_file() { printf x >"$U/build"; }
w_build_outside() { mkdir "$W/elsewhere" && ln -s "$W/elsewhere" "$U/build"; }
w_src_link() { mkdir -p "$U/build" && mv "$U/src" "$W/src-moved" && ln -s "$W/src-moved" "$U/src"; }
w_fuzz_link() { mkdir -p "$U/build" && mv "$U/fuzz" "$W/fuzz-moved" && ln -s "$W/fuzz-moved" "$U/fuzz"; }
wrap_refuse "refuses a build symlink to the parent" w_build_link "build/ must be a real directory" ""
wrap_refuse "refuses a build symlink outside the unit" w_build_outside "build/ must be a real directory" ""
wrap_refuse "refuses a build that is a file" w_build_file "build/ must be a real directory" ""
wrap_refuse "refuses a src symlink in fix mode" w_src_link "src/ must be a real directory" "--fix"
wrap_refuse "refuses a fuzz symlink in fix mode" w_fuzz_link "fuzz/ must be a real directory" "--fix"
_wrap_env() { ctl control _runctl || { bad "wrapper env: the unmutated control is not green"; return; }
  fresh; local out rc; out="$(IN_TOOLCHAIN_FIX=1 IN_TOOLCHAIN_DRY=1 "$U/gates/in-toolchain.sh" clang true 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ] && grep -q 'IN_TOOLCHAIN_FIX is not read' <<<"$out"; then ok; else bad "wrapper env: an exported IN_TOOLCHAIN_FIX was not refused (rc $rc)"; fi; }
dispatch "wrapper refuses an exported IN_TOOLCHAIN_FIX" _wrap_env
_wrap_green() { ctl control _runctl || { bad "wrapper green: the unmutated control is not green"; return; }
  fresh; local gate fix
  gate="$(IN_TOOLCHAIN_DRY=1 "$U/gates/in-toolchain.sh" clang true 2>&1)"; fix="$(IN_TOOLCHAIN_DRY=1 "$U/gates/in-toolchain.sh" --fix clang true 2>&1)"
  if grep -q -e ':/work:ro' <<<"$gate" && grep -q -e '/work/build' <<<"$gate" && ! grep -q -e '/work/src' -e '/work/tests' -e '/work/fuzz' <<<"$gate" && grep -q '/work/src' <<<"$fix" && ! grep -q -e 'gates:/work' <<<"$fix"; then ok
  else bad "wrapper green: gate mode must mount the unit read-only plus build/, fix mode add only src, tests, fuzz: $(head -c 300 <<<"$gate")"; fi; }
dispatch "wrapper green gate mode is read-only, fix mode adds only the sources" _wrap_green

# manifest (only in the module tree: an assembled repository has no module.json)
m_manifest_setup() { local m="$W/m/service-cpp"; rm -rf "${W:?}/m"; mkdir -p "$m/scripts"; cp "$MOD/module.json" "$m/module.json"; cp "$CHECK" "$m/scripts/service-cpp-check.sh"; cp -R "$U" "$m/template"; }
_manifest() { local rule="$1" name="$2" msg="$3" old="$4" new="$5" out m="$W/m/service-cpp"
  ctl control _runctl || { bad "$name: the unmutated control is not green"; return; }
  fresh; m_manifest_setup
  if [ -n "$old" ]; then
    python3 -I -B -c '
import sys
p, old, new = sys.argv[1:4]; s = open(p).read(); assert s.count(old) == 1, "anchor count %d" % s.count(old); open(p, "w").write(s.replace(old, new, 1))' "$m/module.json" "$old" "$new" || { bad "$name: mutation did not apply"; return; }
  fi
  out="$(timeout 60 "$m/scripts/service-cpp-check.sh" --manifest "$m/template" 2>&1 || true)"
  if [ -z "$rule" ]; then if [ "$out" = "service-cpp-check: ok" ]; then ok; else bad "$name: the manifest control went red: $(head -c 300 <<<"$out")"; fi
  else _verdict "$rule" "$name" "$msg" "$out"; fi; }
manifest() { dispatch "manifest $1" _manifest "$@"; }
if [ "$MANI" = 1 ]; then
  manifest "" "control: module.json agrees with the template" "" "" ""
  manifest manifest "id is not the directory" "id .* is not the directory name" '"id": "service-cpp"' '"id": "service-x"'
  manifest manifest "another language" "unit.language is not cpp" '"language": "cpp"' '"language": "kotlin"'
  manifest manifest "a placement glob removed" "src/core/event.cpp matches no placement glob" $'    "src/**": "unit",\n' ''
  manifest manifest "an exclude removed" "does not exclude" '"**/build/**",' ''
  manifest manifest "a bad placement zone" "has zone" '"CMakeLists.txt": "unit"' '"CMakeLists.txt": "nowhere"'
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
  chmod +x "$c"; mkdir -p "$W/crashmod/scripts"; cp "$c" "$W/crashmod/scripts/service-cpp-check.sh"; cp -R "$U" "$W/crashmod/template"
  out="$(timeout 60 "$W/crashmod/scripts/service-cpp-check.sh" "$W/crashmod/template" 2>&1 || true)"
  if grep -q Traceback <<<"$out"; then bad "crash: a rule crash printed a traceback"; return; fi
  if grep -q '^FAIL files: internal error: ValueError' <<<"$out" && grep -q '^FAIL self-count: rule files did not run to its end' <<<"$out"; then ok; else bad "crash: a crashing rule is not one named finding plus self-count: $(head -c 300 <<<"$out")"; fi; }
dispatch "crash a crashing rule is a named finding" _crash
# the check executes nothing of the unit: a unit file that would leave a mark if run stays unrun
_noexec() {
  ctl control _runctl || { bad "noexec: the unmutated control is not green"; return; }
  fresh; printf '#!/bin/sh\ntouch "%s/EXECUTED"\n' "$W" >"$U/gates/arch-check.py"; printf 'touch "%s/EXECUTED2"\n' "$W" >>"$U/gates/hardening-check.py"; printf 'touch "%s/EXECUTED3"\n' "$W" >>"$U/gates/sbom.py"
  chmod +x "$U/gates/arch-check.py"; timeout 60 "$CHECK" "$U" >/dev/null 2>&1 || true
  if [ -e "$W/EXECUTED" ] || [ -e "$W/EXECUTED2" ] || [ -e "$W/EXECUTED3" ]; then bad "noexec: the check ran a file of the unit it judges"; else ok; fi; }
dispatch "noexec the check executes no file of the unit" _noexec

# --only RULE reports that rule alone; an unknown rule and an unknown flag are exit 2, never a silent green
_only() {
  ctl control _runctl || { bad "only: the unmutated control is not green"; return; }
  fresh; py .gitignore 's = s.replace("build/\n", "", 1)' && py image.lock 's = s.replace("CLANG_VERSION=21.1.8", "CLANG_VERSION=x", 1)' || { bad "only: mutation did not apply"; return; }
  local out; out="$("$CHECK" --only gitignore "$U" 2>&1)"
  if grep -q '^FAIL gitignore:' <<<"$out" && ! grep -q '^FAIL image-digest:' <<<"$out"; then ok; else bad "--only gitignore did not isolate its rule: $(head -c 200 <<<"$out")"; fi; }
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
    grep -Eq "^[[:space:]]*(mut|mutfn|manifest) \"?$r\"? " "$HERE/service-cpp-selftest-core.sh" || missing="$missing $r"
  done
  if [ -z "$missing" ]; then ok; else bad "rules with no mutation case:$missing"; fi; }
dispatch "rules every rule has a mutation case" _rule_coverage
# the module's gate copy is the check itself
_copy() { if cmp -s "$CHECK" "$TPL/gates/unit-check.sh"; then ok; else bad "gates/unit-check.sh is not byte-identical to scripts/service-cpp-check.sh"; fi; }
[ "$MANI" = 1 ] && [ -z "${SELFTEST_CHECK:-}" ] && dispatch "copy gates/unit-check.sh is the check" _copy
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

# ownership: the parts' table must be the union of the rules the cases run, one owner each. SELFTEST_OWNERSHIP_ONLY runs the check alone on a
# mutated copy of this file; every mutation must APPLY (the copy differs) and turn the verdict RED with its own message, the control stays green.
# The whole case is ONE ok (every dispatch is exactly one).
_ownership() {
  local me="$HERE/service-cpp-selftest-core.sh" errs="" d o rc name want sedx i=0
  while IFS='|' read -r name want sedx; do
    i=$((i + 1)); d="$W/own.$i"; mkdir -p "$d"
    if [ -n "$sedx" ]; then sed -e "$sedx" "$me" >"$d/service-cpp-selftest-core.sh"; cmp -s "$me" "$d/service-cpp-selftest-core.sh" && { errs="$errs [$name: the mutation did not apply]"; continue; }
    else cp "$me" "$d/service-cpp-selftest-core.sh"; fi
    o="$(SELFTEST_OWNERSHIP_ONLY=1 bash "$d/service-cpp-selftest-core.sh" 2>&1)"; rc=$?
    if [ -z "$want" ]; then { [ "$rc" -eq 0 ] && grep -qx "ownership: ok" <<<"$o"; } || errs="$errs [control is not green: $o]"
    else { [ "$rc" -ne 0 ] && grep -q "FAIL ownership: .*$want" <<<"$(tr '\n' ' ' <<<"$o")"; } || errs="$errs [$name stayed green or lost its message ($want): $o]"; fi
  done <<'OWN'
control||
a rule dropped from the table|owned by no part: .*zones|/^#own zones b$/d
a rule owned by two parts|owned twice: .*zones|/^#own zones b$/p
a row for a rule no case runs|owned but run by no case: .*no-such-rule|s/^#own zones b$/#own no-such-rule a/
a rule of part a dropped from the table|owned by no part: .*endpoints|/^#own endpoints a$/d
OWN
  if [ -z "$errs" ]; then ok; else bad "ownership:$errs"; fi
}
dispatch "ownership the parts' table and the rules the cases run agree, one owner each" _ownership
flush_jobs
if [ "${SELFTEST_PLANT:-}" = late ]; then dispatch "planted late case" _planted_late; fi
if [ -n "$CNT" ]; then echo "would run: $((JN + 1)) ok"; exit 0; fi

# the temp root stays small: no case may copy a cache or a build output (the largest job's scratch, measured before it was removed, and the fixture)
read -r fixkb _ < <(du -sk "$FIX"); [ "$fixkb" -gt "$MAXKB" ] && MAXKB=$fixkb
[ "$MAXKB" -lt 51200 ] && ok || bad "selftest scratch is ${MAXKB} KB (limit 51200): a case copied a cache or build output"
# the count the hook announces is the count the run made: every dispatch is exactly one ok
if [ -z "${SELFTEST_ONLY:-}" ] && [ "$((pass + failed))" -ne "$((JN + 1))" ]; then failed=$((failed + 1)); echo "FAIL harness: $((pass + failed - 1)) cases counted, $((JN + 1)) dispatched (the count-only hook would lie)"; fi
# every case launched must have been collected: the queue is drained to its end (a case launched after the last flush_jobs is named, never counted)
_late=""; for ((_q = QP; _q < ${#QK[@]}; _q++)); do [ "${QK[_q]}" != J ] || _late="$_late '${JDESC[${QV[_q]}]}'"; done
if [ -n "$_late" ]; then failed=$((failed + 1)); echo "FAIL harness: cases launched after the last collection are never counted:$_late"; fi
echo "service-cpp-selftest: $pass ok, $failed failed"
[ "$failed" -eq 0 ]
