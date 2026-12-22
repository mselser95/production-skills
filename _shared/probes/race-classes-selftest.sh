#!/usr/bin/env bash
# race-classes-selftest.sh -- two intermittent-test race classes, swept statically over the whole repo, each rule shown RED.
#
# provenance: candidate
# ttl: 2027-03-01
# (A candidate: it pins the sweep's own rules, which no ratified clause covers yet.)
#
# GITMAINT   `git init` / `git clone` (also `git -C d init`, python ["git","init"]) in a script with no maintenance-off marker
#            (`maintenance.auto`, or the eval helper gitenv/with_nomaint/NOMAINT). git detaches `maintenance run --auto`
#            after commits and clones; in a temp repo that a test copies/hashes/deletes, the detached process creates and
#            removes objects/maintenance.lock mid-walk and the copy or rm raises (2026-12-14: grade_ops).
# SHAREDGLOB a glob whose root is the shared temp dir (`/tmp/x*`, `${TMPDIR:-/tmp}/x*`, `$TMPDIR/*`, python glob over
#            gettempdir()) outside a pid-scoped (`$$`) name or a script that exported its own private TMPDIR: it can pick up a
#            CONCURRENT run's files (2026-12-14: ops-result.*).
# The sweep is _shared/probes/race-classes-scan.py over the repo with _shared/probes/race-classes-allowlist.txt (true
# exceptions, each with a reason; a row that excuses nothing is a FAIL). Then every rule is shown RED on a fixture, and a
# mutation of a real clean script (marker line deleted) must turn the sweep RED.
#
# Summary line: `race-classes-selftest: N ok, M failed` (exit 0 iff M is 0).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${RACE_ROOT:-$(cd "$here/../.." && pwd)}"
scan="$here/race-classes-scan.py"
allow="$here/race-classes-allowlist.txt"
T="$(mktemp -d "${TMPDIR:-/tmp}/race-classes.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
S() { python3 -I -B "$scan" "$@"; }
# Fixture text is assembled from pieces, so this file does not itself contain the patterns it detects.
GI="git ini""t"; GC="git clon""e"; MARK="maintenance"".auto"
fx() { local d="$T/$1"; rm -rf "$d"; mkdir -p "$d"; printf '%s\n' "$2" > "$d/$3"; echo "$d"; }
red() { local name="$1" rule="$2" d="$3" out; out="$(S "$d" 2>&1)"; if [[ $? == 1 && $out == *"$rule"* ]]; then pass "RED   $name"; else fail "RED   $name" "got: ${out:-clean}"; fi; }
green() { local name="$1" d="$2" out; out="$(S "$d" 2>&1)"; if [[ $? == 0 ]]; then pass "clean $name"; else fail "clean $name" "$out"; fi; }

# 1. the repo itself
out="$(S "$root" "$allow" 2>&1)"; rc=$?
if [[ $rc == 0 ]]; then pass "repo sweep clean (GITMAINT + SHAREDGLOB, allowlist non-stale)"; else fail "repo sweep" "$out"; fi

# 2. GITMAINT fixtures
red "sh: $GI without the marker" GITMAINT "$(fx g1 "( cd \"\$d\" && $GI -q . && git add -A )" a.sh)"
red "sh: git -C d init" GITMAINT "$(fx g2 "git -C \"\$d\" ini""t -q" a.sh)"
red "sh: $GC" GITMAINT "$(fx g3 "$GC -q \"\$up\" \"\$c\"" a.sh)"
red "sh: env-prefixed $GI" GITMAINT "$(fx g4 "GIT_CONFIG_GLOBAL=/dev/null $GI -q ." a.sh)"
red "py: [\"git\",\"init\"]" GITMAINT "$(fx g5 'subprocess.run(["git", "ini''t", "-q", d])' a.py)"
red "py: [\"git\",\"-C\",d,\"clone\"]" GITMAINT "$(fx g6 'sh(["git", "-C", d, "clon''e", u])' a.py)"
green "sh: $GI WITH export marker" "$(fx g7 "export GIT_CONFIG_KEY_0=$MARK
$GI -q ." a.sh)"
green "sh: $GI WITH git config marker" "$(fx g8 "$GI -q . && git config $MARK false" a.sh)"
green "py: via the gitenv helper" "$(fx g9 'env = gitenv.with_nomaint(); subprocess.run(["git", "ini''t"], env=env)' a.py)"
green "comment and prose mentions are not creations" "$(fx g10 "# $GI here
echo 'run \`$GI\` first'" a.sh)"
green "git initial-commit words are not git init" "$(fx g11 "git commit -m 'git initial'; git cloned" a.sh)"
# a marker in a COMMENT does not count
red "a marker only in a comment" GITMAINT "$(fx g12 "# $MARK false
$GI -q ." a.sh)"

# 3. SHAREDGLOB fixtures
red "sh: \${TMPDIR:-/tmp}/prefix.*" SHAREDGLOB "$(fx s1 'for f in "${TMPDIR:-/tmp}"/ops-result.*; do :; done' a.sh)"
red "sh: /tmp/prefix*" SHAREDGLOB "$(fx s2 'rm -rf /tmp/run-*' a.sh)"
red "sh: \$TMPDIR/*" SHAREDGLOB "$(fx s3 'ls $TMPDIR/*' a.sh)"
red "sh: \${TMPDIR}/x?" SHAREDGLOB "$(fx s4 'ls ${TMPDIR}/x?' a.sh)"
red "py: glob over gettempdir()" SHAREDGLOB "$(fx s5 'glob.glob(os.path.join(tempfile.gettempdir(), "ops-result.*"))' a.py)"
green "sh: glob under the run's own mktemp dir" "$(fx s6 'for f in "$tmp"/ops-result.*; do :; done' a.sh)"
green "sh: pid-scoped name" "$(fx s7 'cat "${TMPDIR:-/tmp}"/jobslive-$$-w*.log' a.sh)"
green "sh: a dir named tmp inside the run's dir" "$(fx s8 'for d in "$S"/tmp/itrain-*; do :; done' a.sh)"
green "sh: glob after the script exported its own TMPDIR" "$(fx s9 'mkdir -p "$t/r"; export TMPDIR="$t/r"
ls "${TMPDIR:-/tmp}"/tmp*' a.sh)"
red "sh: /tmp glob BEFORE any private TMPDIR is not excused by a later export" SHAREDGLOB "$(fx s10 'ls /tmp/x*
export TMPDIR=/x' a.sh)"

# 3b. POOLPID fixtures (a `$$`-named file in a script that runs background-subshell jobs)
PP='$$'
POOL='( job ) &'
red "sh: >file.\$\$ in a pooled script" POOLPID "$(fx p1 "$POOL
fn >\"\$d.out.$PP\" 2>/dev/null; mv \"\$d.out.$PP\" \"\$d.out\"" a.sh)"
red "sh: tmp=\$d/.e.\$\$ assignment in a pooled script" POOLPID "$(fx p2 "$POOL
  tmp=\$cdir/.e.$PP" a.sh)"
green "sh: mktemp per call" "$(fx p3 "$POOL
to=\$(mktemp \"\$d.out.XXXXXX\"); fn >\"\$to\"" a.sh)"
green "sh: BASHPID in the name" "$(fx p4 "$POOL
fn >\"\$d.out.\${BASHPID}\"; me=\${BASHPID:-$PP}" a.sh)"
green "sh: \$\$ file in a script with no pooled jobs" "$(fx p5 "fn >\"\$d.out.$PP\"" a.sh)"
green "sh: \$\$ inside a quoted string is data" "$(fx p6 "$POOL
mut 'x >/dev/null' 'proj=\"p-$PP\"'" a.sh)"

# 3c. the REAL race, forced: two pooled jobs asking step_cached for one key while its answer is slow. `$$` is the parent's pid in both, so
# they shared one temp file and each saw the other's truncation (monorepo-root-ci part a, 2026-12-16: empty script, exit 1, no output).
# The function text is read from the script itself.
repro() { local src="$1" w="$T/repro.$2"; rm -rf "$w"; mkdir -p "$w/m"; echo "wf: x" > "$w/m/wf.yml"
  ( export SCD="$w/sc" WF=wf.yml; mkdir -p "$SCD"
    sc=step_cached; eval "$(awk '/^step_cached\(\)/{p=1} p{print} p&&/; }$/{exit}' "$src")"
    # the interleaving waits on marker files bounded by a 30 s wall-clock deadline (never an iteration count: under load a count runs out before the other job starts)
    waitf() { local dl=$(( $(date +%s) + 30 )); until [[ -e "$1" ]] || (( $(date +%s) >= dl )); do :; done; }
    # mv is held until B's answer function has started (B has opened its temp file): A has written its answer and not yet committed it when B (no verdict yet) truncates the shared name
    mv() { : > "$w/atmv"; waitf "$w/bstart"; command mv "$@"; }
    slow() { if [[ -e "$w/started" ]]; then : > "$w/bstart"; waitf "$w/adone"; else : > "$w/started"; fi; echo answer; }
    one() { "$sc" slow "$w/m" j n >"$w/$1.out" 2>/dev/null; [[ $1 != A ]] || : > "$w/adone"; }
    one A & waitf "$w/atmv"; one B & wait ) 2>/dev/null
  [[ "$(cat "$w/A.out" 2>/dev/null)" == answer && "$(cat "$w/B.out" 2>/dev/null)" == answer ]]; }
tgt="$root/scripts/tests/monorepo-root-ci-selftest.sh"
if [[ -f "$tgt" ]] && grep -q '^step_cached()' "$tgt"; then
  if repro "$tgt" real; then pass "step_cached: two racing jobs on one key both get the whole answer"; else fail "step_cached race" "a racing job saw a truncated or empty answer"; fi
  sed 's/mktemp "\$d.out.XXXXXX"/echo "$d.out.$$"/; s/mktemp "\$d.rc.XXXXXX"/echo "$d.rc.$$"/' "$tgt" > "$T/prefix.sh"
  _b=$bad
  if grep -q 'echo "\$d.out.\$\$"' "$T/prefix.sh" && ! repro "$T/prefix.sh" mut; then pass "RED   step_cached with the shared \$\$ name loses the answer"; else fail "RED   step_cached mutation did not reproduce the race"; fi
  if (( bad == _b )); then echo "MUTATION-RED: step_cached shared pid temp name"; fi
else
  fail "step_cached repro: monorepo-root-ci-selftest.sh has no step_cached"
fi

# 4. allowlist semantics
d="$(fx a1 'rm -rf /tmp/run-*' a.sh)"
printf '%s\n' 'SHAREDGLOB | a.sh | /tmp/run- | fixture: text only' > "$T/al.ok"
S "$d" "$T/al.ok" >/dev/null 2>&1 && pass "allowlist row with a reason excuses its hit" || fail "allowlist row excuses"
printf '%s\n' 'SHAREDGLOB | a.sh | /tmp/run- |' > "$T/al.noreason"
S "$d" "$T/al.noreason" >/dev/null 2>&1; [[ $? != 0 ]] && pass "RED   allowlist row WITHOUT a reason is refused" || fail "reasonless allowlist row accepted"
printf '%s\n' 'SHAREDGLOB | a.sh | /tmp/gone- | fixture: stale' > "$T/al.stale"
out="$(S "$(fx a2 'echo hi' a.sh)" "$T/al.stale" 2>&1)"; [[ $? == 1 && $out == *STALE* ]] && pass "RED   stale allowlist row" || fail "stale allowlist row accepted" "$out"
printf '%s\n' 'GITMAINT | a.sh | /tmp/run- | wrong rule' > "$T/al.rule"
S "$d" "$T/al.rule" >/dev/null 2>&1; [[ $? == 1 ]] && pass "RED   allowlist row of another rule does not excuse" || fail "rule-mismatched row excused a hit"

# 5. mutation of a REAL clean script: copy it, delete its marker line, the sweep must go RED
real=""
for c in scripts/tests/doctor-selftest.sh scripts/tests/run-once-selftest.sh; do [[ -f "$root/$c" ]] && real="$c" && break; done
if [[ -n "$real" ]]; then
  m="$T/mut"; mkdir -p "$m/$(dirname "$real")"; grep -v "$MARK" "$root/$real" > "$m/$real"
  _b=$bad
  if grep -q "$GI\|git -C [^ ]* ini""t" "$m/$real"; then red "mutation: $real minus its marker line" GITMAINT "$m"; else fail "mutation fixture has no repo creation" "$real"; fi
  if (( bad == _b )); then echo "MUTATION-RED: marker line removed from real script"; fi
  mkdir -p "$T/orig/$(dirname "$real")"; cp "$root/$real" "$T/orig/$real"; green "unmutated $real" "$T/orig"
else
  fail "mutation: no real script to mutate"
fi

echo "race-classes-selftest: $ok ok, $bad failed"
[[ $bad == 0 ]]
