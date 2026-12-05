#!/usr/bin/env bash
# host-live-smoke-selftest.sh -- hermetic proof of scripts/host-live-smoke.sh with a fake host adapter dir and
# PATH-shadowed fake claude/codex binaries (no real CLI, no network, no model). SMOKE=<path> runs another copy
# (mutation proofs: --mutants runs one mutant per rule and requires RED). Final line: "<N> ok".
# derived-from: the host-live-smoke.sh header -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
smoke="${SMOKE:-$here/scripts/host-live-smoke.sh}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/hls-selftest.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

if [[ "${1:-}" == --mutants ]]; then
  self="$here/scripts/tests/host-live-smoke-selftest.sh"; n=0; bad=0
  mut() { # name, sed-expr
    cp "$smoke" "$tmp/m.sh"; sed -i.bak -E "$2" "$tmp/m.sh"; rm -f "$tmp/m.sh.bak"
    if cmp -s "$smoke" "$tmp/m.sh"; then echo "FAIL mutant $1: sed changed nothing"; bad=$((bad+1)); return; fi
    cp "$tmp/m.sh" "$here/scripts/.hls-mutant.sh"
    if SMOKE="$here/scripts/.hls-mutant.sh" bash "$self" >/dev/null 2>&1; then echo "FAIL mutant $1 survived (GREEN)"; bad=$((bad+1)); else echo "ok   mutant $1 RED"; n=$((n+1)); fi
    rm -f "$here/scripts/.hls-mutant.sh"
  }
  mut refusal       's/"\$\{SMOKE_LIVE:-\}" != 1/"${SMOKE_LIVE:-}" == 2/'
  mut refusal-code  's/refusing to run: set SMOKE_LIVE=1 \(this makes a paid, real \$host call\)" >&2; exit 3/x" >\&2; exit 4/'
  mut badhost       's/\(want claude or codex\)" >&2; exit 2/(x)" >\&2; exit 0/'
  mut extra-args    's/extra=1; shift/shift/'
  mut real-home     's/HOME="\$home" CLAUDE_CONFIG_DIR="\$home\/.claude" CODEX_HOME="\$home\/.codex" bash/bash/'
  mut argv          's/"\$tmp\/prompt.txt" "\$ans" "\$usage" "" 1 read-only/"$tmp\/prompt.txt" "$ans" "$usage" "" 1 workspace-write/'
  mut detect        's/if \[\[ -s "\$ans" \]\] && grep -Fq/if [[ -s "$ans" ]] || grep -Fq/'
  mut evidence      's/echo "agent-reachable: \$loaded"/echo "skill: $loaded"/'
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
  mut exitcode      's/\[\[ \$rc -eq 0 && \$loaded == yes \]\] && exit 0/[[ $loaded == yes ]] \&\& exit 0/'
  echo "$n mutants RED, $bad bad"; [[ $bad -eq 0 ]]; exit $?
fi

ok=0; bad=0
pass() { ok=$((ok+1)); echo "ok   $1"; }
fail() { bad=$((bad+1)); echo "FAIL $1${2:+ -- $2}"; }
fakehosts="$tmp/hosts"; fakebin="$tmp/bin"; mkdir -p "$fakehosts" "$fakebin"
# fake adapters: record argv + whether the home looks installed; answer per $FAKE_ANSWER (NONCE replaced by the fixture's)
for h in claude codex; do
cat > "$fakehosts/$h.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$REC.argv"; : > "$REC.called"
ls "$2" > "$REC.home" 2>&1
echo "NS=${EVAL_NO_SANDBOX-unset}/${EVAL_CLAUDE_NO_SANDBOX-unset}" > "$REC.sbx"
f="$2/agents/prod-scout.md"; [[ -f "$f" ]] || f="$2/agents/prod-scout.toml"
n2="$(grep -o 'AGENT-NONCE:[A-Za-z0-9]*' "$f" | head -1 | cut -d: -f2)"
# the nonce must be reachable ONLY through the installed agent file
if grep -Fq "$n2" "$3" || printf '%s\n' "$@" | grep -Fq "$n2" || env | grep -Fq "$n2"; then echo leak > "$REC.leak"; fi
n="$(sed -n 's/^SMOKE_TOKEN=//p' "$1/fixture.txt")"
case "$FAKE_ANSWER" in
  good) printf 'SMOKE_TOKEN=%s (fixture.txt:1)\nAGENT-NONCE:%s\n' "$n" "$n2" > "$4" ;;
  bare) echo "SMOKE_TOKEN=$n (fixture.txt:1)" > "$4" ;;
  wrong) printf 'SMOKE_TOKEN=%s (fixture.txt:1)\nAGENT-NONCE:deadbeef\n' "$n" > "$4" ;;
  none) : > "$4" ;;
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
  if [[ -n "${2:-}" ]]; then cp "$2" "$t/install.sh"; else cp "$here/install.sh" "$t/install.sh"; fi
  for e in "$here"/*; do case "$(basename "$e")" in scripts|benchmarks|install.sh) ;; *) cp -R "$e" "$t/" ;; esac; done; }
cat > "$tmp/badinstall.sh" <<'EOS'
echo "fail at $REALH_T/x as user $USER_T in /srv/$USER_T/y; banana; mail $EM_T"
exit 1
EOS
mktree main; mktree bad "$tmp/badinstall.sh"
# run <case> <args...>: one isolated case dir (parallel-safe: every real install costs ~2 s); TREE=<name> picks the tree
run() { local c="$tmp/c.$1"; shift; mkdir -p "$c"
  ( HOME="$realhome" CLAUDE_CONFIG_DIR="" CODEX_HOME="" PATH="$fakebin:/usr/bin:/bin:/opt/homebrew/bin" REC="$c/rec" \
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
for a in bare wrong none; do FAKE_ANSWER=$a run "d-$a" --host claude --out "$(c d-$a)/ev" & done
FAKE_RC=1 run hostfail --host claude --out "$(c hostfail)/ev" &
FAKE_VERSION="cli 1.0 build $t1" run red1 --host claude --out "$(c red1)/ev" &
FAKE_VERSION="cli 1.0 build $t2" run red2 --host claude --out "$(c red2)/ev" &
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
  [[ ${#av[@]} -eq 8 && "${av[0]}" == */work && "${av[1]}" == */home/.$h && "${av[2]}" == */prompt.txt && "${av[3]}" == */answer.txt && "${av[4]}" == */usage.json && -z "${av[5]}" && "${av[6]}" == 1 && "${av[7]}" == read-only ]] \
    && pass "$h exact argv (8 args, read-only, budget 1)" || fail "$h argv" "${av[*]}"
  [[ "${av[1]}" != "$realhome"* && -z "$(ls -A "$realhome")" ]] && pass "$h install in temp home only" || fail "$h temp home"
  grep -q . "$d/rec.home" && ! grep -q 'No such' "$d/rec.home" && pass "$h host-home populated by install.sh" || fail "$h install" "$(cat "$d/rec.home")"
  [[ ! -e "$d/rec.leak" ]] && pass "$h n2 absent from prompt, argv and env" || fail "$h nonce leak"
  [[ "$(cat "$d/rec.ver")" == "$(dirname "${av[1]}")|${av[1]%/*}/.codex|${av[1]%/*}/.claude" ]] && pass "$h --version ran with temp HOME and config dirs" || fail "$h version env" "$(cat "$d/rec.ver")"
  ev=(); while IFS= read -r l; do ev+=("$l"); done <"$d/ev"
  [[ ${#ev[@]} -eq 8 && "${ev[3]}" == "error: none" && "${ev[5]}" == "host-loaded: not proven (installed where the host looks; a model with file tools could read it)" && "${ev[6]}" == "stderr-tail: " && "${ev[0]}" == "host: $h" && "${ev[1]}" == "version: fake-cli 9.9.9" && "${ev[2]}" == "exit: 0" && "${ev[4]}" == "agent-reachable: yes" && "${ev[7]}" =~ ^timestamp:\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] && pass "$h evidence exact content" || fail "$h evidence" "$(cat "$d/ev")"
done
for a in bare wrong none; do
  [[ $(rc d-$a) == 1 ]] && grep -qx 'agent-reachable: no' "$(c d-$a)/ev" && pass "answer '$a' -> agent-reachable no, exit 1" || fail "detect $a" "rc=$(rc d-$a)"
done
[[ $(rc hostfail) == 1 ]] && grep -qx 'exit: 1' "$(c hostfail)/ev" && pass "host failure exit 1 recorded" || fail hostfail
for r in red1:"$t1" red2:"$t2"; do
  ! grep -q "${r#*:}" "$(c ${r%%:*})/ev" && grep -q REDACTED "$(c ${r%%:*})/ev" && pass "token redacted from evidence (${r%%:*})" || fail redact "$(cat "$(c ${r%%:*})/ev")"
done
echo "$ok ok, $bad failed"; [[ $bad -eq 0 ]]
