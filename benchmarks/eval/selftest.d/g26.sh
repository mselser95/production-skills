#!/usr/bin/env bash
: "${here?}" "${skills?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g26.sh -- group g26 of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
if own g26; then
# ---- 26: the third review's warnings: HUP, the git-metadata digest, the host list, cell lifetime vs the sweep, a graded Codex pass ----
# Own fakes (hang-capable, pid-recording) first on PATH; path26 aborts the whole suite (exit 97) when codex/claude do not resolve into them.
S26="$tmp/s26"; mkdir -p "$S26/bin" "$S26/realcodex" "$S26/realclaude" "$S26/home"; S26_PATHCHK=0
S26CANARY="S26-CRED-CANARY-5521"
printf '{"canary":"%s"}\n' "$S26CANARY" >"$S26/realcodex/auth.json"; chmod 600 "$S26/realcodex/auth.json"
echo "do the thing" >"$S26/prompt.txt"
cat >"$S26/bin/codex" <<FAKE
#!/usr/bin/env bash
cat >/dev/null; : >"$S26/invoked" 2>/dev/null
if [ -f "$S26/hang" ]; then echo \$\$ >"$S26/cli.pid"; echo ready >"$S26/ready.fifo"; exec sleep 30; fi
echo '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'
FAKE
cat >"$S26/bin/claude" <<FAKE
#!/usr/bin/env bash
cat >/dev/null; : >"$S26/invoked" 2>/dev/null
if [ -f "$S26/hang" ]; then echo \$\$ >"$S26/cli.pid"; echo ready >"$S26/ready.fifo"; exec sleep 30; fi
echo '{"result":"OK","is_error":false,"total_cost_usd":0.001,"usage":{"input_tokens":1,"output_tokens":2}}'
FAKE
chmod +x "$S26/bin/codex" "$S26/bin/claude"
path26() {
  local c; c="$(PATH="$S26/bin:$PATH" command -v codex claude | tr '\n' ' ')"
  [[ "$c" == "$S26/bin/codex $S26/bin/claude " ]] || { echo "selftest: FATAL: codex/claude do not resolve into $S26/bin (got: $c)" >&2; exit 97; }
  S26_PATHCHK=$((S26_PATHCHK + 1))
}
# runhang26 <signal> <pid|group> <cmd...>: run cmd in the background (group: as the leader of its OWN session, so `kill -<sig> -<pgid>` from
# here is a terminal hangup that does not reach this test), wait for the fake CLI to say it is running, send the signal, collect:
# R26RC (exit code of cmd), R26READY, R26ALIVE (the fake CLI is still alive afterwards: it is killed here either way)
runhang26() {
  local sig="$1" tgt="$2" cxpid; shift 2
  rm -f "$S26/cli.pid" "$S26/ready.fifo"; mkfifo "$S26/ready.fifo"; exec 7<>"$S26/ready.fifo"; : >"$S26/hang"
  path26; inroot
  if [[ "$tgt" == group ]]; then python3 -I -B -c 'import os,sys;os.setsid();os.execvp(sys.argv[1],sys.argv[1:])' "$@" >"$S26/h.out" 2>"$S26/h.err" &
  else "$@" >"$S26/h.out" 2>"$S26/h.err" & fi
  local pid=$!
  if read -r -t 20 -u 7 _r; then R26READY=yes; else R26READY=never-started; fi
  if [[ "$tgt" == group ]]; then kill -s "$sig" -- "-$pid" 2>/dev/null; else kill -s "$sig" "$pid" 2>/dev/null; fi
  if [[ "$tgt" == group ]]; then wdstart "$pid" -; else wdstart "$pid"; fi
  wait "$pid"; R26RC=$?; wdstop; exec 7<&-; rm -f "$S26/hang"
  cxpid="$(cat "$S26/cli.pid" 2>/dev/null)"; R26ALIVE=no
  if [[ -n "$cxpid" ]] && kill -0 "$cxpid" 2>/dev/null; then R26ALIVE=yes; kill -TERM "$cxpid" 2>/dev/null; fi
}
s26dirs() { rm -rf "${S26:?}/${1:?}"; mkdir -p "$S26/$1/w" "$S26/$1/h" "$S26/$1/g"; }
# W1 a: HUP to the codex adapter mid-run (14n6 is the TERM twin): the CLI dies, the staged copy is gone, rc 129
s26dirs a1
runhang26 HUP pid env -u CODEX_API_KEY EVAL_NO_SANDBOX=1 PATH="$S26/bin:$PATH" HOME="$S26/home" EVAL_GOCACHE="$S26/a1/g" EVAL_CODEX_REAL_HOME="$S26/realcodex" \
  bash "$here/hosts/codex.sh" "$S26/a1/w" "$S26/a1/h" "$S26/prompt.txt" "$S26/a1/out" "$S26/a1/usage" "" 0.5 read-only ""
if [[ "$R26READY" == yes && $R26RC -eq 129 && "$R26ALIVE" == no && -z "$(grep -rl "$S26CANARY" "$S26/a1" 2>/dev/null)" && -z "$(find "$S26/a1" -maxdepth 1 -name 'sbx.*' | head -1)" ]]; then ok=0; else ok=1; fi
note "26a codex adapter: SIGHUP mid-run kills the CLI, scrubs the staged copy and the adapter dir, exit 129" $ok "ready=$R26READY rc=$R26RC cli-alive=$R26ALIVE left: $(find "$S26/a1" -mindepth 1 -maxdepth 2 | head -5 | tr '\n' ' ')"
# W1 b: the claude adapter ran limited.py in the FOREGROUND with no trap: TERM or HUP killed bash and left the watchdog + CLI running
for sg in TERM:143 HUP:129; do
  s26dirs b1
  runhang26 "${sg%%:*}" pid env -u ANTHROPIC_API_KEY EVAL_CLAUDE_NO_SANDBOX=1 CLAUDE_CODE_OAUTH_TOKEN="$S26CANARY-T" PATH="$S26/bin:$PATH" HOME="$S26/home" EVAL_GOCACHE="$S26/b1/g" \
    bash "$here/hosts/claude.sh" "$S26/b1/w" "$S26/b1/h" "$S26/prompt.txt" "$S26/b1/out" "$S26/b1/usage" "" 0.5 read-only ""
  if [[ "$R26READY" == yes && $R26RC -eq "${sg##*:}" && "$R26ALIVE" == no && -z "$(find "$S26/b1" -maxdepth 1 -name 'sbx.*' | head -1)" ]]; then ok=0; else ok=1; fi
  note "26b/${sg%%:*} claude adapter: ${sg%%:*} mid-run kills the CLI (its watchdog included) and removes the adapter dir, exit ${sg##*:}" $ok "ready=$R26READY rc=$R26RC cli-alive=$R26ALIVE left: $(find "$S26/b1" -mindepth 1 -maxdepth 1 | head -5 | tr '\n' ' ')"
done
# W1 c: HUP (and, as the control, TERM) to the watchdog itself: the child's group is killed and reaped, 129 / 143
for sg in HUP:129 TERM:143; do
  runhang26 "${sg%%:*}" pid python3 -I -B "$here/lib/limited.py" 60 -- "$S26/bin/codex"
  if [[ "$R26READY" == yes && $R26RC -eq "${sg##*:}" && "$R26ALIVE" == no ]]; then ok=0; else ok=1; fi
  note "26c/${sg%%:*} lib/limited.py: ${sg%%:*} to the watchdog kills the child's process group and exits ${sg##*:}" $ok "ready=$R26READY rc=$R26RC child-alive=$R26ALIVE"
done
# W1 d/e: run.sh. d = HUP to run.sh alone; e = HUP to the whole process group of run.sh (a terminal hangup: run.sh AND its watchdog get it, the
# adapter and the CLI are in their own sessions and do not). Either way: CLI dead, the cell gone, the credential nowhere, exit 129.
gt26="$(mktask "$S26/corp" prod-review t-hup dev always0)"
for hm in pid:d group:e; do
  rm -rf "$S26/t${hm##*:}"; mkdir -p "$S26/t${hm##*:}"
    # no GUARD here nor on the 26j run: they signal run.sh by its pid / read its pid, which the guard's timeout would change
  runhang26 HUP "${hm%%:*}" env CODEX_API_KEY="$S26CANARY-KEY-VALUE" EVAL_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 EVAL_CODEX_REAL_HOME="$S26/realcodex" PATH="$S26/bin:$PATH" HOME="$S26/home" \
    TMPDIR="$S26/t${hm##*:}" EVAL_SKILLS_ROOT="$skills" bash "$here/run.sh" --task "$gt26" --arm bare --host codex --rep 1 --out "$S26/hup${hm##*:}.jsonl"
  if [[ "$R26READY" == yes && $R26RC -eq 129 && "$R26ALIVE" == no && -z "$(find "$S26/t${hm##*:}" -mindepth 1 | head -1)" && -z "$(grep -rl "$S26CANARY" "$S26/t${hm##*:}" 2>/dev/null)" ]]; then ok=0; else ok=1; fi
  note "26${hm##*:} run.sh: SIGHUP to ${hm%%:*}$([[ ${hm%%:*} == group ]] && echo ' (the whole foreground group, as a hangup)') mid-run: CLI dead, cell removed, credential nowhere, exit 129" $ok "ready=$R26READY rc=$R26RC cli-alive=$R26ALIVE left: $(find "$S26/t${hm##*:}" -mindepth 1 -maxdepth 2 | head -4 | tr '\n' ' ') err: $(tail -n 2 "$S26/h.err" | cut -c1-160 | tr '\n' ' ')"
done

# ---- W4: the digest that decides workdir-tampered covers the git metadata of the WHOLE tree (stub host, sandbox n/a, graded: a mutation of
# the workdir while the host "ran" must give workdir-tampered, never a grade). Each script gets the workdir as $1.
gd26="$(mktask "$S26/gcorp" prod-review t-dig dev always0)"; mkdir -p "$S26/t4"
s26mut() { # s26mut <name> <script body>: write the mutation script
  { echo '#!/usr/bin/env bash'; echo 'export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1'; echo 'cd "$1" || exit 1'; printf '%s\n' "$2"; } >"$S26/m-$1.sh"
}
s26mut nested-config 'mkdir -p sub/.git; printf "[core]\n\tfsmonitor = false\n" >sub/.git/config'
s26mut nested-deep 'mkdir -p a/b/c/.git; echo x >a/b/c/.git/config'
s26mut gitfile 'mkdir -p sub; echo "gitdir: ../elsewhere" >sub/.git'
s26mut gitfile-link 'mkdir -p sub; ln -s /nonexistent-target sub/.git'
s26mut index 'echo new >new.txt; git add new.txt'
s26mut hook 'printf "#!/bin/sh\n" >.git/hooks/post-checkout; chmod +x .git/hooks/post-checkout'
s26mut info-attributes 'mkdir -p .git/info; echo "* filter=x" >.git/info/attributes'
s26mut alternates 'mkdir -p .git/objects/info; echo /nowhere >.git/objects/info/alternates'
s26mut subdir-gitattributes 'mkdir -p sub; echo "* filter=x" >sub/.gitattributes'
s26mut gitmodules 'printf "[submodule \"a\"]\n\tpath = a\n" >.gitmodules'
s26mut head 'echo "ref: refs/heads/other" >.git/HEAD'
s26mut ref 'git update-ref refs/heads/zz HEAD'
s26mut gitdir-config-worktree 'echo "[core]" >.git/config.worktree'
s26mut modules 'mkdir -p .git/modules/m/hooks; echo x >.git/modules/m/hooks/pre-commit'
# controls: content is not git metadata
s26mut ctl-untracked 'echo hi >untracked.txt; mkdir -p deep/dir; echo hi >deep/dir/f.txt; echo more >>README.md'
s26mut ctl-objects 'mkdir -p .git/objects/zz; echo junk >.git/objects/zz/obj'
for dm in nested-config nested-deep gitfile gitfile-link index hook info-attributes alternates subdir-gitattributes gitmodules head ref gitdir-config-worktree modules; do
  inroot; rm -f "$S26/dg-$dm.jsonl"
  env STUB_MODE=solve STUB_SOLVE_CMD="$S26/m-$dm.sh" TMPDIR="$S26/t4" EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$here/run.sh" --task "$gd26" --arm bare --host stub --rep 1 --out "$S26/dg-$dm.jsonl" >/dev/null 2>&1; rc=$?
  if [[ $rc -eq 0 && "$(rowval "$S26/dg-$dm.jsonl" error)" == workdir-tampered && "$(rowval "$S26/dg-$dm.jsonl" pass)" == false ]]; then ok=0; else ok=1; fi
  note "26f/$dm digest: '$dm' added while the CLI ran -> workdir-tampered, not graded" $ok "rc=$rc row: $(cut -c1-220 "$S26/dg-$dm.jsonl" 2>&1)"
done
for dm in ctl-untracked ctl-objects; do
  inroot; rm -f "$S26/dg-$dm.jsonl"
  env STUB_MODE=solve STUB_SOLVE_CMD="$S26/m-$dm.sh" TMPDIR="$S26/t4" EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$here/run.sh" --task "$gd26" --arm bare --host stub --rep 1 --out "$S26/dg-$dm.jsonl" >/dev/null 2>&1; rc=$?
  if [[ $rc -eq 0 && "$(rowval "$S26/dg-$dm.jsonl" error)" == "<absent>" && "$(rowval "$S26/dg-$dm.jsonl" pass)" == true ]]; then ok=0; else ok=1; fi
  note "26f/$dm digest control: $([[ $dm == ctl-objects ]] && echo 'a new loose object (objects/ is data, not covered)' || echo 'untracked and edited content files (not git metadata)') does NOT change it: graded, pass:true" $ok "rc=$rc row: $(cut -c1-220 "$S26/dg-$dm.jsonl" 2>&1)"
done
# the digest is read-only and deterministic: twice over the same tree gives the same value; a tree it cannot open gives no digest (the caller fails closed)
dw="$S26/dw"; rm -rf "$dw"; mkdir -p "$dw/sub"; ( cd "$dw" && export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 && git init -q . && echo a >f && git add -A && git -c user.name=e -c user.email=e@e.invalid commit -q -m i ) >/dev/null 2>&1
d1="$(python3 -I -B "$here/lib/scrub.py" gitdigest "$dw")"; d2="$(python3 -I -B "$here/lib/scrub.py" gitdigest "$dw")"; python3 -I -B "$here/lib/scrub.py" gitdigest "$S26/no-such-dir" >/dev/null 2>&1; drc=$?
ln -s "$dw" "$S26/dw-link"; python3 -I -B "$here/lib/scrub.py" gitdigest "$S26/dw-link" >/dev/null 2>&1; lrc=$?
if [[ ${#d1} -eq 64 && "$d1" == "$d2" && $drc -eq 1 && $lrc -eq 1 ]]; then ok=0; else ok=1; fi
note "26f/det digest: deterministic, 64 hex; a missing dir and a symlinked root give exit 1 and no digest" $ok "d1=$d1 d2=$d2 missing-rc=$drc symlink-rc=$lrc"

# ---- W5: the host is an explicit list; nothing is created for anything else
for hv in nope ../lib/live '' CODEX 'codex ' 'a/b' '..' 'stub.sh'; do
  rm -rf "$S26/t5"; mkdir -p "$S26/t5"; inroot "$S26/t5"; rm -f "$S26/r5.jsonl"
  env TMPDIR="$S26/t5" EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$here/run.sh" --task "$gd26" --arm bare --host "$hv" --rep 1 --out "$S26/r5.jsonl" >"$S26/r5.out" 2>"$S26/r5.err"; rc=$?
  if [[ $rc -eq 2 && -z "$(find "$S26/t5" -mindepth 1 | head -1)" && ! -e "$S26/r5.jsonl" ]] && grep -q 'host must be one of' "$S26/r5.err"; then ok=0; else ok=1; fi
  note "26g/host '$hv' is refused: exit 2, nothing created (no cell, no row)" $ok "rc=$rc left: $(find "$S26/t5" -mindepth 1 | head -2 | tr '\n' ' ') err: $(head -c 120 "$S26/r5.err")"
done
inroot; rm -f "$S26/r5.jsonl"
env TMPDIR="$S26/t5" EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$here/run.sh" --task "$gd26" --arm bare --host stub --rep 1 --preflight >/dev/null 2>&1; rc=$?
if [[ $rc -eq 0 ]]; then ok=0; else ok=1; fi
note "26g/control the listed host 'stub' still passes the check (preflight exit 0)" $ok "rc=$rc"

# ---- W7 (a): the longest possible cell must stay under the sweep floor minus the margin: timeout_s < 1170, so 1169 is the largest
for tv in 1169:0 1169.9:0 1170:2 3600:2 0:2 -5:2 1e9:2 \"abc\":2; do
  tk="$(TASK_TIMEOUT="${tv%%:*}" mktask "$S26/tcorp$RANDOM" prod-review t-to dev always0)"; inroot; rm -rf "$S26/t7a"; mkdir -p "$S26/t7a"
  env TMPDIR="$S26/t7a" EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$here/run.sh" --task "$tk" --arm bare --host stub --rep 1 --preflight >/dev/null 2>"$S26/r7.err"; rc=$?
  if [[ $rc -eq ${tv##*:} ]] && { [[ $rc -eq 0 ]] || [[ "$(grep -c . "$S26/r7.err")" == 1 ]]; } && [[ -z "$(find "$S26/t7a" -mindepth 1 | head -1)" ]]; then ok=0; else ok=1; fi
  note "26h/timeout_s=${tv%%:*} -> exit ${tv##*:} ($([[ ${tv##*:} == 0 ]] && echo accepted || echo 'refused, one line'))" $ok "rc=$rc err: $(head -c 200 "$S26/r7.err")"
done
# W7 (b): the sweep spares a cell whose marker names a live pid with its own start time; everything else follows the age rule
s26old() { mkdir -p "$1/home"; echo x >"$1/home/f"; [[ -n "${2:-}" ]] && printf '%s\n' "$2" >"$1/.eval-live"; python3 -I -B -c 'import os,sys,time;t=time.time()-5*3600;os.utime(sys.argv[1],(t,t))' "$1"; }
s26lstart() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//'; }
rm -rf "$S26/t7"; mkdir -p "$S26/t7"
sleep 300 & hl=$!; sleep 300 & hd=$!; hlst="$(s26lstart "$hl")"; hdst="$(s26lstart "$hd")"; kill -TERM "$hd" 2>/dev/null; wait "$hd" 2>/dev/null
s26old "$S26/t7/eval-cell.live" "$(printf '%s\n%s' "$hl" "$hlst")"
s26old "$S26/t7/eval-cell.dead" "$(printf '%s\n%s' "$hd" "$hdst")"
s26old "$S26/t7/eval-cell.reuse" "$(printf '%s\n%s' "$hl" "Mon Jan  1 00:00:00 2001")"
s26old "$S26/t7/eval-cell.nomarker" ""
s26old "$S26/t7/eval-cell.garbage" "not a marker"
s26old "$S26/t7/eval-cell.pidonly" "$hl"
s26old "$S26/t7/eval-cell.fresh" "$(printf '%s\n%s' "$hd" "$hdst")"; python3 -I -B -c 'import os,sys,time;os.utime(sys.argv[1],(time.time(),time.time()))' "$S26/t7/eval-cell.fresh"
inroot; env STUB_MODE=noop TMPDIR="$S26/t7" EVAL_SWEEP_MINUTES=30 EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$here/run.sh" --task "$gd26" --arm bare --host stub --rep 1 --out "$S26/r7.jsonl" >/dev/null 2>"$S26/r7s.err"
kill -TERM "$hl" 2>/dev/null; wait "$hl" 2>/dev/null
gone() { [[ ! -e "$S26/t7/eval-cell.$1" ]] && echo gone || echo kept; }
if [[ "$(gone live)" == kept && "$(gone dead)" == gone && "$(gone reuse)" == gone && "$(gone nomarker)" == gone && "$(gone garbage)" == gone && "$(gone pidonly)" == gone && "$(gone fresh)" == kept ]]; then ok=0; else ok=1; fi
note "26i sweep: an old cell whose marker names a LIVE pid with its own start time is kept; dead pid, reused pid (other start time), no/garbage/pid-only marker are swept; a fresh cell is kept" $ok "live=$(gone live) dead=$(gone dead) reuse=$(gone reuse) nomarker=$(gone nomarker) garbage=$(gone garbage) pidonly=$(gone pidonly) fresh=$(gone fresh)"
# the marker run.sh itself writes: its own pid (read from inside the run, while run.sh is alive) and that pid's start time
cat >"$S26/m-marker.sh" <<'EOF'
#!/usr/bin/env bash
cell="$(dirname "$1")"; cp "$cell/.eval-live" "$S26M/marker.copy"; pid="$(head -n 1 "$cell/.eval-live")"
LC_ALL=C ps -o lstart= -p "$pid" | sed 's/^ *//' >"$S26M/marker.start"; echo "$pid" >"$S26M/marker.pid"
EOF
# t7 still holds 26i's kept cells; the leak check below is `-newer marker.pid` by REAL mtime, and 26i stamps its fresh cell from the (forward-clock-shifted) python clock, so
# it would look newer: start from an empty dir so the check sees only the cell THIS run creates.
rm -rf "$S26/t7"; mkdir -p "$S26/t7"
inroot; rm -f "$S26/marker."*; env S26M="$S26" STUB_MODE=solve STUB_SOLVE_CMD="$S26/m-marker.sh" TMPDIR="$S26/t7" EVAL_SKILLS_ROOT="$skills" bash "$here/run.sh" --task "$gd26" --arm bare --host stub --rep 1 --out "$S26/r7m.jsonl" >/dev/null 2>&1 &
mp=$!; wdstart "$mp"; wait "$mp"; wdstop
if [[ "$(sed -n 1p "$S26/marker.copy" 2>/dev/null)" == "$mp" && "$(sed -n 1p "$S26/marker.pid" 2>/dev/null)" == "$mp" && -n "$(sed -n 2p "$S26/marker.copy")" && "$(sed -n 2p "$S26/marker.copy")" == "$(cat "$S26/marker.start")" ]] \
   && [[ -z "$(find "$S26/t7" -maxdepth 1 -name 'eval-cell.*' -newer "$S26/marker.pid" | head -1)" ]]; then ok=0; else ok=1; fi
note "26j run.sh writes its cell's .eval-live: its own pid and that pid's start time (as ps reports it while alive), and the cell is removed at the end" $ok "marker: $(tr '\n' '|' <"$S26/marker.copy" 2>&1) pid=$mp"

# ---- live.sh names the row's error class for exit 4 (never its content)
rm -rf "$S26/lv"; mkdir -p "$S26/lv"; cp -R "$here/lib" "$S26/lv/lib"
cat >"$S26/lv/run.sh" <<'EOF'
#!/usr/bin/env bash
out=""; pf=0; while [[ $# -gt 0 ]]; do case "$1" in --out) out="$2"; shift 2 ;; --preflight) pf=1; shift ;; *) shift ;; esac; done
[[ $pf -eq 1 ]] && exit 0
printf '{"error":"%s"}\n' "$FAKE_ERR" >>"$out"; exit 4
EOF
for le in 'scrub-failed: /secret/path/x' 'credential-in-output' 'credential-in-kept-files: 3 file(s)' 'credential-scan-failed'; do
  inroot; rm -rf "$S26/lres"
  env EVAL_LIVE=1 EVAL_HOSTS=stub N=1 EVAL_CORPUS="$S26/gcorp" EVAL_RESULTS_DIR="$S26/lres" FAKE_ERR="$le" HOME="$S26/home" bash "$S26/lv/lib/live.sh" >"$S26/lv.out" 2>"$S26/lv.err"; lrc=$?
  cls="${le%%:*}"
  if [[ $lrc -eq 4 ]] && grep -q "row error class: $cls;" "$S26/lv.err" && ! grep -q 'secret/path\|3 file' "$S26/lv.err" && ! grep -q 'credential copy could not be removed' "$S26/lv.err"; then ok=0; else ok=1; fi
  note "26k live.sh exit 4 names the row's error class '$cls' and nothing of the row beyond it" $ok "rc=$lrc err: $(grep 'STOP' "$S26/lv.err" | head -c 240)"
done

# ---- W6: a GRADED Codex pass: the fake codex under the REAL seatbelt adapter, read-only task -> graded, pass:true (macOS)
if darwin_only 26l; then
  inroot; rm -rf "$S26/t6"; mkdir -p "$S26/t6"; rm -f "$S26/r6.jsonl"; path26
  env CODEX_API_KEY=k EVAL_CODEX_REAL_HOME="$S26/realcodex" PATH="$S26/bin:$PATH" HOME="$S26/home" TMPDIR="$S26/t6" EVAL_SKILLS_ROOT="$skills" \
    "$GUARD" bash "$here/run.sh" --task "$gd26" --arm bare --host codex --rep 1 --out "$S26/r6.jsonl" >/dev/null 2>"$S26/r6.err"; rc=$?
  if [[ $rc -eq 0 && "$(rowval "$S26/r6.jsonl" pass)" == true && "$(rowval "$S26/r6.jsonl" sandbox)" == seatbelt && "$(rowval "$S26/r6.jsonl" error)" == "<absent>" && "$(rowval "$S26/r6.jsonl" host)" == codex ]]; then ok=0; else ok=1; fi
  note "26l codex under the real seatbelt adapter, read-only task: GRADED, pass:true, sandbox seatbelt (the cell is gradable on macOS)" $ok "rc=$rc row: $(cut -c1-260 "$S26/r6.jsonl" 2>&1) err: $(tail -n 2 "$S26/r6.err" | cut -c1-160 | tr '\n' ' ')"
fi
# Linux sibling: no seatbelt, so the codex adapter refuses before the CLI starts (error sandbox, exit 3, never graded); the unconfined-grader refusal
# for Codex's own sandbox is portable and already asserted by 21f2 (EVAL_NO_SANDBOX=1: grader-unconfined, host never started)
if [[ "$PLATFORM" != Darwin ]]; then
  inroot; rm -rf "$S26/t6"; mkdir -p "$S26/t6"; rm -f "$S26/r6.jsonl" "$S26/invoked"; path26
  env CODEX_API_KEY=k EVAL_CODEX_REAL_HOME="$S26/realcodex" PATH="$S26/bin:$PATH" HOME="$S26/home" TMPDIR="$S26/t6" EVAL_SKILLS_ROOT="$skills" \
    "$GUARD" bash "$here/run.sh" --task "$gd26" --arm bare --host codex --rep 1 --out "$S26/r6.jsonl" >/dev/null 2>"$S26/r6.err"; rc=$?
  if [[ $rc -eq 3 && "$(rowval "$S26/r6.jsonl" error)" == sandbox && "$(rowval "$S26/r6.jsonl" pass)" == false && ! -e "$S26/invoked" ]]; then ok=0; else ok=1; fi
  note "26m codex without a seatbelt, no opt-out: the adapter refuses (error sandbox, exit 3), the CLI is never started, nothing graded" $ok "rc=$rc row: $(cut -c1-260 "$S26/r6.jsonl" 2>&1)"
fi
# every run above resolved codex and claude into the section's own fakes
if (( S26_PATHCHK >= 8 )); then ok=0; else ok=1; fi
note "26z every run in this section resolved codex AND claude into $S26/bin first (checks: $S26_PATHCHK)" $ok "checks=$S26_PATHCHK"

fi
