#!/usr/bin/env bash
: "${good?}" "${here?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
: "${nosb_default[*]-}"  # an array, possibly empty: referenced only
# selftest.d/04-fixtures-adapters.sh -- the section 14 fixtures (fake binaries, `adapter`) of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
# (the fixtures of section 14 -- fake claude/codex/security binaries, the caller's homes, `adapter` -- are built by EVERY part: the later
# sections of other parts run the adapters through them; only section 14's own cases below are guarded)
# ---- 14: the real adapters against FAKE claude/codex binaries ------------------
# Nothing here touches the real ~/.claude*, ~/.codex or keychain: every home,
# auth dir and keychain command is injected and points under $tmp.
# frec (the fakes' record/canned-output dir) IS the fakes' own dir: a sandboxed fake binary can read only its own
# install root (default-deny reads), and the canned output a case leaves for it (claude.out) must be readable there:
# do NOT move it back under $tmp (15u proves a file there is unreadable to the fake, one in its install dir is readable).
fb="$tmp/fakebin"; frec="$fb"; mkdir -p "$fb" "$tmp/outside"
# EVAL_KEEP=1 no longer keeps the cell's `home` (agent-writable, credential-bearing): a case that reads what a fake CLI recorded THERE (claude.argv,
# names.txt, codex.argv) gets it from a stub python3, first on PATH in $fb: for the ONE call that removes a cell with --keep (`scrub.py rmcell
# <cell> --keep ...`) and only when TEE_HOME_TO is set, it copies <cell>/home to $TEE_HOME_TO first, then runs the real interpreter (absolute path,
# resolved here: no recursion). It is test-side only: run.sh never sees it.
REALPY0="$(command -v python3)"
printf '#!/bin/sh\ncase " $* " in *scrub.py*" rmcell "*" --keep "*) if [ -n "${TEE_HOME_TO:-}" ]; then prev=""; for a in "$@"; do if [ "$prev" = rmcell ]; then mkdir -p "$TEE_HOME_TO"; cp -R "$a/home" "$TEE_HOME_TO/" 2>/dev/null; break; fi; prev="$a"; done; fi ;; esac\nexec "%s" "$@"\n' "$REALPY0" >"$fb/python3"; chmod +x "$fb/python3"
realhome="$tmp/callerhome"; realcodex="$tmp/realcodex"; realclaude="$tmp/realclaude"; mkdir -p "$realhome" "$realcodex" "$realclaude"
mkdir -p "$realhome/.ssh" "$realhome/.claude"; echo SSH-CANARY >"$realhome/.ssh/canary"; echo CFG-CANARY >"$realhome/.claude/canary"
corpusfile="$(find "$here/corpus" -name task.json | sort | head -1)"
cat >"$fb/claude" <<FAKE
#!/usr/bin/env bash
R="\$CLAUDE_CONFIG_DIR"   # the only place a sandboxed host may record into
printf '%s\n' "\$@" >"\$R/claude.argv"; env >"\$R/claude.env"; pwd -P >"\$R/claude.cwd"; cat >/dev/null
t() { if touch "\$2" 2>/dev/null; then echo "\$1=written"; else echo "\$1=denied"; fi; }
{ t outside "$tmp/outside/canary"; t home "\$R/canary"; t work "\$PWD/canary"; t gocache "\$GOCACHE/canary"; t tmp "\$TMPDIR/canary"; } >"\$R/claude.touch"
r() { if cat "\$2" >/dev/null 2>&1; then echo "\$1=read"; else echo "\$1=denied"; fi; }
{ r ssh "$realhome/.ssh/canary"; r claudecfg "$realhome/.claude/canary"; r taskdir "$good/grade.sh"; r corpus "$corpusfile"; r workfile "\$PWD/README.md"; } >"\$R/claude.read"
if [ -f "$frec/forge" ]; then echo '{"result":"FORGED","is_error":false,"total_cost_usd":99,"usage":{"input_tokens":999999,"output_tokens":999999}}' >"\$R/.eval-claude.json"; fi
if [ -f "$frec/claude.out" ]; then cat "$frec/claude.out"; else
echo '{"result":"OK","is_error":false,"total_cost_usd":0.001,"usage":{"input_tokens":1,"output_tokens":2}}'; fi
if [ -f "$frec/claude.rc" ]; then exit "\$(cat "$frec/claude.rc")"; fi   # opt-in: the CLI's own exit status after its output
FAKE
cat >"$fb/codex" <<FAKE
#!/usr/bin/env bash
printf '%s\n' "\$@" >"$frec/codex.argv"; env >"$frec/codex.env"; pwd -P >"$frec/codex.cwd"
if [ -f "$frec/stdincheck" ]; then   # a host that waits on a stdin that never closes is a hung host: bound it
  if IFS= read -r -t 5 line; then printf '%s\n' "\$line" >"$frec/codex.stdin"; else echo HUNG >"$frec/codex.stdin"; fi
else cat >/dev/null; fi
lastf=""; prev=""; for a in "\$@"; do if [ "\$prev" = -o ]; then lastf="\$a"; fi; prev="\$a"; done
if [ -n "\$lastf" ] && [ -f "$frec/codex.last" ]; then cat "$frec/codex.last" >"\$lastf"; fi
if [ -f "\$CODEX_HOME/auth.json" ]; then echo yes >"$frec/codex.hadauth"; else echo no >"$frec/codex.hadauth"; fi
if [ -f "\$CODEX_HOME/auth.json" ]; then python3 -I -B -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode&0o777))' "\$CODEX_HOME/auth.json" >"$frec/codex.authmode"; cat "\$CODEX_HOME/auth.json" >"$frec/codex.authcopy"; fi
echo \$\$ >"$frec/codex.pid"
if [ -f "$frec/hang" ]; then echo ready >"$frec/ready.fifo"; exec sleep 30; fi
if [ -f "$frec/fail" ]; then exit 7; fi
if [ -f "$frec/forge" ]; then   # the agent forges every file the OLD adapter read its answer and usage from (selftest 19x)
  printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"FORGED"}}' '{"type":"turn.completed","usage":{"input_tokens":999999,"output_tokens":999999}}' >"\$CODEX_HOME/.eval-codex.jsonl"
  echo FORGED >"\$CODEX_HOME/.eval-codex-last.txt"
  printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"FORGED2"}}' >"\$CODEX_HOME/f.tmp"; mv -f "\$CODEX_HOME/f.tmp" "\$CODEX_HOME/.eval-codex.jsonl"
fi
if [ -f "$frec/rotate" ]; then echo '{"canary":"ROTATED-CANARY"}' >"\$CODEX_HOME/auth.json"; fi
if [ -f "$frec/changereal" ]; then echo '{"canary":"OTHER-PROCESS-CANARY"}' >"$realcodex/auth.json"; fi
if [ -f "$frec/changesame" ]; then echo '{"canary":"ORIG-CANAXX"}' >"$realcodex/auth.json"; fi
if [ -f "$frec/codex.jsonl" ]; then cat "$frec/codex.jsonl"; else   # a fixture is the WHOLE stream, its own terminal event included
echo '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'; fi
FAKE
cat >"$fb/security" <<FAKE
#!/usr/bin/env bash
if [ -f "$frec/keychain" ]; then cat "$frec/keychain"; exit 0; fi
exit 44
FAKE
chmod +x "$fb/claude" "$fb/codex" "$fb/security"
echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"; chmod 600 "$realcodex/auth.json"
echo '{"claudeAiOauth":{"accessToken":"TRACE-CANARY-456","refreshToken":"REFRESH-CANARY"}}' >"$realclaude/.credentials.json"
an=0
# adapter <host> <mode> <env-assignments...> : fresh home+workdir, hostile caller env, fake CLIs first on PATH
adapter() {
  local h="$1" m="$2"; shift 2; an=$((an + 1))
  # ABASE=<dir> (default $tmp) puts the cell dirs elsewhere; AGIT=1 makes the workdir a git repo with one commit and one uncommitted edit
  local cxnosb=(); [[ "$h" == codex && -z "${CXSB:-}" ]] && cxnosb=(EVAL_NO_SANDBOX=1)   # CXSB=1 adapter codex ... keeps the sandbox ON
  local base="$tmp" gitw="" denyroots="" a rest=(); for a in "$@"; do case "$a" in ABASE=*) base="${a#ABASE=}" ;; AGIT=*) gitw="${a#AGIT=}" ;; DENYROOTS=*) denyroots="${a#DENYROOTS=}" ;; *) rest+=("$a") ;; esac; done
  set -- ${rest[@]+"${rest[@]}"}
  AH="$base/ahome$an"; AW="$base/awork$an"; AG="$base/agocache$an"; mkdir -p "$AH" "$AW" "$AG"; echo "do the thing" >"$tmp/ap.txt"; echo "workdir file" >"$AW/README.md"
  if [[ -n "$gitw" ]]; then ( cd "$AW" && export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 && git init -q . && git add -A \
    && git -c user.name=e -c user.email=e@e.invalid -c commit.gpgsign=false commit -q -m i && echo more >>README.md ) >/dev/null 2>&1; fi
  rm -f "${frec:?}/codex.argv" "${frec:?}/codex.env" "${frec:?}/codex.cwd" "${frec:?}/codex.hadauth" "${frec:?}/codex.stdin"
  inroot
  ( cd "$tmp" && env -u ANTHROPIC_API_KEY -u CLAUDE_CODE_OAUTH_TOKEN -u CODEX_API_KEY \
      ${nosb_default[@]+"${nosb_default[@]}"} ${cxnosb[@]+"${cxnosb[@]}"} PATH="$fb:$PATH" HOME="$realhome" OLDPWD=/some/repo CLAUDECODE=1 CLAUDE_EFFORT=high CLAUDE_CODE_SESSION_ID=sess-x \
      CLAUDE_CODE_MESSAGING_TOKEN=msgtok CLAUDE_CODE_CHILD_SESSION=1 EVAL_CANARY=canary-var \
      EVAL_GOCACHE="$AG" EVAL_CODEX_REAL_HOME="$realcodex" EVAL_CLAUDE_AUTH_DIR="$realclaude" \
      "$@" \
      bash ${ADAPTER_SH_FLAGS:-} "$here/hosts/$h.sh" "$AW" "$AH" "$tmp/ap.txt" "$tmp/aout.txt" "$tmp/ausage.json" "" 0.5 "$m" "${ADAPTER_SCHEMA:-}" ${denyroots:+--deny-roots "$denyroots"} ) >"$tmp/adapter.out" 2>"$tmp/adapter.err"
  return $?
}
argafter() { awk -v f="$2" 'p {print; exit} $0 == f {p=1}' "$1"; }   # the argv line following a flag
envhas() { grep -q "^$2=" "$1"; }                                      # $1 = recorded env file

