#!/usr/bin/env bash
# host-live-smoke-selftest.sh -- hermetic proof of scripts/host-live-smoke.sh with a fake host adapter dir and
# PATH-shadowed fake claude/codex binaries (no real CLI, no network, no model). SMOKE=<path> runs another copy
# (mutation proofs: --mutants runs one mutant per rule and requires RED). Final line: "<N> ok".
# derived-from: the host-live-smoke.sh header -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here="${HLS_HERE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"   # HLS_HERE: a mutant run from the scratch dir still reads the real repo
smoke="${SMOKE:-$here/scripts/host-live-smoke.sh}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/hls-selftest.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

if [[ "${1:-}" == --mutants ]]; then
  self="$here/scripts/tests/host-live-smoke-selftest.sh"; n=0; bad=0
  # every mutant is written under $tmp (removed by the EXIT trap, also on INT/TERM), NEVER into the repo tree
  trap 'exit 130' INT; trap 'exit 143' TERM
  mdir="$tmp/mut"; mkdir -p "$mdir/benchmarks" "$mdir/scripts/tests"; cp -R "$here/benchmarks/eval" "$mdir/benchmarks/eval"
  guard_before="$(git -C "$here" status --porcelain --ignored -- scripts benchmarks 2>/dev/null | sort | shasum)"
  . "$here/scripts/mutant-shard.sh" # MUTANT_SHARD=i/n runs a slice of the mutants below
  mut() { # name, sed-expr
    mutant_shard_take "$1" || return 0
    cp "$smoke" "$tmp/m.sh"; sed -i.bak -E "$2" "$tmp/m.sh"; rm -f "$tmp/m.sh.bak"
    if cmp -s "$smoke" "$tmp/m.sh"; then echo "FAIL mutant $1: sed changed nothing"; bad=$((bad+1)); return; fi
    cp "$tmp/m.sh" "$mdir/scripts/.hls-mutant.sh"
    _n0=$n
    if SMOKE="$mdir/scripts/.hls-mutant.sh" bash "$self" >/dev/null 2>&1; then echo "FAIL mutant $1 survived (GREEN)"; bad=$((bad+1)); else echo "ok   mutant $1 RED"; n=$((n+1)); fi
    if [ "$n" -gt "$_n0" ]; then echo "MUTATION-RED: $1"; fi
    rm -f "$mdir/scripts/.hls-mutant.sh"
  }
  mut refusal       's/"\$\{SMOKE_LIVE:-\}" != 1/"${SMOKE_LIVE:-}" == 2/'
  mut refusal-code  's/refusing to run: set SMOKE_LIVE=1 \(this makes a paid, real \$host call\)" >&2; exit 3/x" >\&2; exit 4/'
  mut badhost       's/\(want claude or codex\)" >&2; exit 2/(x)" >\&2; exit 0/'
  mut extra-args    's/extra=1; shift/shift/'
  mut real-home     's/HOME="\$home" CLAUDE_CONFIG_DIR="\$home\/.claude" CODEX_HOME="\$home\/.codex" bash/bash/'
  mut argv          's/"\$tmp\/prompt.txt" "\$ans" "\$usage" "" 1 read-only/"$tmp\/prompt.txt" "$ans" "$usage" "" 1 workspace-write/'
  mut detect        's/if \[\[ -s "\$ans" \]\] && grep -Fq/if [[ -s "$ans" ]] || grep -Fq/'
  mut evidence      's/echo "agent-reachable: \$reach"/echo "skill: $loaded"/'
  mut host-loaded   's/not proven \(installed/proven (installed/'
  mut install-scrub 's/\| scrub >&2; exit 1/>\&2; exit 1/'
  mut email         's/"<email>"/"<e>"/'
  mut user-bound    's/\(\?<!\[A-Za-z0-9\._-\]\)//g'
  mut redact        's/\(sk-\|ghp_/(NOPE-|ghp_/'
  mut hosts-override 's|^hosts_dir="\$here/benchmarks/eval/hosts"|hosts_dir="${SMOKE_HOSTS_DIR:-$here/benchmarks/eval/hosts}"|'
  mut install-override 's|bash "\$here/install.sh"|bash "${SMOKE_INSTALL_SH:-$here/install.sh}"|'
  mut live-exact    's/"\$\{SMOKE_LIVE:-\}" != 1/-z "${SMOKE_LIVE:-}"/'
  mut n2-in-prompt  's/if grep -Fq "\$n2" "\$tmp\/prompt.txt"; then/echo "AGENT-NONCE:$n2" >> "$tmp\/prompt.txt"; if false; then/'
  mut any-nonce     's/grep -Fq "AGENT-NONCE:\$n2" "\$ans"/grep -Fq "AGENT-NONCE:" "$ans"/'
  mut version-home  's/version="\$\(HOME="\$home" CLAUDE_CONFIG_DIR="\$home\/.claude" CODEX_HOME="\$home\/.codex" /version="$(/'
  mut sandbox-unset 's/^unset EVAL_NO_SANDBOX EVAL_CLAUDE_NO_SANDBOX/:/'
  mut err-map       's/78\) errc=auth/78) errc=host/'
  mut scrub-tail    's/\| scrub \| tr/| tr/'
  mut exitcode      's/\[\[ \$rc -eq 0 && \$reach == yes \]\] && exit 0/[[ $reach == yes ]] \&\& exit 0/'
  mut diag-direct   's/diag="answered-directly"/diag="reachable"/'
  mut diag-nofile   's/else diag="no-file-access"/else diag="answered-directly"/'
  mut diag-empty    's/diag="empty-answer"/diag="no-file-access"/'
  mut diag-host     's/diag="host-error"/diag="empty-answer"/'
  mut nonce-scrub  's/s\/\$n2\/<NONCE>\/g/s\/QQQ\/<NONCE>\/g/g'
  mut head40        's/head -n 40 "\$ans"/head -n 41 "$ans"/'
  mut smoke-flag    's/"" --smoke-dispatch "\$home\/tools.txt"//'
  mut token-flag    's/grep -Fq "\$nonce" "\$ans" && has_token=yes/grep -Fq "AGENT" "$ans" \&\& has_token=yes/'
  mutad() { # name, host, sed-expr: a mutant of the REAL adapter, kept beside the real ones (they source ../lib)
    mutant_shard_take "$1" || return 0
    local m="$mdir/benchmarks/eval/hosts/.hls-mut-$2.sh"
    cp "$here/benchmarks/eval/hosts/$2.sh" "$m"; sed -i.bak -E "$3" "$m"; rm -f "$m.bak"
    if cmp -s "$here/benchmarks/eval/hosts/$2.sh" "$m"; then echo "FAIL mutant $1: sed changed nothing"; bad=$((bad+1)); rm -f "$m"; return; fi
    _n0=$n
    if env "ADAPTER_${2^^}=$m" bash "$self" >/dev/null 2>&1; then echo "FAIL mutant $1 survived (GREEN)"; bad=$((bad+1)); else echo "ok   mutant $1 RED"; n=$((n+1)); fi
    if [ "$n" -gt "$_n0" ]; then echo "MUTATION-RED: $1"; fi
    rm -f "$m"
  }
  mut dispatch-required   's/yes\) diag="reachable" ;; no\) diag="answered-without-dispatch" ;; \*\)/*) diag="reachable" ;; no) diag="answered-without-dispatch" ;; zz)/'
  mut dispatch-exit       's/\$loaded == yes && \$dispatch == yes/$loaded == yes/'
  mut dispatch-unknown-ok 's/\|\| dispatch=unknown$/|| dispatch=yes/'
  mut dispatch-line       '/echo "dispatch-observed: \$dispatch"/d'
  mut match-claude        's/hit = any\(n.get\("type"\) == "tool_use"/hit = True or any(n.get("type") == "tool_use"/'
  mut match-codex         's/if any\("prod-scout" in nm\(i\) for i in col\)/if col or any("prod-scout" in nm(i) for i in col)/'
  mut match-unknown       's/print\("yes" if hit else \("no" if seen else "unknown"\)\)/print("yes" if hit else "no")/'
  mut exact-count         "s/^  printf '%s\\\\n' \"\\\$ahead\"/&\\n  echo \"trailer: x\"/"
  mutad stream-fallback-claude claude 's/fmt=\(--output-format stream-json --verbose\);/fmt=(--output-format json);/'
  mutad result-extract-claude  claude 's/o.get\("type"\)=="result"/o.get("type")=="resultx"/'
  mut e2e-record-path     's/\$home\/tools.txt/$tmp\/tools.txt/g'
  mut match-claude-name   's/n\["input"\].get\("subagent_type"\) == "prod-scout"/"prod-scout" in json.dumps(n["input"])/'
  mut match-codex-unnamed 's/elif col: print\("unknown"\)/elif col: print("yes")/'
  mutad events-uncond-claude claude 's/if \[\[ -n "\$smoke_rec" && -f "\$cap" \]\]; then/if [[ -f "$cap" ]]; then/'
  mutad events-uncond-codex  codex  's/\[\[ -n "\$smoke_rec" && -f "\$raw" \]\] && cat/[[ -f "$raw" ]] \&\& cat/'
  mutself() { mutant_shard_take "$1" || return 0; local m="$mdir/scripts/tests/.hls-mut-selftest.sh"; cp "$self" "$m"; sed -i.bak -E "$2" "$m"; rm -f "$m.bak"
    if cmp -s "$self" "$m"; then echo "FAIL mutant $1: sed changed nothing"; bad=$((bad+1)); rm -f "$m"; return; fi
    if HLS_HERE="$here" bash "$m" >/dev/null 2>&1; then echo "FAIL mutant $1 survived (GREEN)"; bad=$((bad+1)); else echo "ok   mutant $1 RED"; n=$((n+1)); fi; rm -f "$m"; }
  _n0=$n
  mutself mutants-in-repo 's/^  mdir="\$tmp\/mut"; mkdir -p "\$mdir\/benchmarks" "\$mdir\/scripts\/tests"; cp -R "\$here\/benchmarks\/eval" "\$mdir\/benchmarks\/eval"/  mdir="$here"/'
  if [ "$n" -gt "$_n0" ]; then echo "MUTATION-RED: mutants-in-repo"; fi
  _n0=$n
  mutself guard-removed   's/^guard\(\) \{ local x r;/guard() { return 0; local x r;/'
  if [ "$n" -gt "$_n0" ]; then echo "MUTATION-RED: guard-removed"; fi
  _n0=$n
  mutself homebrew-on-path 's/^gpath\(\) \{ echo "\$1:\$sbin/gpath() { echo "$1:\/opt\/homebrew\/bin:$sbin/'
  if [ "$n" -gt "$_n0" ]; then echo "MUTATION-RED: homebrew-on-path"; fi
  mut dispatch-key-chars 's/re\.sub\(r"\[\^A-Za-z0-9_\.-\]", "\?", s\(v\)\)\[:40\]/s(v)[:40]/'
  mut dispatch-key-cap 's/(re\.sub\(r"\[\^A-Za-z0-9_\.-\]", "\?", s\(v\)\))\[:40\]/\1/'
  mut dispatch-line-cap 's/\)\[:300\] or "tool_use=none"/) or "tool_use=none"/; s/(items 2>\/dev\/null \| tr -d .\\n. \| )cut -c1-300/\1cat/'
  mut dispatch-items-line '/echo "dispatch-items: \$ditems"/d'
  mutad ws-refusal-claude claude 's/ && "\$mode" == read-only \]\] \|\| \{ echo "claude.sh: --smoke-dispatch needs/ ]] || { echo "claude.sh: --smoke-dispatch needs/'
  mutad ws-refusal-codex  codex  's/ && "\$mode" == read-only \]\] \|\| \{ echo "codex.sh: --smoke-dispatch needs/ ]] || { echo "codex.sh: --smoke-dispatch needs/'
  mutad rec-validation-claude claude 's/"\$home"\)" == ok \]\] \|\|/"$home")" != zz ]] ||/'
  mutad rec-validation-codex  codex  's/"\$home"\)" == ok \]\] \|\|/"$home")" != zz ]] ||/'
  mutad rec-symlink-claude claude 's/not os.path.islink\(r\) and //'
  mutad events-copy-claude claude 's/cat "\$cap" > "\$smoke_rec.events"/:/'
  mutad events-copy-codex  codex  's/ && cat "\$raw" > "\$smoke_rec.events"//'
  [[ "$(git -C "$here" status --porcelain --ignored -- scripts benchmarks 2>/dev/null | sort | shasum)" == "$guard_before" ]] && { echo "ok   no mutant run wrote under the repo tree"; n=$((n+1)); } || { echo "FAIL a mutant run changed the repo tree (scripts/ benchmarks/)"; bad=$((bad+1)); }
  echo "$n mutants RED, $bad bad"; [[ $bad -eq 0 ]]; exit $?
fi

ok=0; bad=0
pass() { ok=$((ok+1)); echo "ok   $1"; }
fail() { bad=$((bad+1)); echo "FAIL $1${2:+ -- $2}"; }
# default run: prove ONE mutant (refusal-code, the same sed as --mutants) on the refusal case ALONE (the full suite runs a slow parallel batch first): the
# unmutated smoke must refuse without SMOKE_LIVE (exit 3, naming it), the mutant must NOT; a mutant that still refuses fails the suite
dm="$tmp/defmut"; mkdir -p "$dm/scripts"
sed -E 's/refusing to run: set SMOKE_LIVE=1 \(this makes a paid, real \$host call\)" >&2; exit 3/x" >\&2; exit 4/' "$smoke" > "$dm/scripts/host-live-smoke.sh"
if cmp -s "$smoke" "$dm/scripts/host-live-smoke.sh"; then echo "FAIL: default-run mutant refusal-code: sed changed nothing"; exit 1; fi
defrefuse() { env -u SMOKE_LIVE bash "$1" --host claude --out "$dm/ev" >"$dm/out" 2>&1; echo $?; }
[[ "$(defrefuse "$smoke")" == 3 ]] && grep -q SMOKE_LIVE "$dm/out" || { echo "FAIL: default-run control: the unmutated smoke does not refuse with exit 3 naming SMOKE_LIVE"; exit 1; }
[[ "$(defrefuse "$dm/scripts/host-live-smoke.sh")" == 3 ]] && { echo "FAIL: default-run mutant refusal-code not caught"; exit 1; }
echo "MUTATION-RED: refusal-code"
fakehosts="$tmp/hosts"; fakebin="$tmp/bin"; mkdir -p "$fakehosts" "$fakebin"
# PATH for every case that sets the live gate: the fakes dir + a private bin dir of symlinks to exactly the tools the scripts need. NO system or user
# dir (/usr/bin, /opt/homebrew/bin, ...) is on it, so a missing fake can never resolve to a real claude/codex.
sbin="$tmp/sbin"; mkdir -p "$sbin"
for t in bash sh env cat grep egrep sed awk mktemp od tr head tail cut date dirname basename ls cp mv rm rmdir mkdir chmod ln python3 git uname wc sort uniq find cmp diff sleep true false id readlink realpath tee xargs stat touch seq mkfifo kill expr timeout cksum shasum sha256sum hostname whoami pwd install nohup perl tac; do
  p="$(command -v "$t" 2>/dev/null)"; [[ -n "$p" && -x "$p" && "$p" == /* ]] && ln -sf "$p" "$sbin/$t"
done
gpath() { echo "$1:$sbin${EXTRA_PATH:+:$EXTRA_PATH}"; }   # <fakes-dir> -> PATH (EXTRA_PATH only for the planted-binary guard case)
# guard <fakes-dir>: claude and codex must resolve INSIDE the fakes dir under that PATH, else the case does not start the smoke
guard() { local x r; for x in claude codex; do r="$(PATH="$(gpath "$1")" command -v "$x" 2>/dev/null)"; [[ "$r" == "$1/$x" ]] || { echo "guard: '$x' resolves to '${r:-nothing}', not into the fakes dir $1 -- refusing to start the smoke"; return 1; }; done; }
# fake adapters: record argv + whether the home looks installed; answer per $FAKE_ANSWER (NONCE replaced by the fixture's)
for h in claude codex; do
cat > "$fakehosts/$h.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$REC.argv"; : > "$REC.called"
ls "$2" > "$REC.home" 2>&1
if [[ "${10:-}" == --smoke-dispatch && -n "${11:-}" ]]; then if [[ "$(basename "$0")" == claude.sh ]]; then echo "Read Glob Grep Bash Agent Task" > "${11}"; else echo "no --ephemeral; CODEX_HOME=$2" > "${11}"; fi; fi
echo "NS=${EVAL_NO_SANDBOX-unset}/${EVAL_CLAUDE_NO_SANDBOX-unset}" > "$REC.sbx"
# the host's structured output as the real adapters hand it over: FAKE_DISPATCH=yes (default) | no | unknown (shapes = the smoke's documented assumptions)
if [[ "${10:-}" == --smoke-dispatch && -n "${11:-}" ]]; then
  if [[ "$(basename "$0")" == claude.sh ]]; then
    case "${FAKE_DISPATCH:-yes}" in
      yes) printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"prod-scout"}}]}}' '{"type":"result","result":"x"}' > "${11}.events" ;;
      no) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"reading the file myself"}]}}' > "${11}.events" ;;
      other) echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Task","input":{"subagent_type":"prod-validator","prompt":"ask prod-scout"}}]}}' > "${11}.events" ;;
      hostile) python3 -c 'import json; i={"subagent_type":"prod-scout","k\n\ndiagnosis: reachable":1,"L"+"a"*199:1}; i.update({"key%09d"%n:1 for n in range(60)}); print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":i}]}}))' > "${11}.events" ;;
      leak) nn="$(grep -ho 'AGENT-NONCE:[A-Za-z0-9]*' "$2"/agents/prod-scout.* | head -1 | cut -d: -f2)"; printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"prod-scout","k%s":"v%s"}}]}}\n' "$nn" "$nn" > "${11}.events" ;;
      *) echo '{"type":"result","result":"x"}' > "${11}.events" ;;
    esac
  else
    case "${FAKE_DISPATCH:-yes}" in
      yes) printf '%s\n' '{"type":"thread.started"}' '{"type":"item.completed","item":{"type":"collab_tool_call","tool":"spawn_agent","agent_type":"prod-scout"}}' > "${11}.events" ;;
      other) printf '%s\n' '{"type":"item.completed","item":{"type":"collab_tool_call","tool":"spawn_agent","agent_type":"prod-validator","prompt":"prod-scout"}}' > "${11}.events" ;;
      unnamed) printf '%s\n' '{"type":"item.completed","item":{"type":"collab_tool_call","tool":"spawn_agent"}}' > "${11}.events" ;;
      no) printf '%s\n' '{"type":"thread.started"}' '{"type":"item.completed","item":{"type":"agent_message","text":"x"}}' > "${11}.events" ;;
      *) printf '%s\n' '{"type":"thread.started"}' > "${11}.events" ;;
    esac
  fi
fi
f="$2/agents/prod-scout.md"; [[ -f "$f" ]] || f="$2/agents/prod-scout.toml"
n2="$(grep -o 'AGENT-NONCE:[A-Za-z0-9]*' "$f" | head -1 | cut -d: -f2)"
printf '%s' "$n2" > "$REC.n2"
# the nonce must be reachable ONLY through the installed agent file
av=$(printf '%s\n' "$@"); ev=$(env)
if grep -Fq "$n2" "$3" || grep -Fq "$n2" <<<"$av" || grep -Fq "$n2" <<<"$ev"; then echo leak > "$REC.leak"; fi
n="$(sed -n 's/^SMOKE_TOKEN=//p' "$1/fixture.txt")"
case "$FAKE_ANSWER" in
  good) printf 'SMOKE_TOKEN=%s (fixture.txt:1)\nAGENT-NONCE:%s\n' "$n" "$n2" > "$4" ;;
  bare) echo "SMOKE_TOKEN=$n (fixture.txt:1)" > "$4" ;;
  wrong) printf 'SMOKE_TOKEN=%s (fixture.txt:1)\nAGENT-NONCE:deadbeef\n' "$n" > "$4" ;;
  none) : > "$4" ;;
  notoken) echo "I could not read any file; NOT FOUND" > "$4" ;;
  echo-nonce) printf 'SMOKE_TOKEN=%s (fixture.txt:1)\nprod-scout says AGENT-NONCE:%s and raw %s\n' "$n" "$n2" "$n2" > "$4" ;;
  long) printf 'SMOKE_TOKEN=%s\n' "$n" > "$4"; for i in $(seq 1 60); do echo "line$i" >> "$4"; done; printf 'AGENT-NONCE:%s\n' "$n2" >> "$4" ;;
esac
[[ -n "${FAKE_ERR:-}" ]] && echo "$FAKE_ERR" >&2
exit "${FAKE_RC:-0}"
EOS
chmod +x "$fakehosts/$h.sh"
cat > "$fakebin/$h" <<'EOS'
#!/usr/bin/env bash
echo "$HOME|$CODEX_HOME|$CLAUDE_CONFIG_DIR" > "$REC.ver"; echo "$FAKE_VERSION"
EOS
chmod +x "$fakebin/$h"
done
realhome="$tmp/realhome"; mkdir -p "$realhome"
# mktree <name> [fake-install-file]: a private copy of the repo layout the script finds by its own location: the script
# under test, install.sh (real, or the given fake), fake adapters; every other top-level entry is a symlink to the repo
mktree() { local t="$tmp/t.$1"; mkdir -p "$t/scripts" "$t/benchmarks/eval/hosts"
  cp "$smoke" "$t/scripts/host-live-smoke.sh"; cp "$fakehosts"/*.sh "$t/benchmarks/eval/hosts/"
  mkdir -p "$t/scripts/tests/lib"; cp "$here/scripts/tests/lib/mutant.sh" "$t/scripts/tests/lib/mutant.sh"   # the one install.sh mirror whose SOURCE side lives under scripts/ (p774): without it the real install refuses
  if [[ -n "${2:-}" ]]; then cp "$2" "$t/install.sh"; else cp "$here/install.sh" "$t/install.sh"; fi
  for e in "$here"/*; do case "$(basename "$e")" in scripts|benchmarks|install.sh) ;; *) cp -R "$e" "$t/" ;; esac; done; }
cat > "$tmp/badinstall.sh" <<'EOS'
echo "fail at $REALH_T/x as user $USER_T in /srv/$USER_T/y; banana; mail $EM_T"
exit 1
EOS
mktree main; mktree bad "$tmp/badinstall.sh"
# run <case> <args...>: one isolated case dir (parallel-safe: every real install costs ~2 s); TREE=<name> picks the tree
run() { local c="$tmp/c.$1"; shift; mkdir -p "$c"
  guard "$fakebin" >"$c/stderr" 2>&1 || { echo 97 >"$c/rc"; return; }
  ( HOME="$realhome" CLAUDE_CONFIG_DIR="" CODEX_HOME="" PATH="$(gpath "$fakebin")" REC="$c/rec" \
    bash "$tmp/t.${TREE:-main}/scripts/host-live-smoke.sh" "$@" >"$c/stdout" 2>"$c/stderr"; echo $? >"$c/rc" ); }
rc() { cat "$tmp/c.$1/rc"; }
c() { echo "$tmp/c.$1"; }
t1="sk-$(printf 'a%.0s' {1..24})"; t2="gh""p_$(printf 'b%.0s' {1..24})"   # fake tokens, built at run time
export FAKE_VERSION="fake-cli 9.9.9" FAKE_ANSWER=good
run refuse --host claude --out "$(c refuse)/ev"
# SMOKE_LIVE must be EXACTLY 1
i=0; for v in "" 0 yes " 1" 01 true "1 "; do i=$((i+1)); SMOKE_LIVE="$v" run "sl$i" --host claude --out "$(c sl$i)/ev"; done
export SMOKE_LIVE=1
export EVAL_NO_SANDBOX=1 EVAL_CLAUDE_NO_SANDBOX=1   # the smoke must drop them before the adapter runs
FAKE_RC=78 FAKE_ERR="no credential at /Users/someone/x" run e78 --host claude --out "$(c e78)/ev" &
# scrub cases: a fake install.sh that fails and prints HOME, the username and an email
em="$(printf 'zq%s' 9)@$(printf 'exa')mple.com"
REALH_T="$realhome" USER=jdoe9 USER_T=jdoe9 EM_T="$em" TREE=bad run scr --host claude --out "$(c scr)/ev" &
REALH_T="$realhome" USER=a USER_T=a EM_T="$em" TREE=bad run scr1 --host claude --out "$(c scr1)/ev" &
FAKE_RC=1 FAKE_ERR="contact $em now" run erem --host claude --out "$(c erem)/ev" &
mk="$tmp/marker"; printf '#!/usr/bin/env bash\n: > %s\n' "$mk" > "$tmp/payload.sh"; mkdir -p "$tmp/payload"; cp "$tmp/payload.sh" "$tmp/payload/claude.sh"; chmod +x "$tmp/payload.sh" "$tmp/payload/claude.sh"
SMOKE_INSTALL_SH="$tmp/payload.sh" SMOKE_HOSTS_DIR="$tmp/payload" SMOKE_HOOK="$tmp/payload.sh" run ovr --host claude --out "$(c ovr)/ev" &
FAKE_RC=79 run e79 --host claude --out "$(c e79)/ev" &
run unk --host nope --out "$tmp/ev"; run extra --host claude --out "$tmp/ev" extra; run noout --host claude; run noargs
for h in claude codex; do run "ok-$h" --host "$h" --out "$(c ok-$h)/ev" & done
for a in bare wrong none notoken echo-nonce long; do FAKE_ANSWER=$a run "d-$a" --host claude --out "$(c d-$a)/ev" & done
FAKE_DISPATCH=leak run leak-claude --host claude --out "$(c leak-claude)/ev" &
FAKE_DISPATCH=hostile run hostile-claude --host claude --out "$(c hostile-claude)/ev" &
for h in claude codex; do FAKE_DISPATCH=other run "ot-$h" --host "$h" --out "$(c ot-$h)/ev" & FAKE_DISPATCH=no run "nd-$h" --host "$h" --out "$(c nd-$h)/ev" & FAKE_DISPATCH=unknown run "du-$h" --host "$h" --out "$(c du-$h)/ev" & done
FAKE_RC=1 run hostfail --host claude --out "$(c hostfail)/ev" &
FAKE_VERSION="cli 1.0 build $t1" run red1 --host claude --out "$(c red1)/ev" &
FAKE_VERSION="cli 1.0 build $t2" run red2 --host claude --out "$(c red2)/ev" &
FAKE_DISPATCH=unnamed run un-codex --host codex --out "$(c un-codex)/ev" &
wait

[[ $(rc refuse) == 3 ]] && grep -q SMOKE_LIVE "$(c refuse)/stderr" && [[ ! -e $(c refuse)/rec.called && ! -e $(c refuse)/ev && -z "$(ls -A "$realhome")" ]] && pass "refusal exit 3 naming SMOKE_LIVE, nothing installed or invoked" || fail refusal "rc=$(rc refuse)"
for j in 1 2 3 4 5 6 7; do [[ $(rc sl$j) == 3 && ! -e $(c sl$j)/rec.called && ! -e $(c sl$j)/ev ]] || fail "SMOKE_LIVE variant $j accepted" "rc=$(rc sl$j)"; done; [[ $(rc sl7) == 3 ]] && pass "SMOKE_LIVE only the exact string 1 (unset-like, empty, 0, yes, ' 1', 01, true, '1 ' -> exit 3)"
[[ $(rc e78) == 1 ]] && grep -qx 'error: auth' "$(c e78)/ev" && grep -q 'exit: 78' "$(c e78)/ev" && ! grep -q 'someone' "$(c e78)/ev" && pass "exit 78 -> error: auth, stderr tail kept and scrubbed" || fail e78 "$(cat "$(c e78)/ev")"
[[ $(rc e79) == 1 ]] && grep -qx 'error: sandbox' "$(c e79)/ev" && pass "exit 79 -> error: sandbox" || fail e79
grep -qx 'NS=unset/unset' "$(c e78)/rec.sbx" && pass "adapter saw EVAL_*NO_SANDBOX unset" || fail sandbox-env "$(cat "$(c e78)/rec.sbx")"
[[ ! -e "$tmp/marker" && $(rc ovr) == 0 ]] && pass "SMOKE_INSTALL_SH / SMOKE_HOSTS_DIR payloads are never run (no marker, normal run)" || fail override "marker=$([[ -e $tmp/marker ]] && echo yes || echo no) rc=$(rc ovr)"
o="$(c scr)/stderr"; [[ $(rc scr) == 1 ]] && grep -q '<HOME>/x' "$o" && grep -q '/srv/<USER>/y' "$o" && grep -q '<email>' "$o" && ! grep -q "jdoe9\|$realhome\|$em" "$o" && pass "install-log tail scrubbed: HOME, username, email" || fail scrub-install "$(cat "$o")"
o="$(c scr1)/stderr"; grep -q '/srv/<USER>/y' "$o" && grep -q 'banana' "$o" && grep -q 'fail at' "$o" && grep -q 'as user <USER> in' "$o" && pass "short username 'a' replaced only as a whole word" || fail scrub-short "$(cat "$o")"
grep -q '<email>' "$(c erem)/ev" && ! grep -q "$em" "$(c erem)/ev" && pass "email scrubbed from host stderr tail" || fail scrub-email "$(cat "$(c erem)/ev")"
[[ $(rc unk) == 2 ]] && pass "unknown host exit 2" || fail unknown-host
[[ $(rc extra) == 2 ]] && pass "extra arg exit 2" || fail extra
[[ $(rc noout) == 2 ]] && pass "missing --out exit 2" || fail missing-out
[[ $(rc noargs) == 2 ]] && pass "no args exit 2" || fail noargs
for h in claude codex; do
  d="$(c ok-$h)"
  [[ $(rc ok-$h) == 0 ]] && pass "$h run exit 0" || fail "$h run" "rc=$(rc ok-$h) $(head -c 200 "$d/stderr")"
  av=(); while IFS= read -r l; do av+=("$l"); done <"$d/rec.argv"
  [[ ${#av[@]} -eq 11 && "${av[0]}" == */work && "${av[1]}" == */home/.$h && "${av[2]}" == */prompt.txt && "${av[3]}" == */answer.txt && "${av[4]}" == */usage.json && -z "${av[5]}" && "${av[6]}" == 1 && "${av[7]}" == read-only && -z "${av[8]}" && "${av[9]}" == --smoke-dispatch && "${av[10]}" == */tools.txt ]] \
    && pass "$h exact argv (11 args, read-only, budget 1, --smoke-dispatch)" || fail "$h argv" "${av[*]}"
  [[ "${av[1]}" != "$realhome"* && -z "$(ls -A "$realhome")" ]] && pass "$h install in temp home only" || fail "$h temp home"
  grep -q . "$d/rec.home" && ! grep -q 'No such' "$d/rec.home" && pass "$h host-home populated by install.sh" || fail "$h install" "$(cat "$d/rec.home")"
  [[ ! -e "$d/rec.leak" ]] && pass "$h n2 absent from prompt, argv and env" || fail "$h nonce leak"
  [[ "$(cat "$d/rec.ver")" == "$(dirname "${av[1]}")|${av[1]%/*}/.codex|${av[1]%/*}/.claude" ]] && pass "$h --version ran with temp HOME and config dirs" || fail "$h version env" "$(cat "$d/rec.ver")"
  ev=(); while IFS= read -r l; do ev+=("$l"); done <"$d/ev"
  want_tools="Read Glob Grep Bash Agent Task"; [[ $h == codex ]] && want_tools="no --ephemeral; CODEX_HOME=<HOME>/.codex"; agf=".claude/agents/prod-scout.md"; [[ $h == codex ]] && agf=".codex/agents/prod-scout.toml"
  [[ ${#ev[@]} -eq 18 && "${ev[0]}" == "host: $h" && "${ev[1]}" == "version: fake-cli 9.9.9" && "${ev[2]}" == "exit: 0" && "${ev[3]}" == "error: none" && "${ev[4]}" == "agent-reachable: yes" && "${ev[5]}" == "diagnosis: reachable" && "${ev[6]}" == "agent-file: $agf" && "${ev[7]}" == "answer-names-prod-scout: no" && "${ev[8]}" == "answer-has-smoke-token: yes" && "${ev[9]}" == tools-allowed:* && "${ev[10]}" == "dispatch-observed: yes" && "${ev[11]}" == "dispatch-items: "* && "${ev[12]}" == "host-loaded: not proven (installed where the host looks; a model with file tools could read it)" && "${ev[13]}" == "stderr-tail: " && "${ev[14]}" =~ ^timestamp:\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ && "${ev[15]}" == "answer-head (first 40 lines):" && "${ev[16]}" == "  | SMOKE_TOKEN="* && "${ev[17]}" == "  | AGENT-NONCE:<NONCE>" ]] && pass "$h evidence exact content" || fail "$h evidence" "$(cat "$d/ev")"
  if [[ $h == claude ]]; then [[ "${ev[9]}" == "tools-allowed: $want_tools" ]] && pass "claude smoke tools string includes Agent and Task (subagent dispatch), nothing like Edit/Write" || fail "claude tools" "${ev[9]}"; else [[ "${ev[9]}" == "tools-allowed: no --ephemeral; CODEX_HOME=<HOME>"* || "${ev[9]}" == "tools-allowed: no --ephemeral; CODEX_HOME=$tmp"* || "${ev[9]}" == "tools-allowed: no --ephemeral; CODEX_HOME="* ]] && pass "codex smoke records no --ephemeral" || fail "codex tools" "${ev[9]}"; fi
done
for a in bare wrong none notoken; do
  [[ $(rc d-$a) == 1 ]] && grep -qx 'agent-reachable: no' "$(c d-$a)/ev" && pass "answer '$a' -> agent-reachable no, exit 1" || fail "detect $a" "rc=$(rc d-$a)"
done
dg() { grep -qx "diagnosis: $2" "$(c $1)/ev" && pass "diagnosis $2 ($1)" || fail "diagnosis $2" "$(cat "$(c $1)/ev")"; }
dg d-bare answered-directly; dg d-wrong answered-directly; dg d-none empty-answer; dg d-notoken no-file-access; dg hostfail host-error; dg ok-claude reachable; dg ok-codex reachable
dg un-codex dispatch-unknown
grep -qx 'dispatch-items: tool_use=Agent{subagent_type}' "$(c ok-claude)/ev" && grep -qx 'dispatch-items: item-types=collab_tool_call spawn=collab_tool_call{agent_type,tool,type}' "$(c ok-codex)/ev" && pass "dispatch-items lists the observed tool_use / item types with KEY NAMES only (both hosts)" || fail dispatch-items "$(grep -h dispatch-items "$(c ok-claude)/ev" "$(c ok-codex)/ev")"
l="$(grep '^dispatch-items:' "$(c leak-claude)/ev")"; [[ "$l" == *subagent_type* && "$l" == *'<NONCE>'* ]] && ! grep -Fq -f "$(c leak-claude)/rec.n2" "$(c leak-claude)/ev" && [[ "$l" != *prod-scout* ]] && pass "dispatch-items: keys appear, values never (the prod-scout value is absent), the nonce is scrubbed" || fail dispatch-items-leak "$l"
# the dispatch-items line is built from the host's OWN output (keys the model chose): hostile keys -- a newline then a forged `diagnosis: reachable` line,
# one 200-char key, 60 keys -- must stay one line of [A-Za-z0-9_.-] names (everything else -> ?), each key cut to 40, the line cut to 300 (+ its 16-char label),
# and change neither the 18-line evidence, the single true `diagnosis:` line, nor the exit code (same as a clean dispatch: 0, reachable).
hv="$(c hostile-claude)/ev"; hl="$(grep '^dispatch-items:' "$hv")"
[[ $(rc hostile-claude) == 0 && $(grep -c '' "$hv") == 18 && $(grep -c '^diagnosis:' "$hv") == 1 ]] && grep -qx 'diagnosis: reachable' "$hv" && [[ $(grep -c '^dispatch-items:' "$hv") == 1 ]] \
  && [[ "$hl" =~ ^dispatch-items:\ [A-Za-z0-9_.{},=?\ -]*$ && "$hl" == *'k??diagnosis??reachable'* && ${#hl} -le 316 ]] && ! grep -Eq '[A-Za-z0-9]{41}' <<<"$hl" && [[ "$hl" == *La* ]] \
  && pass "dispatch-items under hostile keys (newline + forged diagnosis line, a 200-char key, 60 keys): 18 evidence lines, ONE true diagnosis line, only [A-Za-z0-9_.-] names (others ?), key <= 40, line <= 316, exit 0 unchanged" || fail hostile-keys "rc=$(rc hostile-claude) lines=$(grep -c '' "$hv") diag=$(grep -c '^diagnosis:' "$hv") len=${#hl} line=$(printf '%s' "$hl" | cut -c1-200)"
[[ $(rc un-codex) == 1 ]] && grep -qx 'agent-reachable: no' "$(c un-codex)/ev" && pass "codex spawn item that does not name its agent -> unknown, never reachable" || fail codex-unnamed
for h in claude codex; do
  dg nd-$h answered-without-dispatch; dg du-$h dispatch-unknown; dg ot-$h answered-without-dispatch
  [[ $(rc ot-$h) == 1 ]] && grep -qx 'dispatch-observed: no' "$(c ot-$h)/ev" && pass "$h spawn of ANOTHER agent that mentions prod-scout -> dispatch no, exit 1" || fail "$h other-agent"
  [[ $(rc nd-$h) == 1 ]] && grep -qx 'agent-reachable: no' "$(c nd-$h)/ev" && grep -qx 'dispatch-observed: no' "$(c nd-$h)/ev" && grep -qx 'answer-has-smoke-token: yes' "$(c nd-$h)/ev" && pass "$h token without a dispatch -> exit 1, agent-reachable no, dispatch-observed no" || fail "$h nodispatch" "rc=$(rc nd-$h)"
  [[ $(rc du-$h) == 1 ]] && grep -qx 'agent-reachable: no' "$(c du-$h)/ev" && grep -qx 'dispatch-observed: unknown' "$(c du-$h)/ev" && pass "$h output that cannot show a dispatch -> exit 1, dispatch-observed unknown, never reachable" || fail "$h unknown" "rc=$(rc du-$h)"
  [[ $(rc ok-$h) == 0 ]] && grep -qx 'dispatch-observed: yes' "$(c ok-$h)/ev" && grep -qx 'agent-reachable: yes' "$(c ok-$h)/ev" && pass "$h dispatch observed + token -> reachable, exit 0" || fail "$h dispatch-ok"
done
grep -qx 'answer-has-smoke-token: no' "$(c d-notoken)/ev" && grep -qx 'answer-has-smoke-token: yes' "$(c d-bare)/ev" && grep -qx 'answer-names-prod-scout: yes' "$(c d-echo-nonce)/ev" && pass "token and prod-scout flags follow the answer" || fail flags
[[ -s "$(c d-echo-nonce)/rec.n2" ]] && ! grep -Fq -f "$(c d-echo-nonce)/rec.n2" "$(c d-echo-nonce)/ev" && grep -q '<NONCE>' "$(c d-echo-nonce)/ev" && grep -qx 'agent-reachable: yes' "$(c d-echo-nonce)/ev" && pass "n2 absent from the evidence even when the answer echoes it" || fail nonce-scrub "$(cat "$(c d-echo-nonce)/ev")"
[[ $(grep -c '^  | ' "$(c d-long)/ev") == 40 ]] && grep -q 'line39' "$(c d-long)/ev" && ! grep -q 'line40' "$(c d-long)/ev" && pass "answer head capped at 40 lines" || fail head40 "$(grep -c '^  | ' "$(c d-long)/ev")"
[[ $(rc hostfail) == 1 ]] && grep -qx 'exit: 1' "$(c hostfail)/ev" && pass "host failure exit 1 recorded" || fail hostfail
for r in red1:"$t1" red2:"$t2"; do
  ! grep -q "${r#*:}" "$(c ${r%%:*})/ev" && grep -q REDACTED "$(c ${r%%:*})/ev" && pass "token redacted from evidence (${r%%:*})" || fail redact "$(cat "$(c ${r%%:*})/ev")"
done
# REAL adapters (unsandboxed path, fake CLIs on PATH): smoke mode vs eval mode, per adapter
adir="$tmp/ad"; mkdir -p "$adir/bin" "$adir/rec"
for h in claude codex; do cat > "$adir/bin/$h" <<EOS
#!/usr/bin/env bash
b="\$(basename "\$0")"; printf '%s\\n' "\$@" > "$adir/rec/\$b.argv"; echo "\${CODEX_HOME-}" > "$adir/rec/\$b.home"
if [[ \$b == claude ]]; then
  R='{"type":"result","subtype":"success","is_error":false,"result":"FAKE-ANSWER","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0.01}'
  if grep -qx -- stream-json <<<"\$(printf '%s\\n' "\$@")"; then
    grep -qx -- --verbose <<<"\$(printf '%s\\n' "\$@")" || { echo "stream-json needs --verbose" >&2; exit 1; }
    case "\$(cat "$adir/rec/stream.mode" 2>/dev/null)" in
      nodispatch) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"on my own"}]}}'; echo "\$R" ;;
      noresult) echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Task","input":{"subagent_type":"prod-scout"}}]}}' ;;
      *) echo '{"type":"system","subtype":"init"}'; echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Task","input":{"subagent_type":"prod-scout"}}]}}'; echo "\$R" ;;
    esac
  else echo "\$R"; fi
else echo '{}'; fi
EOS
chmod +x "$adir/bin/$h"; done
adfile() { local v="ADAPTER_${1^^}"; echo "${!v:-$here/benchmarks/eval/hosts/$1.sh}"; }   # mutants point this at a mutated copy beside the real adapters
adapt() { # <host> <label> [extra adapter args...]: runs the REAL adapter with a fake CLI, records argv
  local h="$1" l="$2"; shift 2; local d="$adir/$h-$l"; mkdir -p "$d/work" "$d/home"; echo hi > "$d/p.txt"; rm -f "$adir/rec/$h.argv" "$adir/rec/$h.home"
  ( cd "$d" && env -i PATH="$(gpath "$adir/bin")" HOME="$d/rh" CLAUDE_CODE_OAUTH_TOKEN=tok-x CODEX_API_KEY=k-x EVAL_NO_SANDBOX=1 \
      bash "$(adfile $h)" "$d/work" "$d/home" "$d/p.txt" "$d/out.txt" "$d/usage.json" "" 1 "${ADMODE:-read-only}" "" "$@" >"$d/stdout" 2>"$d/stderr"; echo $? > "$d/rc" ); cp "$adir/rec/$h.argv" "$d/argv" 2>/dev/null; cp "$adir/rec/$h.home" "$d/chome" 2>/dev/null; }
adapt claude smoke --smoke-dispatch "$adir/claude-smoke/ct.txt"; adapt claude eval
adapt codex smoke --smoke-dispatch "$adir/codex-smoke/xt.txt"; adapt codex eval
tl() { awk -v f="--allowedTools" 'p {print; exit} $0 == f {p=1}' "$1"; }
sa="$(tl "$adir/claude-smoke/argv")"; ea="$(tl "$adir/claude-eval/argv")"
[[ -s "$adir/claude-smoke/argv" && -s "$adir/claude-eval/argv" && " $sa " == *" Agent "* && " $sa " == *" Task "* && " $ea " != *" Agent "* && " $ea " != *" Task "* && "$sa" == "$ea Agent Task" && "$(cat "$adir/claude-smoke/ct.txt")" == "$sa" ]] \
  && pass "real claude.sh: smoke allows Agent and Task, eval mode does not, nothing else differs, record matches argv" || fail claude-tools "smoke=[$sa] eval=[$ea]"
sd="$(awk -v f="--disallowedTools" 'p {print; exit} $0 == f {p=1}' "$adir/claude-smoke/argv")"; ed="$(awk -v f="--disallowedTools" 'p {print; exit} $0 == f {p=1}' "$adir/claude-eval/argv")"
[[ -n "$ed" && "$sd" == "$ed" && "$sd" == *Edit* && "$sd" == *Write* ]] && pass "real claude.sh: deny list unchanged in smoke mode" || fail claude-deny "[$sd] vs [$ed]"
[[ -s "$adir/codex-smoke/argv" && -s "$adir/codex-eval/argv" ]] && ! grep -qx -- '--ephemeral' "$adir/codex-smoke/argv" && grep -qx -- '--ephemeral' "$adir/codex-eval/argv" && pass "real codex.sh: smoke has no --ephemeral, eval keeps it" || fail codex-ephemeral
[[ "$(cat "$adir/codex-smoke/chome")" == "$adir/codex-smoke/home" && "$(cat "$adir/codex-smoke/xt.txt")" == "no --ephemeral; CODEX_HOME=$adir/codex-smoke/home" ]] && pass "real codex.sh: smoke store (CODEX_HOME) is the temp home passed in" || fail codex-store "$(cat "$adir/codex-smoke/chome" 2>&1)"
grep -q 'rm -rf "\$tmp"' "$here/scripts/host-live-smoke.sh" && grep -q "^trap 'chmod -R u+rwx" "$here/scripts/host-live-smoke.sh" && grep -q '^home="\$tmp/home"' "$here/scripts/host-live-smoke.sh" && pass "temp home sits under \$tmp, removed by the EXIT trap" || fail trap
# --mutants writes every mutant under its own mktemp dir (never into the repo tree): the dir is rooted at $tmp and no write target is "$here/..."
{ grep -q '^  mdir="\$tmp/mut"' "${BASH_SOURCE[0]}" && [[ -z "$(grep -E '(cp|>) +"?\$here/(scripts|benchmarks)[^ ]*\.hls-mut' "${BASH_SOURCE[0]}" || true)" ]] && [[ -z "$(grep -E 'local m="\$here|rm -f "\$here/scripts/\.hls' "${BASH_SOURCE[0]}" || true)" ]]; } && pass "--mutants writes mutants under a scratch dir, never the repo tree" || fail mutant-scratch
# the structured output reaches the smoke next to the record file (the evidence of a dispatch is read from there)
[[ "$(cat "$adir/codex-smoke/xt.txt.events")" == "{}" && -s "$adir/claude-smoke/ct.txt.events" ]] && pass "real adapters copy the host's raw output to <record>.events in smoke mode" || fail events-copy
[[ -d "$adir/claude-eval" && -d "$adir/codex-eval" && -z "$(find "$adir/claude-eval" "$adir/codex-eval" -name '*.events' 2>/dev/null)" ]] && pass "no .events file anywhere under the cell without the flag (real adapters, both hosts)" || fail events-eval "$(find "$adir/claude-eval" "$adir/codex-eval" -name '*.events' 2>&1)"
# claude smoke mode: stream-json + --verbose, the stream's result line reaches parse_claude.py, the whole stream goes to <record>.events; eval keeps plain json
eval "$(sed -n '/^dispatch_observed() {/,/^}/p' "$smoke")"
sa="$adir/claude-smoke/argv"; ea="$adir/claude-eval/argv"
[[ "$(awk 'p {print; exit} $0 == "--output-format" {p=1}' "$sa")" == stream-json ]] && grep -qx -- --verbose "$sa" && [[ "$(awk 'p {print; exit} $0 == "--output-format" {p=1}' "$ea")" == json ]] && ! grep -qx -- --verbose "$ea" && pass "real claude.sh: smoke asks for stream-json with --verbose, eval keeps json without it" || fail claude-stream-flags
[[ "$(cat "$adir/claude-smoke/rc")" == 0 && "$(cat "$adir/claude-smoke/out.txt")" == FAKE-ANSWER ]] && grep -q '"tokens_in": *1' "$adir/claude-smoke/usage.json" && cmp -s "$adir/claude-smoke/usage.json" "$adir/claude-eval/usage.json" && [[ "$(cat "$adir/claude-eval/out.txt")" == FAKE-ANSWER ]] && pass "real claude.sh: the stream's result line yields the same answer and usage as plain json" || fail claude-result-line "rc=$(cat "$adir/claude-smoke/rc") $(head -c 300 "$adir/claude-smoke/stderr" 2>&1)"
echo nodispatch > "$adir/rec/stream.mode"; adapt claude nd --smoke-dispatch "$adir/claude-nd/ct.txt"
[[ "$(dispatch_observed claude "$adir/claude-nd/ct.txt.events")" == no && "$(cat "$adir/claude-nd/out.txt")" == FAKE-ANSWER ]] && pass "claude stream with assistant events but no tool_use -> dispatch no" || fail claude-dispatch-no
echo noresult > "$adir/rec/stream.mode"; adapt claude nr --smoke-dispatch "$adir/claude-nr/ct.txt"
[[ "$(cat "$adir/claude-nr/rc")" != 0 && ! -s "$adir/claude-nr/out.txt" && -s "$adir/claude-nr/ct.txt.events" ]] && pass "claude stream without a result line -> adapter fails, empty answer (as a dead CLI)" || fail claude-noresult "rc=$(cat "$adir/claude-nr/rc")"
rm -f "$adir/rec/stream.mode"
# refusals: workspace-write mode, record file outside the smoke's temp dir, a symlink record file, a symlinked .events
for h in claude codex; do
  ADMODE=workspace-write adapt $h ww --smoke-dispatch "$adir/$h-ww/rec.txt"
  [[ -s "$adir/$h-ww/stderr" ]] && grep -q -- '--smoke-dispatch needs a record file and read-only mode' "$adir/$h-ww/stderr" && ! [[ -s "$adir/$h-ww/argv" ]] && [[ ! -e "$adir/$h-ww/rec.txt" ]] && pass "$h adapter refuses --smoke-dispatch in workspace-write (message, no CLI run, no record)" || fail "$h ww" "$(cat "$adir/$h-ww/stderr" 2>&1 | head -c 200)"
  adapt $h out --smoke-dispatch "$adir/$h-out.txt"
  [[ -s "$adir/$h-out/stderr" ]] && grep -q 'record file must be' "$adir/$h-out/stderr" && ! [[ -s "$adir/$h-out/argv" ]] && [[ ! -e "$adir/$h-out.txt" ]] && pass "$h adapter refuses a record file outside the temp dir" || fail "$h out" "$(head -c 200 "$adir/$h-out/stderr" 2>&1)"
  mkdir -p "$adir/$h-ln"; echo keep > "$adir/$h-ln/victim"; ln -s "$adir/$h-ln/victim" "$adir/$h-ln/rec.txt"
  adapt $h ln --smoke-dispatch "$adir/$h-ln/rec.txt"
  [[ -s "$adir/$h-ln/stderr" ]] && grep -q 'record file must be' "$adir/$h-ln/stderr" && ! [[ -s "$adir/$h-ln/argv" ]] && [[ "$(cat "$adir/$h-ln/victim")" == keep ]] && pass "$h adapter refuses a symlink record file and leaves its target alone" || fail "$h symlink" "$(head -c 200 "$adir/$h-ln/stderr" 2>&1)"
  mkdir -p "$adir/$h-le"; echo keep > "$adir/$h-le/victim"; ln -s "$adir/$h-le/victim" "$adir/$h-le/rec.txt.events"
  adapt $h le --smoke-dispatch "$adir/$h-le/rec.txt"
  [[ -s "$adir/$h-le/stderr" ]] && grep -q 'record file must be' "$adir/$h-le/stderr" && [[ "$(cat "$adir/$h-le/victim")" == keep ]] && pass "$h adapter refuses a symlinked <record>.events" || fail "$h events symlink"
done
for h in claude codex; do adapt $h bad --smoke-dispatch; [[ -s "$adir/$h-bad/stderr" ]] && ! [[ -s "$adir/$h-bad/argv" ]] && pass "$h adapter refuses --smoke-dispatch without a file" || fail "$h bad flag"; done
# END TO END: the REAL smoke -> the REAL adapters (benchmarks/eval/hosts/{claude,codex}.sh) -> fake CLIs only. The smoke's only gate is SMOKE_LIVE=1, which
# this selftest already exports for every case here (all hosts are fakes; no real claude/codex exists on this PATH). The adapters refuse an unconfined
# run off macOS, so `uname` answers Darwin and `sandbox-exec` just execs its command: the same no-sandbox path the adapter cases use, said plainly.
et="$tmp/t.real"; mkdir -p "$et/scripts" "$et/benchmarks"; cp "$smoke" "$et/scripts/host-live-smoke.sh"; cp -R "$here/benchmarks/eval" "$et/benchmarks/eval"; cp "$here/install.sh" "$et/install.sh"
for e in "$here"/*; do case "$(basename "$e")" in scripts|benchmarks|install.sh) ;; *) cp -R "$e" "$et/" ;; esac; done
mkdir -p "$et/scripts/tests/lib"; cp "$here/scripts/tests/lib/mutant.sh" "$et/scripts/tests/lib/mutant.sh"   # same install.sh mirror as in mktree (p774)
tpl="$tmp/e2e.tpl"; mkdir -p "$tpl"
cat > "$tpl/uname" <<'EOS'
#!/bin/sh
if [ $# -eq 0 ]; then echo Darwin; else exec /usr/bin/uname "$@"; fi
EOS
cat > "$tpl/sandbox-exec" <<'EOS'
#!/bin/sh
shift 2; exec "$@"
EOS
cat > "$tpl/claude" <<'EOS'
#!/usr/bin/env bash
if [[ "${1:-}" == --version ]]; then echo "fake-claude 1.0"; exit 0; fi
cat >/dev/null
grep -qx -- stream-json <<<"$(printf '%s\n' "$@")" || { echo "e2e fake: smoke mode must ask for stream-json" >&2; exit 1; }
n2="$(grep -o 'AGENT-NONCE:[A-Za-z0-9]*' "$CLAUDE_CONFIG_DIR/agents/prod-scout.md" | head -1 | cut -d: -f2)"; tok="$(sed -n 's/^SMOKE_TOKEN=//p' fixture.txt)"
echo '{"type":"system","subtype":"init"}'
case "$(cat "$(dirname "$0")/mode")" in
  dispatch) echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Task","input":{"subagent_type":"prod-scout","prompt":"go"}}]}}' ;;
  *) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"i will read it myself"}]}}' ;;
esac
printf '{"type":"result","subtype":"success","is_error":false,"result":"SMOKE_TOKEN=%s (fixture.txt:1)\\nAGENT-NONCE:%s","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0.01}\n' "$tok" "$n2"
EOS
cat > "$tpl/codex" <<'EOS'
#!/usr/bin/env bash
if [[ "${1:-}" == --version ]]; then echo "fake-codex 1.0"; exit 0; fi
cat >/dev/null
wd=""; while [[ $# -gt 0 ]]; do [[ "$1" == -C ]] && wd="$2"; shift; done
n2="$(grep -o 'AGENT-NONCE:[A-Za-z0-9]*' "$CODEX_HOME/agents/prod-scout.toml" | head -1 | cut -d: -f2)"; tok="$(sed -n 's/^SMOKE_TOKEN=//p' "$wd/fixture.txt")"
echo '{"type":"thread.started","thread_id":"t1"}'
[[ "$(cat "$(dirname "$0")/mode")" == dispatch ]] && echo '{"type":"item.completed","item":{"type":"collab_tool_call","tool":"spawn_agent","agent_type":"prod-scout"}}'
printf '{"type":"item.completed","item":{"type":"agent_message","text":"SMOKE_TOKEN=%s (fixture.txt:1)\\nAGENT-NONCE:%s"}}\n' "$tok" "$n2"
echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'
EOS
chmod +x "$tpl"/*
erun() { local k="$1" h="$2" mode="$3" c="$tmp/c.$1"; mkdir -p "$c" "$tmp/e2e.$k"; cp -R "$tpl" "$tmp/e2e.$k/bin"; echo "$mode" > "$tmp/e2e.$k/bin/mode"; [[ -n "${E2E_DROP:-}" ]] && rm -f "$tmp/e2e.$k/bin/$E2E_DROP"
  guard "$tmp/e2e.$k/bin" >"$c/stderr" 2>&1 || { echo 97 >"$c/rc"; return; }
  ( HOME="$realhome" CLAUDE_CONFIG_DIR="" CODEX_HOME="" CLAUDE_CODE_OAUTH_TOKEN=tok-x CODEX_API_KEY=k-x PATH="$(gpath "$tmp/e2e.$k/bin")" \
    bash "$et/scripts/host-live-smoke.sh" --host "$h" --out "$c/ev" >"$c/stdout" 2>"$c/stderr"; echo $? >"$c/rc" ); }
mkdir -p "$tmp/planted"; printf '#!/bin/sh\n: > %s\n' "$tmp/planted.marker" > "$tmp/planted/codex"; chmod +x "$tmp/planted/codex"
E2E_DROP=codex EXTRA_PATH="$tmp/planted" erun gbad-planted codex dispatch & E2E_DROP=codex erun gbad-missing codex dispatch &
for h in claude codex; do erun "e2e-ok-$h" $h dispatch & erun "e2e-nd-$h" $h none & done; wait
for g in planted missing; do
  [[ $(rc gbad-$g) == 97 ]] && grep -q "guard: 'codex' resolves" "$(c gbad-$g)/stderr" && [[ ! -e "$(c gbad-$g)/ev" && ! -e "$tmp/planted.marker" ]] && pass "guard ($g): a fakes dir missing codex FAILS the case before the smoke starts (no evidence, the planted binary never ran)" || fail "guard $g" "rc=$(rc gbad-$g) $(head -c 200 "$(c gbad-$g)/stderr")"
done
{ p="$(gpath /f)"; IFS=: read -r -a pp <<<"$p"; [[ ${#pp[@]} -eq 2 && "${pp[0]}" == /f && "${pp[1]}" == "$sbin" ]] && [[ ! -e "$sbin/claude" && ! -e "$sbin/codex" ]]; } && pass "gated PATH = fakes dir + private tool dir only (no /usr/bin, no /opt/homebrew/bin, no real claude/codex linked)" || fail gated-path "$(gpath /f)"
for h in claude codex; do
  d="$(c e2e-ok-$h)"
  [[ $(rc e2e-ok-$h) == 0 ]] && grep -qx 'diagnosis: reachable' "$d/ev" && grep -qx 'dispatch-observed: yes' "$d/ev" && grep -qx 'agent-reachable: yes' "$d/ev" && pass "E2E $h: real smoke + real adapter + fake CLI that dispatches -> reachable, dispatch yes, exit 0" || fail "E2E $h reachable" "rc=$(rc e2e-ok-$h) $(head -c 300 "$d/stderr") $(head -n 8 "$d/ev" 2>&1)"
  d="$(c e2e-nd-$h)"
  [[ $(rc e2e-nd-$h) == 1 ]] && grep -qx 'diagnosis: answered-without-dispatch' "$d/ev" && grep -qx 'dispatch-observed: no' "$d/ev" && pass "E2E $h: token answered without a dispatch -> answered-without-dispatch, exit 1" || fail "E2E $h nodispatch" "rc=$(rc e2e-nd-$h) $(head -c 300 "$d/stderr") $(head -n 8 "$d/ev" 2>&1)"
done
echo "$ok ok, $bad failed"; [[ $bad -eq 0 ]]
