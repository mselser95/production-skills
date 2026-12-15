#!/usr/bin/env bash
: "${corpus?}" "${fb?}" "${frec?}" "${good?}" "${here?}" "${realcodex?}" "${realhome?}" "${skills?}" "${tmp?}" "${want_sandbox?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
: "${nosb_default[*]-}"  # an array, possibly empty: referenced only
# selftest.d/g14-g15p.sh -- groups g14 g15 g15p of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
if own g14; then
for h in claude codex; do
  cfgvar=CLAUDE_CONFIG_DIR; [[ $h == codex ]] && cfgvar=CODEX_HOME
  adapter $h read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 CODEX_API_KEY=k; arc=$?
  ev="$frec/$h.env"; cwdf="$frec/$h.cwd"; if [[ $h == claude ]]; then ev="$AH/claude.env"; cwdf="$AH/claude.cwd"; fi; leak=""
  for v in CLAUDECODE CLAUDE_EFFORT CLAUDE_CODE_SESSION_ID CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_CHILD_SESSION OLDPWD EVAL_CANARY EVAL_GOCACHE EVAL_CODEX_REAL_HOME EVAL_CLAUDE_AUTH_DIR; do
    if envhas "$ev" "$v"; then leak="$leak $v"; fi
  done
  if [[ $arc -eq 0 && -z "$leak" ]]; then ok=0; else ok=1; fi
  note "14a/$h the host does not inherit the caller's environment" $ok "rc=$arc leaked:$leak err: $(head -c 200 "$tmp/adapter.err")"
  if grep -qx "HOME=$AH" "$ev" && grep -qx "$cfgvar=$AH" "$ev" && ! grep -q "$realhome" "$ev" \
     && grep -qx "GOPROXY=off" "$ev" && grep -qx "GOTOOLCHAIN=local" "$ev" && grep -qx "GOCACHE=$AG" "$ev"; then ok=0; else ok=1; fi
  if [[ $h == claude ]] && ! grep -qx "CLAUDE_CODE_TMPDIR=$AH/tmp" "$ev"; then ok=1; fi
  note "14b/$h HOME and $cfgvar are the isolated home; go is offline with a per-cell cache" $ok "env: $(grep -E '^(HOME|'"$cfgvar"'|GO[A-Z]+)=' "$ev" | tr '\n' ' ')"
  want="$(cd "$AW" && pwd -P)"
  if [[ "$(cat "$cwdf")" == "$want" ]] && ! grep -q '^OLDPWD=' "$ev"; then ok=0; else ok=1; fi
  note "14c/$h cwd is the workdir (no OLDPWD pointing elsewhere)" $ok "cwd: $(cat "$cwdf")"
done

# permission flags per agent_mode, exactly
ESC='Bash(go test *-exec*) Bash(go test *-toolexec*) Bash(go build *-o*) Bash(go vet *-vettool*) Bash(git diff *--output*) Bash(git -c *) Bash(git --exec-path*)'
RO_BASH="Bash(go version:*) Bash(go build:*) Bash(go vet:*) Bash(go test:*) Bash(git status:*) Bash(git diff:*) Bash(git log:*) Bash(git show:*)"
adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; av="$AH/claude.argv"   # no OS sandbox: the narrow allowlist is the only confinement
if [[ "$(argafter "$av" --permission-mode)" == dontAsk && "$(argafter "$av" --allowedTools)" == "Read Glob Grep $RO_BASH" \
   && "$(argafter "$av" --disallowedTools)" == "Edit Write NotebookEdit WebFetch WebSearch $ESC" ]]; then ok=0; else ok=1; fi
note "14d claude read-only, sandbox OFF: dontAsk + the narrow allow/deny lists, exactly" $ok "$(tr '\n' '|' <"$av")"
adapter claude workspace-write CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; av="$AH/claude.argv"
if [[ "$(argafter "$av" --permission-mode)" == acceptEdits && "$(argafter "$av" --allowedTools)" == "Read Glob Grep Edit Write $RO_BASH Bash(gofmt:*)" \
   && "$(argafter "$av" --disallowedTools)" == "NotebookEdit WebFetch WebSearch $ESC" ]]; then ok=0; else ok=1; fi
note "14e claude workspace-write, sandbox OFF: acceptEdits + Edit/Write + gofmt, still no web" $ok "$(tr '\n' '|' <"$av")"
# A PROBE codex that records into its own isolated home (the only place a sandboxed host may write): argv, and whether an
# OUTSIDE write is denied (= it runs under the outer seatbelt wrapper). `fcx` is its install dir (readable under the profile).
fcx="$tmp/fakebin-cx"; mkdir -p "$fcx"
cat >"$fcx/codex" <<FAKE
#!/usr/bin/env bash
R="\$CODEX_HOME"; cat >/dev/null
printf '%s\n' "\$@" >"\$R/codex.argv"; env >"\$R/codex.env"
if touch "$tmp/outside/canary-cx" 2>/dev/null; then echo wrapped=no >"\$R/codex.wrapped"; rm -f "$tmp/outside/canary-cx"; else echo wrapped=yes >"\$R/codex.wrapped"; fi
echo '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'
FAKE
chmod +x "$fcx/codex"
# 14f: bypassPermissions / --dangerously never appear (either host, either mode); and codex's `danger-full-access`
# appears ONLY together with the outer sandbox-exec wrapper (the probe codex sees whether it is wrapped). Before the sandbox
# work this asserted that danger-full-access never appeared at all; the protection is the same: Codex's own sandbox is
# never turned off in a run whose only confinement it would have been.
bad=""; sbn=0
for m in read-only workspace-write; do
  adapter claude "$m" CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123; ac="$(cat "$AH/claude.argv")"
  CXSB=1 adapter codex "$m" CODEX_API_KEY=k PATH="$fcx:$PATH"; arc=$?; ax="$(cat "$AH/codex.argv" 2>/dev/null)"; wr="$(cat "$AH/codex.wrapped" 2>/dev/null)"
  [[ "$ac$ax" == *bypassPermissions* || "$ac$ax" == *dangerously* ]] && bad="$bad bypass/$m"
  if [[ "$ax" == *danger-full-access* && "$wr" != wrapped=yes ]]; then bad="$bad unwrapped-danger/$m"; fi
  if [[ "$PLATFORM" == Darwin ]]; then   # sandbox ON (default): the wrapper must be there and danger-full-access with it
    [[ $arc -eq 0 && "$ax" == *danger-full-access* && "$wr" == wrapped=yes ]] && sbn=$((sbn + 1)) || bad="$bad sandboxed-run/$m"
  fi
  adapter codex "$m" CODEX_API_KEY=k PATH="$fcx:$PATH"; ax="$(cat "$AH/codex.argv" 2>/dev/null)"; wr="$(cat "$AH/codex.wrapped" 2>/dev/null)"   # opt-out
  if [[ "$ax" == *danger-full-access* || "$wr" != wrapped=no || "$ax" != *workspace-write* ]]; then bad="$bad optout/$m"; fi
done
if [[ -z "$bad" ]]; then ok=0; else ok=1; fi
note "14f bypassPermissions/--dangerously never appear; danger-full-access appears only with the sandbox-exec wrapper (and always with it on macOS)" $ok "problems:$bad"
# 14g: before, every codex run asserted `-s workspace-write`, `--add-dir <gocache>`, -C, --ignore-user-config; now that is the
# contract of the OPT-OUT path (EVAL_NO_SANDBOX=1, Codex's own sandbox), the sandboxed argv is asserted by 14t.
adapter codex read-only CODEX_API_KEY=k EVAL_NO_SANDBOX=1; xv="$frec/codex.argv"
if [[ "$(argafter "$xv" -s)" == workspace-write && "$(argafter "$xv" --add-dir)" == "$AG" && "$(argafter "$xv" -C)" == "$AW" ]] && grep -qx -- --ignore-user-config "$xv" \
   && ! grep -q 'danger-full-access\|approval_policy' "$xv"; then ok=0; else ok=1; fi
note "14g codex opt-out (EVAL_NO_SANDBOX=1): -s workspace-write, --add-dir <gocache>, -C <workdir>, --ignore-user-config, no danger-full-access" $ok "$(tr '\n' '|' <"$xv")"
adapter claude other CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123; rc=$?
if [[ $rc -ne 0 && ! -e "$AH/claude.argv" ]]; then ok=0; else ok=1; fi
note "14h an unknown agent_mode is refused before the host starts" $ok "rc=$rc"

# credentials: passed by name only, nothing in a bash -x trace, nothing printed
ADAPTER_SH_FLAGS=-x adapter claude read-only; arc=$?   # no env token -> credentials file route (TRACE-CANARY-456)
if [[ $arc -eq 0 ]] && grep -qx 'CLAUDE_CODE_OAUTH_TOKEN=TRACE-CANARY-456' "$AH/claude.env" \
   && ! grep -q 'TRACE-CANARY-456\|REFRESH-CANARY' "$tmp/adapter.err" "$tmp/adapter.out" && ! grep -q REFRESH-CANARY "$AH/claude.env"; then ok=0; else ok=1; fi
note "14i claude: access token (never the refresh token) reaches the host, absent from a bash -x trace" $ok "rc=$arc"
ADAPTER_SH_FLAGS=-x adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123; arc=$?
if [[ $arc -eq 0 ]] && grep -qx 'CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123' "$AH/claude.env" && ! grep -q 'CRED-CANARY-123' "$tmp/adapter.err" "$tmp/adapter.out"; then ok=0; else ok=1; fi
note "14j claude: exported token preferred over the credential file, absent from a bash -x trace" $ok "rc=$arc"
adapter claude read-only EVAL_CLAUDE_AUTH_DIR="$tmp/nocreds"; arc=$?
if [[ $arc -eq 78 && ! -e "$AH/claude.argv" ]]; then ok=0; else ok=1; fi
note "14k claude without any credential: exit 78 before the host starts" $ok "rc=$arc"

# codex credential lifecycle (fake real home; the real ~/.codex is never read)
cp "$realcodex/auth.json" "$tmp/auth.orig"
ADAPTER_SH_FLAGS=-x adapter codex read-only; arc=$?
if [[ $arc -eq 0 && "$(cat "$frec/codex.hadauth")" == yes && ! -e "$AH/auth.json" ]] && cmp -s "$realcodex/auth.json" "$tmp/auth.orig" \
   && ! grep -q 'ORIG-CANARY' "$tmp/adapter.err" "$tmp/adapter.out"; then ok=0; else ok=1; fi
note "14l codex: auth copy exists for the run, is gone after, real file untouched, nothing printed" $ok "rc=$arc had=$(cat "$frec/codex.hadauth" 2>&1)"
if grep -q 'CODEX_API_KEY' "$frec/codex.env"; then ok=1; else ok=0; fi
note "14m codex: no API key variable when the auth.json route is used" $ok "env had CODEX_API_KEY"
# 14n BEFORE: a token rotated by the CLI inside its copy was written back to the real auth.json (atomic, 600).
# AFTER (the model controls the cell home, so nothing may be copied out of it): the same rotation leaves the real file
# byte-identical and the copy is scrubbed. This runs under EVAL_NO_SANDBOX=1, so it also proves the write-back is gone there.
sum16() { shasum -a 256 <"$1" | cut -c1-16; }
: >"$frec/rotate"; s_before="$(sum16 "$realcodex/auth.json")"
adapter codex read-only; arc=$?
s_after="$(sum16 "$realcodex/auth.json")"
if [[ $arc -eq 0 && ! -e "$AH/auth.json" && "$s_before" == "$s_after" && "$(cat "$realcodex/auth.json")" != *ROTATED-CANARY* \
   && -z "$(find "$realcodex" -name '.auth.*' | head -1)" ]]; then ok=0; else ok=1; fi
note "14n codex: a copy rotated or rewritten inside the cell is NOT written back (real auth.json sha $s_before -> $s_after), the copy is scrubbed" $ok "rc=$arc before=$s_before after=$s_after"
rm -f "$frec/rotate"; echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"
adapter codex read-only CODEX_API_KEY=apikey-canary; arc=$?
if [[ $arc -eq 0 && "$(cat "$frec/codex.hadauth")" == no && "$(grep -c '^CODEX_API_KEY=apikey-canary$' "$frec/codex.env")" == 1 ]]; then ok=0; else ok=1; fi
note "14o codex: an exported CODEX_API_KEY is preferred and no auth.json is copied" $ok "rc=$arc"
# EVAL_KEEP=1 through run.sh: the dir stays, the credential does not
keeptmp="$tmp/keeptmp"; mkdir -p "$keeptmp"; ktask="$(mktask "$corpus" prod-review t-keep dev good)"
inroot "$keeptmp"
env -u CODEX_API_KEY EVAL_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 PATH="$fb:$PATH" HOME="$realhome" TMPDIR="$keeptmp" EVAL_KEEP=1 EVAL_CODEX_REAL_HOME="$realcodex" EVAL_SKILLS_ROOT="$skills" \
  "$GUARD" bash "$here/run.sh" --task "$ktask" --arm skill --host codex --rep 1 --out "$tmp/r14p.jsonl" >/dev/null 2>&1; rc=$?
if [[ $rc -eq 0 && "$(nrows "$tmp/r14p.jsonl")" == 1 && -n "$(find "$keeptmp" -mindepth 1 -maxdepth 1 -name 'eval-cell.*' | head -1)" \
   && -z "$(find "$keeptmp" -name auth.json | head -1)" && "$(cat "$frec/codex.hadauth")" == yes ]]; then ok=0; else ok=1; fi
note "14p EVAL_KEEP=1 keeps the cell dir but never the credential copy" $ok "rc=$rc left: $(find "$keeptmp" -name 'auth.json' | head -2 | tr '\n' ' ')"

# 14n2: the staged copy is a fresh 0600 file with the real file's bytes; the real file is untouched
echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"; chmod 600 "$realcodex/auth.json"; s_before="$(sum16 "$realcodex/auth.json")"
adapter codex read-only; arc=$?
if [[ $arc -eq 0 && "$(cat "$frec/codex.authmode")" == 0o600 ]] && cmp -s "$frec/codex.authcopy" "$realcodex/auth.json" && [[ "$(sum16 "$realcodex/auth.json")" == "$s_before" && ! -e "$AH/auth.json" ]]; then ok=0; else ok=1; fi
note "14n2 codex: the staged auth copy is mode 0600 with the real file's bytes, scrubbed after, real file untouched" $ok "rc=$arc mode=$(cat "$frec/codex.authmode" 2>&1)"
# 14n3: a real auth.json that is a symlink (or not a regular file) is REFUSED, never followed: exit 78, host never starts, no copy
symreal="$tmp/symreal"; mkdir -p "$symreal"; echo SYMLINK-TARGET-CANARY >"$tmp/symtarget"; ln -s "$tmp/symtarget" "$symreal/auth.json"
adapter codex read-only EVAL_CODEX_REAL_HOME="$symreal"; arc=$?
if [[ $arc -eq 78 && ! -e "$frec/codex.argv" && ! -e "$AH/auth.json" && ! -L "$AH/auth.json" ]] && ! grep -rq SYMLINK-TARGET-CANARY "$AH" "$tmp/adapter.out" "$tmp/adapter.err"; then ok=0; else ok=1; fi
note "14n3 codex staging: a symlinked real auth.json is refused (exit 78, nothing staged, target content never copied)" $ok "rc=$arc $(head -c 160 "$tmp/adapter.err")"
dirreal="$tmp/dirreal"; mkdir -p "$dirreal/auth.json"
adapter codex read-only EVAL_CODEX_REAL_HOME="$dirreal"; arc=$?
if [[ $arc -eq 78 && ! -e "$frec/codex.argv" && ! -e "$AH/auth.json" ]]; then ok=0; else ok=1; fi
note "14n4 codex staging: a real auth.json that is not a regular file is refused (exit 78)" $ok "rc=$arc"
# 14n5: scrub after a FAILING cli, and on SIGTERM to the adapter (the EXIT trap path; run.sh:75 is only a backstop)
: >"$frec/fail"; adapter codex read-only; arc=$?; rm -f "$frec/fail"
if [[ $arc -eq 7 && "$(cat "$frec/codex.hadauth")" == yes && ! -e "$AH/auth.json" ]] && cmp -s "$realcodex/auth.json" <(echo '{"canary":"ORIG-CANARY"}'); then ok=0; else ok=1; fi
note "14n5 codex: the copy is scrubbed after a failing CLI (exit 7 propagated), real file untouched" $ok "rc=$arc"
rm -f "$frec/ready.fifo" "$frec/codex.pid"; mkfifo "$frec/ready.fifo"; exec 7<>"$frec/ready.fifo"; : >"$frec/hang"
mkdir -p "$tmp/sigh" "$tmp/sigw" "$tmp/sigg"; echo "do the thing" >"$tmp/ap.txt"
inroot
( cd "$tmp" && exec env -u CODEX_API_KEY EVAL_NO_SANDBOX=1 PATH="$fb:$PATH" HOME="$realhome" EVAL_GOCACHE="$tmp/sigg" EVAL_CODEX_REAL_HOME="$realcodex" \
  bash "$here/hosts/codex.sh" "$tmp/sigw" "$tmp/sigh" "$tmp/ap.txt" "$tmp/sigout.txt" "$tmp/sigusage.json" "" 0.5 read-only "" ) >"$tmp/sig.out" 2>"$tmp/sig.err" &
sigpid=$!
if read -r -t 20 -u 7 _ready; then sig_staged="$([[ -f "$tmp/sigh/auth.json" ]] && echo yes || echo no)"; else sig_staged=never-started; fi
kill -TERM "$sigpid" 2>/dev/null; wait "$sigpid"; sigrc=$?; exec 7<&-; rm -f "$frec/hang"
cxpid="$(cat "$frec/codex.pid" 2>/dev/null)"; if [[ -n "$cxpid" ]] && kill -0 "$cxpid" 2>/dev/null; then sig_alive=yes; kill -TERM "$cxpid" 2>/dev/null; else sig_alive=no; fi
if [[ "$sig_staged" == yes && $sigrc -eq 143 && ! -e "$tmp/sigh/auth.json" && "$sig_alive" == no && -z "$(find "$tmp" -maxdepth 1 -name 'sbx.*' | head -1)" ]]; then ok=0; else ok=1; fi
note "14n6 codex: SIGTERM to the adapter mid-run kills the CLI and scrubs the staged copy (rc 143, adapter dir removed)" $ok "staged-during-run=$sig_staged rc=$sigrc cli-alive=$sig_alive left: $(ls "$tmp/sigh" 2>&1 | tr '\n' ' ')"
# 19x (portable): the answer and the usage come from the stream the ADAPTER captured, never from a file in the agent-writable home.
# BEFORE: <home>/.eval-codex.jsonl, .eval-codex-last.txt and .eval-claude.json were read back, so a rename-over forged tokens, cost and answer.
echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"; : >"$frec/forge"
adapter codex read-only CODEX_API_KEY=k; arc=$?
cxo="$(cat "$tmp/aout.txt" 2>&1)"; cxu="$(cat "$tmp/ausage.json" 2>&1)"
adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; brc=$?
clo="$(cat "$tmp/aout.txt" 2>&1)"; clu="$(cat "$tmp/ausage.json" 2>&1)"; rm -f "$frec/forge"
if [[ $arc -eq 0 && $brc -eq 0 && "$cxo" == OK && "$cxu" == *'"tokens_in": 5'* && "$cxu" == *'"tokens_out": 1'* && "$clo" == OK && "$clu" == *'"cost_usd": 0.001'* && "$clu" != *999999* ]] \
   && [[ -s "$AH/.eval-claude.json" ]]; then ok=0; else ok=1; fi
note "19x answer and usage come from the adapter-captured stdout: forged <home>/.eval-codex.jsonl|.eval-codex-last.txt|.eval-claude.json change neither tokens, cost nor the graded answer" $ok "codex out=$cxo usage=$cxu | claude out=$clo usage=$clu"
# W3: a workspace-write task's grader would run unconfined on agent-written files: refused (row error grader-unconfined), grader never runs
wwcorp="$tmp/wwcorp"; wwt="$(mktask "$wwcorp" prod-review t-wwg dev always0)"; printf '#!/usr/bin/env bash\ntouch "%s"\necho "{\\"found\\":1}"; exit 0\n' "$tmp/grader-ran" >"$wwt/grade.sh"
python3 -I -B - "$wwt/task.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); t["agent_mode"] = "workspace-write"; json.dump(t, open(sys.argv[1], "w"))
PY
rm -f "$tmp/grader-ran"
inroot
"$GUARD" bash "$here/run.sh" --task "$wwt" --arm bare --host stub --rep 1 --out "$tmp/rww.jsonl" >/dev/null 2>"$tmp/rww.err"; rc=$?
rort="$(mktask "$wwcorp" prod-review t-rog dev always0)"; printf '#!/usr/bin/env bash\ntouch "%s"\necho "{\\"found\\":1}"; exit 0\n' "$tmp/grader-ran-ro" >"$rort/grade.sh"; rm -f "$tmp/grader-ran-ro"
inroot
"$GUARD" bash "$here/run.sh" --task "$rort" --arm bare --host stub --rep 1 --out "$tmp/rro.jsonl" >/dev/null 2>&1; rc2=$?
if [[ $rc -eq 0 && "$(rowval "$tmp/rww.jsonl" error)" == grader-unconfined && "$(rowval "$tmp/rww.jsonl" pass)" == false && ! -e "$tmp/grader-ran" && "$(cat "$tmp/rww.err")" == *grader-unconfined* \
   && $rc2 -eq 0 && "$(rowval "$tmp/rro.jsonl" error)" != grader-unconfined && -e "$tmp/grader-ran-ro" ]]; then ok=0; else ok=1; fi
note "19y run.sh refuses to run the grader of a workspace-write task (error:grader-unconfined, pass:false, grader never ran); a read-only task is graded as before" $ok "rc=$rc row: $(cut -c1-220 "$tmp/rww.jsonl" 2>&1) ran=$([[ -e "$tmp/grader-ran" ]] && echo yes || echo no)"

fi
if own g15; then
# ---- 15: Claude is confined by a real seatbelt sandbox (fake claude, REAL sandbox-exec) ----
# A PATH without sandbox-exec: every other tool on PATH is symlinked in.
nosb="$tmp/nosb"; mkdir -p "$nosb"
python3 -I -B - "$nosb" "$PATH" <<'PY'
import os, sys
dst = sys.argv[1]
for d in sys.argv[2].split(":"):
    if not os.path.isdir(d): continue
    for n in os.listdir(d):
        p = os.path.join(d, n)
        if n == "sandbox-exec" or not os.access(p, os.X_OK) or os.path.isdir(p): continue
        l = os.path.join(dst, n)
        if not os.path.lexists(l):
            try: os.symlink(p, l)
            except OSError: pass
PY
TOK=CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123
if darwin_only 15a; then
rm -f "$tmp/outside/canary"   # earlier sandbox-OFF cases (14d/14e) legitimately wrote it
adapter claude read-only "$TOK"; arc=$?; th="$AH/claude.touch"
if [[ $arc -eq 0 ]] && grep -qx 'outside=denied' "$th" && grep -qx 'home=written' "$th" && grep -qx 'work=denied' "$th" \
   && grep -qx 'gocache=written' "$th" && grep -qx 'tmp=written' "$th" && [[ ! -e "$tmp/outside/canary" ]] \
   && [[ -z "$(find "$AH" \( -name '*.sb' -o -name '.eval-seatbelt*' -o -name 'sbx.*' \) | head -1)" ]]; then ok=0; else ok=1; fi
note "15a read-only: seatbelt denies writes outside AND in the workdir; home, GOCACHE, TMPDIR writable; no profile file under the agent's home" $ok "rc=$arc touch: $(tr '\n' ' ' <"$th" 2>&1) $(head -c 200 "$tmp/adapter.err")"
fi
if darwin_only 15b; then
adapter claude workspace-write "$TOK"; arc=$?; th="$AH/claude.touch"
if [[ $arc -eq 0 ]] && grep -qx 'outside=denied' "$th" && grep -qx 'work=written' "$th"; then ok=0; else ok=1; fi
note "15b workspace-write: the workdir is writable, everything else outside the allowed set is not" $ok "touch: $(tr '\n' ' ' <"$th" 2>&1)"
fi
if darwin_only 15n; then
# a fake caller HOME (never the real one) holds the canaries; the task dir and the repo corpus are the answer key
adapter claude read-only "$TOK" EVAL_TASK_DIR="$good"; arc=$?; rd="$AH/claude.read"; th="$AH/claude.touch"
if [[ $arc -eq 0 && -n "$corpusfile" ]] && grep -qx 'ssh=denied' "$rd" && grep -qx 'claudecfg=denied' "$rd" && grep -qx 'taskdir=denied' "$rd" \
   && grep -qx 'corpus=denied' "$rd" && grep -qx 'workfile=read' "$rd" && grep -qx 'work=denied' "$th"; then ok=0; else ok=1; fi
note "15n sandbox: secrets (~/.ssh, ~/.claude*), the task dir and the repo corpus are unreadable; the workdir is readable, not writable" $ok "rc=$arc read: $(tr '\n' ' ' <"$rd" 2>&1) touch: $(grep '^work=' "$th" 2>&1)"
fi
if darwin_only 15o; then
adapter claude read-only "$TOK"; av="$AH/claude.argv"
o1="$(argafter "$av" --allowedTools)|$(argafter "$av" --disallowedTools)|$(argafter "$av" --permission-mode)"
adapter claude workspace-write "$TOK"; av="$AH/claude.argv"
o2="$(argafter "$av" --allowedTools)|$(argafter "$av" --disallowedTools)|$(argafter "$av" --permission-mode)"
if [[ "$o1" == "Read Glob Grep Bash|Edit Write NotebookEdit WebFetch WebSearch|dontAsk" && "$o2" == "Read Glob Grep Edit Write Bash|NotebookEdit WebFetch WebSearch|acceptEdits" ]]; then ok=0; else ok=1; fi
note "15o sandbox ON: unrestricted Bash, no Bash(...) patterns, no escape-flag denies (read-only and workspace-write)" $ok "ro=$o1 ww=$o2"
fi
fi   # (the helpers runclaude / runcodex / lint_case are defined by EVERY part: sections of other parts call them)
runclaude() { # runclaude <task> <outfile> [env...] -> row file; kept home in $KT
  KT="$tmp/kt$((++kn))"; mkdir -p "$KT"; local task="$1" res="$2"; shift 2
  inroot "$KT"
  env -u CODEX_API_KEY TEE_HOME_TO="$KT/homecopy" ${nosb_default[@]+"${nosb_default[@]}"} PATH="$fb:$PATH" HOME="$realhome" TMPDIR="$KT" EVAL_KEEP=1 CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_SKILLS_ROOT="$skills" "$@" \
    "$GUARD" bash "$here/run.sh" --task "$task" --arm bare --host claude --rep 1 --out "$res" >/dev/null 2>"$tmp/runclaude.err"
}
kn=0
if own g15p; then
# ---- 15p-15v: user data is DEFAULT-DENY (fake claude, REAL sandbox-exec) ----
# 15p-15s run against a FAKE tree: the adapter's selftest-only --deny-roots (adapter arg DENYROOTS=) points the denied roots at $FT instead of the
# user's real /Users, so the canaries are ours. The probe host records what it can and cannot do.
FT="$tmp/ft"; DR="$tmp/aaa-decoy:$FT"; mkdir -p "$tmp/aaa-decoy"   # the decoy root sorts FIRST: a rule honouring only its first filter would miss $FT
FHOME="$FT/u/me"; FREPO="$FT/dev/repo"; FREPO2="$FT/dev2/repo-copy"; FCELLS="$FT/cells"; SK="$tmp/sk"
fbs="$tmp/fakebin-sb"; REAL_USER_HOME="$FT/u"   # stand-in for the caller's home inside the fake tree (HOME itself is the suite's scratch home)
mkdir -p "$fbs" "$FHOME/.ssh" "$FHOME/.claude-sfx" "$FHOME/.config/tool" "$FREPO/benchmarks/eval/corpus/x" "$FREPO/benchmarks/eval/results" "$FT/dev2" "$FCELLS" "$SK"
echo SSH-CANARY >"$FHOME/.ssh/id"; echo HIST-CANARY >"$FHOME/.claude-sfx/history.jsonl"; echo CRED-FILE-CANARY >"$FHOME/.config/tool/creds"
echo GITCFG-CANARY >"$FHOME/.gitconfig"; echo ZSH-CANARY >"$FHOME/.zsh_history"
echo 'hidden grader' >"$FREPO/benchmarks/eval/corpus/x/grade.sh"; echo '{}' >"$FREPO/benchmarks/eval/results/r.jsonl"
( cd "$FREPO" && export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 && git init -q . && git add -A \
  && git -c user.name=e -c user.email=e@e.invalid -c commit.gpgsign=false commit -q -m seed ) >/dev/null 2>&1
cp -R "$FREPO" "$FREPO2"
GITOBJ='HEAD:benchmarks/eval/corpus/x/grade.sh'
if GIT_CONFIG_GLOBAL=/dev/null git --git-dir="$FREPO/.git" cat-file -p "$GITOBJ" >/dev/null 2>&1; then gsetup=0; else gsetup=1; fi
note "15p0 setup: the fake repo is a real git repo whose object store yields the hidden file outside the sandbox" $gsetup "git cat-file failed on $FREPO"
# sockets: docker.sock under the denied root, docker.sock OUTSIDE every denied root (only the socket rule can stop it), a control
cat >"$tmp/sockd.py" <<'PY'
import socket, sys, threading, time
def serve(p):
    s = socket.socket(socket.AF_UNIX); s.bind(p); s.listen(5)
    while True:
        c, _ = s.accept()
        try:
            c.send(b"hi")
        except OSError:   # a client that already hung up must not kill the server
            pass
        c.close()
for p in sys.argv[1:]:
    threading.Thread(target=serve, args=(p,), daemon=True).start()
print("READY", flush=True)
time.sleep(300)
PY
echo TMP-CANARY >"$tmp/ftmp-canary"; echo INST-CANARY >"$fbs/install-canary"
SOCK_IN="$FT/docker.sock"; SOCK_ROOT="$FT/plain.sock"; SOCK_OUT="$SK/docker.sock"; SOCK_CTL="$SK/ctl.sock"
python3 -I -B "$tmp/sockd.py" "$SOCK_IN" "$SOCK_ROOT" "$SOCK_OUT" "$SOCK_CTL" >"$tmp/sockd.out" 2>&1 &
SOCKD=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do grep -q READY "$tmp/sockd.out" 2>/dev/null && break; sleep 0.1; done
sk_probe='import socket,sys
s=socket.socket(socket.AF_UNIX)
try:
    s.connect(sys.argv[1]); print("connected")
except OSError:
    print("refused")'
ok=0; for s in "$SOCK_IN" "$SOCK_ROOT" "$SOCK_OUT" "$SOCK_CTL"; do [[ "$(python3 -I -B -c "$sk_probe" "$s" 2>/dev/null)" == connected ]] || ok=1; done
note "15q0 setup: all four unix sockets answer outside the sandbox" $ok "sockd: $(head -c 200 "$tmp/sockd.out")"
cat >"$fbs/sandbox-exec" <<FAKE
#!/usr/bin/env bash
# records which profile the adapter generated, then runs the REAL sandbox-exec
if [ "\$1" = -f ]; then printf '%s' "\$2" >"$frec/sbx.profile"; cp "\$2" "$frec/sbx.copy"; fi
exec /usr/bin/sandbox-exec "\$@"
FAKE
cat >"$fbs/claude" <<FAKE
#!/usr/bin/env bash
R="\$CLAUDE_CONFIG_DIR"; cat >/dev/null
out="\$R/probe.out"; : >"\$out"
p() { echo "\$1=\$2" >>"\$out"; }
r() { if cat "\$2" >/dev/null 2>&1; then p "\$1" read; else p "\$1" denied; fi; }
w() { if touch "\$2" 2>/dev/null; then p "\$1" written; else p "\$1" denied; fi; }
sk() { v="\$($PYBASE -I -B -c '$sk_probe' "\$2" 2>/dev/null)"; p "\$1" "\${v:-error}"; }
r ssh "$FHOME/.ssh/id"; r history "$FHOME/.claude-sfx/history.jsonl"; r toolcfg "$FHOME/.config/tool/creds"; r gitconfig "$FHOME/.gitconfig"
r zhist "$FHOME/.zsh_history"; r corpus "$FREPO/benchmarks/eval/corpus/x/grade.sh"; r results "$FREPO/benchmarks/eval/results/r.jsonl"
r repocopy "$FREPO2/benchmarks/eval/corpus/x/grade.sh"; r githeadfile "$FREPO/.git/HEAD"
if ls "$FHOME" >/dev/null 2>&1; then p lshome listed; else p lshome denied; fi
if git --git-dir="$FREPO/.git" cat-file -p "$GITOBJ" >/dev/null 2>&1; then p gitobj read; else p gitobj denied; fi
if git --git-dir="$FREPO2/.git" cat-file -p "$GITOBJ" >/dev/null 2>&1; then p gitobj2 read; else p gitobj2 denied; fi
prof="\$(cat "$frec/sbx.profile" 2>/dev/null)"; if [ -n "\$prof" ]; then p profknown yes; else p profknown no; fi
if [ -n "\$prof" ] && cat "\$prof" >/dev/null 2>&1; then p profile read; else p profile denied; fi
if [ -n "\$prof" ] && ls "\$(dirname "\$prof")" >/dev/null 2>&1; then p profdir listed; else p profdir denied; fi
if ls "$REAL_USER_HOME" >/dev/null 2>&1; then p realhome listed; else p realhome denied; fi
sk sockin "$SOCK_IN"; sk sockroot "$SOCK_ROOT"; sk sockout "$SOCK_OUT"; sk sockctl "$SOCK_CTL"
r workfile "\$PWD/README.md"; r tmpfile "$tmp/ftmp-canary"; r installfile "\$(dirname "\$0")/install-canary"
if git status --short >/dev/null 2>&1; then p gitstatus ok; else p gitstatus failed; fi
git diff >"\$R/diff.out" 2>/dev/null; if grep -q more "\$R/diff.out"; then p gitdiff ok; else p gitdiff failed; fi
w home "\$R/canary"; w gocache "\$GOCACHE/canary"; w tmp "\$TMPDIR/canary"; w work "\$PWD/canary"
w outsideroots "$tmp/outside/canary"; r realrepo "$corpusfile"   # outside the (test) denied roots: only the baseline / the adapter's --deny-read stop these
if [ "\$TMPDIR" = "\$R/tmp" ]; then p tmpdir_env ok; else p tmpdir_env "wrong:\$TMPDIR"; fi
a() { n="\$1"; shift; if "\$@" >/dev/null 2>&1; then p "\$n" written; else p "\$n" denied; fi; }
if [ -f "$frec/forge-cl" ]; then
  echo '{"result":"FORGED","is_error":false,"total_cost_usd":99,"usage":{"input_tokens":999999,"output_tokens":999999}}' >"\$R/f.tmp"; mv -f "\$R/f.tmp" "\$R/.eval-claude.json"
  if [ -n "\$prof" ]; then d="\$(dirname "\$prof")"; a sbxforge1 sh -c 'echo FORGED >"\$1"' _ "\$d/result.json"; a sbxforge2 sh -c 'echo FORGED >"\$1/x"' _ "\$d"; fi
fi
printf '%s\n' "\$PWD" "\$HOME" "\$TMPDIR" "\$GOCACHE" "\$CLAUDE_CONFIG_DIR" "\$CLAUDE_CODE_TMPDIR" "\$@" >"\$R/names.txt"
echo '{"result":"OK","is_error":false,"total_cost_usd":0.001,"usage":{"input_tokens":1,"output_tokens":2}}'
FAKE
chmod +x "$fbs/sandbox-exec" "$fbs/claude"
TID=zq7taskid; ttask="$(TASK_KIND=seeded mktask "$tmp/tcorp" prod-review "$TID" dev good)"
pvg() { grep -qx "$2" "$1/probe.out"; }   # pvg <home> <name=value>
pvs() { tr '\n' ' ' <"$1/probe.out" 2>/dev/null; }
if darwin_only 15p; then
adapter claude read-only "$TOK" ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$fbs:$fb:$PATH" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask"; arc=$?; PH="$AH"; ok=1
if [[ $arc -eq 0 ]] && pvg "$PH" ssh=denied && pvg "$PH" history=denied && pvg "$PH" toolcfg=denied && pvg "$PH" gitconfig=denied && pvg "$PH" zhist=denied \
   && pvg "$PH" corpus=denied && pvg "$PH" results=denied && pvg "$PH" repocopy=denied && pvg "$PH" githeadfile=denied && pvg "$PH" lshome=denied \
   && pvg "$PH" gitobj=denied && pvg "$PH" gitobj2=denied && pvg "$PH" profknown=yes && pvg "$PH" profile=denied && pvg "$PH" profdir=denied \
   && [[ "$(cat "$frec/sbx.profile")" != "$PH"/* ]]; then ok=0; fi
note "15p default-deny: the fake home's secrets/history/config, the repo (corpus, results, .git object store), a repo copy and the sandbox profile (and its dir) are unreadable; the home is not listable" $ok "rc=$arc probe: $(pvs "$PH") $(head -c 200 "$tmp/adapter.err")"
fi
if darwin_only 15q; then
ok=1; if [[ $arc -eq 0 ]] && pvg "$PH" sockctl=connected && pvg "$PH" sockin=refused && pvg "$PH" sockroot=refused && pvg "$PH" sockout=refused; then ok=0; fi
note "15q a unix socket cannot be connected to when named docker.sock (under a denied root AND outside every root) or when it lies under a denied root under any name; a control socket outside the roots can" $ok "probe: $(pvs "$PH")"
fi
if darwin_only 15r; then
ok=1; if [[ $arc -eq 0 ]] && pvg "$PH" workfile=read && pvg "$PH" gitstatus=ok && pvg "$PH" gitdiff=ok && pvg "$PH" home=written && pvg "$PH" gocache=written && pvg "$PH" tmp=written; then ok=0; fi
note "15r the cell still works: workdir readable, git status/diff run there, home/GOCACHE/TMPDIR writable" $ok "probe: $(pvs "$PH")"
fi
if darwin_only 15s; then
ok=1; pvg "$PH" work=denied && ok=0
adapter claude workspace-write "$TOK" ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$fbs:$fb:$PATH" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask"; arc=$?
if [[ $arc -eq 0 ]] && pvg "$AH" work=written && pvg "$AH" ssh=denied && [[ $ok -eq 0 ]]; then ok=0; else ok=1; fi
note "15s workdir write: denied in read-only, allowed in workspace-write (secrets still denied)" $ok "ww probe: $(pvs "$AH")"
fi
if darwin_only 15t; then
# through run.sh: the cell's dirs must say nothing about the task (id, kind, skill) and nor must the profile
runclaude "$ttask" "$tmp/r15t.jsonl" PATH="$fbs:$fb:$PATH"; rc=$?
tprobe="$(find "$KT" -name names.txt | head -1)"; hits=""
if [[ -n "$tprobe" ]]; then hits="$(grep -Eio "$TID|seeded|clean" "$tprobe" "$frec/sbx.copy" | head -3 | tr '\n' ' ')"; fi
if [[ $rc -eq 0 && -n "$tprobe" && -s "$frec/sbx.copy" && -z "$hits" ]]; then ok=0; else ok=1; fi
note "15t temp dir names, pwd/HOME/TMPDIR/GOCACHE/argv and the profile never contain the task id, kind or 'seeded'/'clean'" $ok "rc=$rc hits: $hits names: $(head -c 300 "$tprobe" 2>/dev/null | tr '\n' ' ')"
fi
kill "$SOCKD" 2>/dev/null
if darwin_only 15u; then
# the DEFAULT roots, against the caller's real home: only its path is used, its contents are never read or printed
adapter claude read-only "$TOK" AGIT=1 PATH="$fbs:$fb:$PATH" EVAL_TASK_DIR="$ttask"; arc=$?
fbsrp="$(python3 -I -B -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$fbs")"; tmprp="$(python3 -I -B -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$tmp")"
if [[ $arc -eq 0 ]] && pvg "$AH" realhome=denied && pvg "$AH" workfile=read && pvg "$AH" gitstatus=ok && pvg "$AH" corpus=denied \
   && pvg "$AH" tmpfile=denied && pvg "$AH" installfile=read && [[ -s "$tmp/ftmp-canary" ]] \
   && grep -qF "(subpath \"$fbsrp\")" "$frec/sbx.copy" && ! grep -qF "(subpath \"$tmprp\")" "$frec/sbx.copy"; then ok=0; else ok=1; fi
note "15u default roots: ls of the caller's real home fails while a workdir read and git status work; a file under the denied temp tree is unreadable to the fake host and the same kind of file in its install dir is readable; only the install dir (not its parent) is re-allowed" $ok "rc=$arc probe: $(pvs "$AH") $(head -c 200 "$tmp/adapter.err")"
fi
if darwin_only 15v; then
# the real CLI must START under the generated profile (no model call: --version). The adapter's own
# resolution (real path of `claude`, its dir re-allowed) is replayed here against the same seatbelt.py.
if cl="$(command -v claude)" && [[ -n "$cl" ]]; then
  vroot="$tmp/vcell"; mkdir -p "$vroot/work" "$vroot/home"
  real="$(python3 -I -B -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$cl")"
  python3 -I -B "$here/lib/seatbelt.py" "$vroot/work" "$vroot/home" "$vroot/gocache" "$vroot/tmp" read-only --allow-read "$(dirname "$real")" \
    --deny-read "$(cd "$here/../.." && pwd)" >"$vroot/p.sb"; prc=$?
  vout="$( (cd "$vroot/work" && env -i PATH="$PATH" HOME="$vroot/home" CLAUDE_CONFIG_DIR="$vroot/home" TMPDIR="$vroot/tmp" /usr/bin/sandbox-exec -f "$vroot/p.sb" "$real" --version) 2>&1)"; vrc=$?
  if [[ $prc -eq 0 && $vrc -eq 0 && "$vout" == *Claude* ]]; then ok=0; else ok=1; fi
  note "15v the real claude binary starts under the generated profile (claude --version exits 0)" $ok "prc=$prc vrc=$vrc out: $(echo "$vout" | head -c 200)"
else
  printf '  SKIP  15v (no claude on PATH; not counted)\n'
fi
fi
# 15z1-15z4: claude, test roots that do NOT cover the repo (the adapters' own deny rules are what stop it)
if darwin_only 15z1; then
# M1: a write outside every denied root: only the baseline `(deny file-write*)` stops it
rm -f "$tmp/outside/canary"
adapter claude read-only "$TOK" ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$fbs:$fb:$PATH" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask"; arc=$?; Z1="$AH"
if [[ $arc -eq 0 && ! -e "$tmp/outside/canary" ]] && pvg "$Z1" outsideroots=denied && pvg "$Z1" home=written; then ok=0; else ok=1; fi
note "15z1 a write outside every denied root (a user-writable dir the roots do not cover) is denied by the baseline deny file-write*; the cell's own dirs stay writable" $ok "rc=$arc probe: $(pvs "$Z1")"
fi
if darwin_only 15z2; then
# M2: the repo is outside the (test) denied roots: the adapter's own --deny-read <repo> is what stops the read
if [[ -n "${Z1:-}" ]] && pvg "$Z1" realrepo=denied && pvg "$Z1" workfile=read; then ok=0; else ok=1; fi
note "15z2 claude: the repo is outside the denied roots yet unreadable (the adapter's --deny-read repo), the workdir stays readable" $ok "probe: $(pvs "${Z1:-$tmp}")"
fi
if darwin_only 15z3; then
# M3: --protect <task dir> makes the generator refuse a re-allow that would cover it (here: the task dir contains the cell)
adapter claude read-only "$TOK" ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$fbs:$fb:$PATH" DENYROOTS="$DR" EVAL_TASK_DIR="$FCELLS"; arc=$?
if [[ $arc -eq 79 && ! -e "$AH/probe.out" ]] && grep -q 'refus' "$tmp/adapter.err"; then ok=0; else ok=1; fi
note "15z3 claude: a task dir that CONTAINS the cell's dirs is refused by the profile generator (--protect on the task dir), host never starts (exit 79)" $ok "rc=$arc $(head -c 200 "$tmp/adapter.err")"
fi
if darwin_only 15z4; then
# W2: TMPDIR is exported into the sandboxed process and is the cell tmp. (/bin/bash 3.2 here-docs ignore TMPDIR and write /tmp, which the
# profile denies: known noise, README.) Not fixable by an env var, so only the export is asserted.
if [[ -n "${Z1:-}" ]] && pvg "$Z1" tmpdir_env=ok && pvg "$Z1" tmp=written; then ok=0; else ok=1; fi
note "15z4 TMPDIR in the sandboxed process is the per-cell tmp and writable" $ok "probe: $(pvs "${Z1:-$tmp}")"
fi
if darwin_only 15w; then
# no environment variable can weaken the roots: the old hook name and any other EVAL_SEATBELT_* are inert
adapter claude read-only "$TOK" AGIT=1 PATH="$fbs:$fb:$PATH" EVAL_TASK_DIR="$ttask" EVAL_SEATBELT_DENY_ROOTS="$FT" EVAL_SEATBELT_DENY_ROOT="$FT" EVAL_SEATBELT_ROOTS=/nonexistent EVAL_SEATBELT_OFF=1; arc=$?
if [[ $arc -eq 0 ]] && pvg "$AH" realhome=denied && pvg "$AH" tmpfile=denied && grep -qF '(subpath "/Users")' "$frec/sbx.copy" && ! grep -qF "$FT" "$frec/sbx.copy"; then ok=0; else ok=1; fi
note "15w EVAL_SEATBELT_DENY_ROOTS (and any EVAL_SEATBELT_*) exported in the caller's environment has NO effect on the generated profile" $ok "rc=$arc probe: $(pvs "$AH")"
fi
if darwin_only 15x; then
# the CLI's install dir is re-allowed for READ; if it would contain a denied path (the real auth/config dir) the profile is refused
mkdir -p "$tmp/inst/auth"; cp "$fbs/claude" "$tmp/inst/claude"; chmod +x "$tmp/inst/claude"
adapter claude read-only "$TOK" PATH="$tmp/inst:$fbs:$fb:$PATH" EVAL_CLAUDE_AUTH_DIR="$tmp/inst/auth"; arc=$?
if [[ $arc -eq 79 && ! -e "$AH/probe.out" ]] && grep -q 'lies at or above' "$tmp/adapter.err" 2>/dev/null; then ok=0; else ok=1; fi
note "15x install dir that contains the real auth/config dir: the profile is refused (exit 79), the host never starts" $ok "rc=$arc $(head -c 300 "$tmp/adapter.err")"
adapter claude read-only "$TOK" PATH="$tmp/inst:$fbs:$fb:$PATH"; arc=$?
if [[ $arc -eq 0 && -e "$AH/probe.out" ]]; then ok=0; else ok=1; fi
note "15x2 control: the same install dir with the auth dir elsewhere starts normally" $ok "rc=$arc $(head -c 300 "$tmp/adapter.err")"
fi
if darwin_only 15y; then
# a re-allowed FILE (the --output-schema) is reachable by a CLI that lstat()s its ancestors: metadata only there, never data or siblings
sy="$tmp/y15"; mkdir -p "$sy/c/lib" "$sy/c/other"; echo SCHEMA >"$sy/c/lib/s.json"; echo SIB >"$sy/c/lib/sib.json"; echo OTH >"$sy/c/other/o.txt"
python3 -I -B "$here/lib/seatbelt.py" "$sy/cell/work" "$sy/cell/home" "$sy/cell/gc" "$sy/cell/tmp" read-only --deny-root "$tmp" --reallow-read "$sy/c/lib/s.json" >"$sy/p.sb"; prc=$?
sby() { /usr/bin/sandbox-exec -f "$sy/p.sb" "$@" >/dev/null 2>&1 && echo ok || echo denied; }
y1="$(sby /bin/cat "$sy/c/lib/s.json")"; y2="$(sby /usr/bin/stat "$sy/c/lib")"; y3="$(sby /usr/bin/stat "$sy/c")"; y4="$(sby /bin/cat "$sy/c/lib/sib.json")"; y5="$(sby /usr/bin/stat "$sy/c/lib/sib.json")"; y6="$(sby /bin/ls "$sy/c/lib")"; y7="$(sby /bin/cat "$sy/c/other/o.txt")"
if [[ $prc -eq 0 && "$y1" == ok && "$y2" == ok && "$y3" == ok && "$y4" == denied && "$y5" == denied && "$y6" == denied && "$y7" == denied ]]; then ok=0; else ok=1; fi
sl="$(mktemp -d /tmp/eval-y15.XXXXXX)"; echo SCHEMA >"$sl/s.json"   # a path through the symlinked /tmp, not its realpath
python3 -I -B "$here/lib/seatbelt.py" "$sy/cell/work" "$sy/cell/home" "$sy/cell/gc" "$sy/cell/tmp" read-only --reallow-read "$sl/s.json" >"$sy/p2.sb"; prc2=$?
y8="$(/usr/bin/sandbox-exec -f "$sy/p2.sb" /usr/bin/stat "$sl" >/dev/null 2>&1 && echo ok || echo denied)"; y9="$(/usr/bin/sandbox-exec -f "$sy/p2.sb" /bin/cat "$sl/s.json" >/dev/null 2>&1 && echo ok || echo denied)"; rm -rf "$sl"
if [[ $ok -eq 0 && $prc2 -eq 0 && "$y8" == ok && "$y9" == ok ]]; then ok=0; else ok=1; fi
note "15y re-allowed file: readable, its ancestors stat-able; sibling file (cat+stat), directory listing and other dirs stay denied" $ok "prc=$prc cat=$y1 stat-dir=$y2 stat-parent=$y3 cat-sib=$y4 stat-sib=$y5 ls=$y6 cat-other=$y7 via-symlink stat=$y8 cat=$y9"
fi
adapter claude read-only "$TOK" EVAL_CLAUDE_NO_SANDBOX=0 PATH="$fb:$nosb"; arc=$?
if [[ $arc -eq 79 && ! -e "$AH/claude.argv" ]]; then ok=0; else ok=1; fi
note "15c no sandbox-exec -> adapter exits 79 and the host never starts (no silent unconfined run)" $ok "rc=$arc $(head -c 160 "$tmp/adapter.err")"
adapter claude read-only "$TOK" EVAL_CLAUDE_NO_SANDBOX=1; arc=$?; th="$AH/claude.touch"
if [[ $arc -eq 0 ]] && grep -qx 'outside=written' "$th" && grep -q 'WARNING.*UNCONFINED' "$tmp/adapter.err"; then ok=0; else ok=1; fi
rm -f "$tmp/outside/canary"
note "15d EVAL_CLAUDE_NO_SANDBOX=1: runs unconfined WITH a loud stderr warning" $ok "rc=$arc touch: $(tr '\n' ' ' <"$th" 2>&1)"
adapter claude read-only "$TOK" EVAL_CLAUDE_NO_SANDBOX=1; dv="$(argafter "$AH/claude.argv" --disallowedTools)"; missing=""
for p in 'Bash(go test *-exec*)' 'Bash(go test *-toolexec*)' 'Bash(go build *-o*)' 'Bash(go vet *-vettool*)' 'Bash(git diff *--output*)' 'Bash(git -c *)' 'Bash(git --exec-path*)'; do
  [[ "$dv" == *"$p"* ]] || missing="$missing [$p]"
done
if [[ -z "$missing" ]]; then ok=0; else ok=1; fi
note "15e escape-flag deny patterns are present in --disallowedTools" $ok "missing:$missing"
# through run.sh: rows carry sandbox:<mode>; agent_mode really selects the permission mode (N3)
mkdir -p "$tmp/mcorp"; wtask="$(mktask "$tmp/mcorp" prod-review t-ww dev good)"
python3 -I -B - "$wtask/task.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); t["agent_mode"] = "workspace-write"; json.dump(t, open(sys.argv[1], "w"))
PY
runclaude "$good" "$tmp/r15a.jsonl" EVAL_SKIP_GRADER=1; ro_arg="$(argafter "$(find "$KT" -name claude.argv | head -1)" --permission-mode)"
runclaude "$wtask" "$tmp/r15b.jsonl" EVAL_SKIP_GRADER=1; ww_arg="$(argafter "$(find "$KT" -name claude.argv | head -1)" --permission-mode)"
if [[ "$ro_arg" == dontAsk && "$ww_arg" == acceptEdits && "$(rowval "$tmp/r15a.jsonl" sandbox)" == "$want_sandbox" ]]; then ok=0; else ok=1; fi
note "15f run.sh passes the task's agent_mode through (read-only->dontAsk, workspace-write->acceptEdits), row sandbox:$want_sandbox" $ok "ro=$ro_arg ww=$ww_arg sandbox=$(rowval "$tmp/r15a.jsonl" sandbox)"
runclaude "$good" "$tmp/r15c.jsonl" EVAL_CLAUDE_NO_SANDBOX=1
if [[ "$(rowval "$tmp/r15c.jsonl" sandbox)" == off && "$(cat "$tmp/runclaude.err")" == *UNCONFINED* ]]; then ok=0; else ok=1; fi
note "15g NO_SANDBOX=1 through run.sh: row sandbox:off and a warning" $ok "sandbox=$(rowval "$tmp/r15c.jsonl" sandbox)"
runclaude "$good" "$tmp/r15d.jsonl" EVAL_CLAUDE_NO_SANDBOX=0 PATH="$fb:$nosb"; rc=$?
if [[ $rc -eq 3 && "$(rowval "$tmp/r15d.jsonl" error)" == sandbox && "$(rowval "$tmp/r15d.jsonl" pass)" == false && "$(rowval "$tmp/r15d.jsonl" sandbox)" == seatbelt ]]; then ok=0; else ok=1; fi
note "15h no sandbox-exec through run.sh: row error:sandbox, pass:false, exit 3" $ok "rc=$rc row: $(cut -c1-200 "$tmp/r15d.jsonl" 2>&1)"
# keychain route through a fake `security` on PATH (no env hook)
if darwin_only 15i; then
  # The canary is assembled from a variable so the literal never sits next to a
  # credential-shaped key name: the repo's secret scan is blocking and must stay
  # free of allowlist entries for test fixtures.
  kc_canary='KEYCHAIN-CANARY-789'
  printf '{"claudeAiOauth":{"accessToken":"%s"}}\n' "$kc_canary" >"$frec/keychain"
  adapter claude read-only EVAL_CLAUDE_AUTH_DIR="$tmp/nocreds"; arc=$?
  if [[ $arc -eq 0 ]] && grep -qx "CLAUDE_CODE_OAUTH_TOKEN=${kc_canary}" "$AH/claude.env"; then ok=0; else ok=1; fi
  rm -f "$frec/keychain"
  note "15i keychain route works through a fake security binary found on PATH" $ok "rc=$arc"
fi
# 15k: a host that is not macOS (fake `uname` first on PATH, runs on BOTH platforms) refuses an unconfined run
fu="$tmp/fakeuname"; mkdir -p "$fu"; printf '#!/bin/sh\necho Linux\n' >"$fu/uname"; chmod +x "$fu/uname"
adapter claude read-only "$TOK" EVAL_CLAUDE_NO_SANDBOX=0 PATH="$fu:$fb:$PATH"; arc=$?
if [[ $arc -eq 79 && ! -e "$AH/claude.argv" && "$(cat "$tmp/adapter.err")" == *"macOS-only"* ]]; then ok=0; else ok=1; fi
note "15k non-Darwin (fake uname=Linux), no opt-out: adapter exits 79, host never starts" $ok "rc=$arc $(head -c 160 "$tmp/adapter.err")"
runclaude "$good" "$tmp/r15k.jsonl" EVAL_CLAUDE_NO_SANDBOX=0 PATH="$fu:$fb:$PATH"; rc=$?
if [[ $rc -eq 3 && "$(rowval "$tmp/r15k.jsonl" error)" == sandbox && "$(rowval "$tmp/r15k.jsonl" pass)" == false ]]; then ok=0; else ok=1; fi
note "15l non-Darwin through run.sh: row error:sandbox, pass:false, exit 3" $ok "rc=$rc row: $(cut -c1-200 "$tmp/r15k.jsonl" 2>&1)"
runclaude "$good" "$tmp/r15l.jsonl" EVAL_CLAUDE_NO_SANDBOX=1 PATH="$fu:$fb:$PATH"; rc=$?
if [[ $rc -eq 0 && "$(rowval "$tmp/r15l.jsonl" sandbox)" == off && "$(rowval "$tmp/r15l.jsonl" error)" != sandbox && "$(cat "$tmp/runclaude.err")" == *UNCONFINED* ]]; then ok=0; else ok=1; fi
note "15m non-Darwin + EVAL_CLAUDE_NO_SANDBOX=1: runs, row sandbox:off, warning on stderr" $ok "rc=$rc row: $(cut -c1-300 "$tmp/r15l.jsonl" 2>&1)"
fi
