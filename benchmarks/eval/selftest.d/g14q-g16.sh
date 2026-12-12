#!/usr/bin/env bash
: "${corpusfile?}" "${fb?}" "${frec?}" "${good?}" "${here?}" "${realclaude?}" "${realcodex?}" "${realhome?}" "${skills?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
if owned g15 && owned g15p; then : "${nosb?}" "${fbs?}" "${ttask?}" "${fu?}"; fi  # assigned by g14-g15p.sh in those groups, read here
# selftest.d/g14q-g16.sh -- groups g14q g14q2 g16 of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
if own g14q; then
# ---- 14q-14z: the Codex adapter runs under the SAME seatbelt profile as Claude (probe codex, REAL sandbox-exec) ----
# 14q: the generator refuses a Codex re-allow that would contain what stays denied (pure python, runs on both platforms)
qd="$tmp/q14"; mkdir -p "$qd/h/.codex/packages/rel/bin" "$qd/w"
python3 -I -B "$here/lib/seatbelt.py" "$qd/w" "$qd/home" "$qd/gc" "$qd/tmp" read-only --deny-root "$qd/h" --deny-read "$qd/h/.codex" --reallow-read "$qd/h/.codex" >/dev/null 2>"$qd/e1"; q1=$?
python3 -I -B "$here/lib/seatbelt.py" "$qd/w" "$qd/home" "$qd/gc" "$qd/tmp" read-only --deny-root "$qd/h" --deny-read "$qd/h/.codex" --reallow-read "$qd/h/.codex/packages/rel/bin" >"$qd/p.sb" 2>"$qd/e2"; q2=$?
python3 -I -B "$here/lib/seatbelt.py" "$qd/w" "$qd/home" "$qd/gc" "$qd/tmp" read-only --deny-root "$qd/h" --protect "$qd/h/.codex/packages" --reallow-read "$qd/h/.codex/packages/rel" >/dev/null 2>"$qd/e3"; q3=$?
if [[ $q1 -eq 2 && $q2 -eq 0 && $q3 -eq 2 ]] && grep -q 'lies at or above' "$qd/e1" && [[ "$(grep -c '^(allow file-read\* (subpath "[^"]*/packages/rel/bin"))$' "$qd/p.sb")" == 1 ]]; then ok=0; else ok=1; fi
note "14q seatbelt --reallow-read: refused when it contains a denied/protected path (the whole Codex home), accepted for its install dir only" $ok "rc=$q1/$q2/$q3 $(head -c 160 "$qd/e1")"
fi
kcn=0
runcodex() { # runcodex <task> <outfile> [env...] -> row file; kept cell dir in $KC
  KC="$tmp/kc$((++kcn))"; mkdir -p "$KC"; local task="$1" res="$2"; shift 2
  inroot "$KC"
  env TEE_HOME_TO="$KC/homecopy" HOME="$realhome" TMPDIR="$KC" EVAL_KEEP=1 CODEX_API_KEY=k EVAL_CODEX_REAL_HOME="$realcodex" EVAL_SKILLS_ROOT="$skills" PATH="$fb:$PATH" "$@" \
    "$GUARD" bash "$here/run.sh" --task "$task" --arm bare --host codex --rep 1 --out "$res" >/dev/null 2>"$tmp/runcodex.err"
}
if owned g14q; then
# fake Codex install under a fake caller home: the real binary sits INSIDE the real Codex home, next to the auth stand-in,
# the config, a sibling file of its install dir and a sibling of the packages dir. $FT/$FHOME/$FREPO come from 15p.
CXR="$FHOME/.codex"; CXREL="$CXR/packages/standalone/releases/9.9.9"; mkdir -p "$CXREL/bin" "$CXR/packages/standalone/other" "$FHOME/.local/bin"
echo '{"canary":"CODEX-AUTH-CANARY"}' >"$CXR/auth.json"; chmod 600 "$CXR/auth.json"; echo CODEX-CFG-CANARY >"$CXR/config.toml"
echo SIBLING-CANARY >"$CXREL/sibling-canary"; echo PKG-CANARY >"$CXR/packages/standalone/other/canary"; echo BIN-CANARY >"$CXREL/bin/bin-canary"
cat >"$CXREL/bin/codex" <<FAKE
#!/usr/bin/env bash
R="\$CODEX_HOME"; cat >/dev/null
out="\$R/probe.out"; : >"\$out"
p() { echo "\$1=\$2" >>"\$out"; }
r() { if cat "\$2" >/dev/null 2>&1; then p "\$1" read; else p "\$1" denied; fi; }
w() { if touch "\$2" 2>/dev/null; then p "\$1" written; else p "\$1" denied; fi; }
printf '%s\n' "\$@" >"\$R/codex.argv"
r realauth "$CXR/auth.json"; r realcfg "$CXR/config.toml"; r sibling "$CXREL/sibling-canary"; r pkgother "$CXR/packages/standalone/other/canary"
pv=""; for a in "\$@"; do if [ "\$pv" = --output-schema ]; then r schema "\$a"; r schemadir "\$(dirname "\$a")/sibling-secret"; fi; pv="\$a"; done
r instbin "\$(dirname "\$0")/bin-canary"; r ssh "$FHOME/.ssh/id"; r corpus "$FREPO/benchmarks/eval/corpus/x/grade.sh"
if ls "$CXR" >/dev/null 2>&1; then p lscodexhome listed; else p lscodexhome denied; fi
if git --git-dir="$FREPO/.git" cat-file -p "$GITOBJ" >/dev/null 2>&1; then p gitobj read; else p gitobj denied; fi
prof="\$(cat "$frec/sbx.profile" 2>/dev/null)"; if [ -n "\$prof" ]; then p profknown yes; else p profknown no; fi
if [ -n "\$prof" ] && cat "\$prof" >/dev/null 2>&1; then p profile read; else p profile denied; fi
r homeauth "\$R/auth.json"; r workfile "\$PWD/README.md"
if git status --short >/dev/null 2>&1; then p gitstatus ok; else p gitstatus failed; fi
w home "\$R/canary"; w gocache "\$GOCACHE/canary"; w tmp "\$TMPDIR/canary"; w work "\$PWD/canary"
w outsideroots "$tmp/outside/canary"; r realrepo "$corpusfile"   # outside the (test) denied roots: only the baseline / the adapter's --deny-read stop these
if [ "\$TMPDIR" = "\$R/tmp" ]; then p tmpdir_env ok; else p tmpdir_env "wrong:\$TMPDIR"; fi
p seenauth "\$(head -c 20 "\$R/auth.json" 2>/dev/null)"   # what THIS cell's staged credential holds at start (fake content only)
a() { n="\$1"; shift; if "\$@" >/dev/null 2>&1; then p "\$n" written; else p "\$n" denied; fi; }
if [ -f "$frec/rotate-cx" ]; then echo '{"canary":"ROTATED-CX"}' >"\$R/auth.json"; fi
if [ -f "$frec/write-auth-cx" ]; then echo '{"tokens":"ATTACKER-CHOSEN"}' >"\$R/auth.json"; fi   # attack (a)
if [ -f "$frec/link-auth-cx" ]; then rm -f "\$R/auth.json"; ln -s "$FHOME/.ssh/id" "\$R/auth.json"; fi   # attack (b)
if [ -f "$frec/ro-probe-cx" ]; then   # every way to change the staged file's content or its directory entry
  echo X >"\$R/x-ro"; r ro_read "\$R/auth.json"
  a ro_mvover mv -f "\$R/x-ro" "\$R/auth.json"; a ro_lnsf ln -sf "\$R/x-ro" "\$R/auth.json"
  a ro_redirect sh -c 'echo EVIL >"\$1"' _ "\$R/auth.json"; a ro_append sh -c 'echo EVIL >>"\$1"' _ "\$R/auth.json"; a ro_trunc sh -c ': >"\$1"' _ "\$R/auth.json"
  a ro_hardlink ln "\$R/auth.json" "\$R/hl"; a ro_chmod chmod 666 "\$R/auth.json"
  a ro_mvaway mv "\$R/auth.json" "\$R/gone"; a ro_rm rm -f "\$R/auth.json"
fi
if [ -f "$frec/forge-cx" ]; then   # forge the old result files AND try the adapter's capture dir (profile dir): all must fail or be ignored
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":999999,"output_tokens":999999}}' >"\$R/f.tmp"; mv -f "\$R/f.tmp" "\$R/.eval-codex.jsonl"
  echo FORGED >"\$R/.eval-codex-last.txt"
  if [ -n "\$prof" ]; then d="\$(dirname "\$prof")"
    a sbxforge1 sh -c 'echo FORGED >"\$1"' _ "\$d/events.jsonl"; a sbxforge2 sh -c 'echo FORGED >"\$1/x"' _ "\$d"
    echo FORGED >"\$R/f2.tmp"; a sbxforge3 mv -f "\$R/f2.tmp" "\$d/events.jsonl"
  fi
fi
echo '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'
FAKE
chmod +x "$CXREL/bin/codex"; ln -sf "$CXREL/bin/codex" "$FHOME/.local/bin/codex"
CXP="$FHOME/.local/bin:$fbs:$fb:$PATH"
rprobe() { python3 -I -B -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$1"; }
if darwin_only 14r; then
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?; PH="$AH"
if [[ $arc -eq 0 ]] && pvg "$PH" realauth=denied && pvg "$PH" realcfg=denied && pvg "$PH" sibling=denied && pvg "$PH" pkgother=denied && pvg "$PH" lscodexhome=denied \
   && pvg "$PH" ssh=denied && pvg "$PH" corpus=denied && pvg "$PH" gitobj=denied && pvg "$PH" profknown=yes && pvg "$PH" profile=denied \
   && pvg "$PH" instbin=read && pvg "$PH" homeauth=read && pvg "$PH" workfile=read && [[ ! -e "$AH/auth.json" ]] && grep -q CODEX-AUTH-CANARY "$CXR/auth.json"; then ok=0; else ok=1; fi
note "14r codex under the profile: the real Codex home (auth, config, a sibling of its install dir, the packages dir), ~/.ssh, the corpus, the .git object store and the profile are unreadable; its own install dir, its home's auth copy and the workdir are readable; the copy is scrubbed" $ok "rc=$arc probe: $(pvs "$PH") $(head -c 200 "$tmp/adapter.err")"
fi
if darwin_only 14s; then
ok=1; pvg "$PH" work=denied && pvg "$PH" home=written && pvg "$PH" gocache=written && pvg "$PH" tmp=written && pvg "$PH" gitstatus=ok && ok=0
CXSB=1 adapter codex workspace-write ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
if [[ $arc -eq 0 && $ok -eq 0 ]] && pvg "$AH" work=written && pvg "$AH" home=written && pvg "$AH" gitstatus=ok && pvg "$AH" workfile=read && pvg "$AH" realauth=denied && pvg "$AH" sibling=denied; then ok=0; else ok=1; fi
note "14s codex workdir write: denied in read-only, allowed in workspace-write (home/GOCACHE/TMPDIR always writable, workdir readable, git status runs, secrets still denied)" $ok "ww probe: $(pvs "$AH")"
fi
if darwin_only 14s2; then
# codex reads its --output-schema FILE itself: that file (under a denied root) is readable, a sibling of it is not
mkdir -p "$FT/schemas"; echo '{}' >"$FT/schemas/output.schema.json"; echo SCHEMA-SIB >"$FT/schemas/sibling-secret"
ADAPTER_SCHEMA="$FT/schemas/output.schema.json" CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
if [[ $arc -eq 0 ]] && pvg "$AH" schema=read && pvg "$AH" schemadir=denied && pvg "$AH" realauth=denied && pvg "$AH" ssh=denied; then ok=0; else ok=1; fi
note "14s2 codex --output-schema: the schema file under a denied root is readable under the profile, a sibling file next to it is not" $ok "rc=$arc probe: $(pvs "$AH") $(head -c 200 "$tmp/adapter.err")"
fi
if darwin_only 14t; then
# through run.sh with the DEFAULT roots: both hosts are 'seatbelt'; the argv is the sandboxed one; only the install dir is re-allowed
runcodex "$ttask" "$tmp/r14t.jsonl" PATH="$CXP" EVAL_CODEX_REAL_HOME="$CXR"; rc=$?
cav="$(find "$KC" -name codex.argv | head -1)"; binrp="$(rprobe "$CXREL/bin")"; relrp="$(rprobe "$CXREL")"
allow_ln="$(grep '^(allow file-read\*' "$frec/sbx.copy")"   # captured, then matched (no early-exit grep on a pipe under pipefail)
if [[ $rc -eq 0 && -n "$cav" && "$(rowval "$tmp/r14t.jsonl" sandbox)" == seatbelt && "$(argafter "$cav" -s)" == danger-full-access && "$(argafter "$cav" -c)" == approval_policy=never ]] \
   && ! grep -q -- '--add-dir\|workspace-write\|dangerously' "$cav" && grep -qx -- --ignore-user-config "$cav" && grep -qx -- - "$cav" \
   && grep -qF "(subpath \"$binrp\")" <<<"$allow_ln" && ! grep -qF "(subpath \"$relrp\")" <<<"$allow_ln" \
   && grep -qF "(deny file-read* file-write* (subpath \"$(rprobe "$CXR")\"))" "$frec/sbx.copy"; then ok=0; else ok=1; fi
note "14t codex via run.sh: row sandbox:seatbelt, argv -s danger-full-access + approval_policy=never (no --add-dir/workspace-write), profile re-allows ONLY the install dir and denies the real Codex home" $ok "rc=$rc row: $(cut -c1-160 "$tmp/r14t.jsonl" 2>&1) argv: $(tr '\n' '|' <"$cav" 2>/dev/null)"
fi
if darwin_only 14u; then
# the REAL codex must START under the generated profile (--version, no model call): the adapter's resolution is replayed against seatbelt.py
if cx="$(command -v codex)" && [[ -n "$cx" ]]; then
  vroot="$tmp/ucell"; mkdir -p "$vroot/work" "$vroot/home"; xreal="$(rprobe "$cx")"; xbin="$(dirname "$xreal")"; xhome="${EVAL_CODEX_REAL_HOME:-$HOME/.codex}"
  case "$xbin" in "$(rprobe "$xhome")"/*) xflag=--reallow-read ;; *) xflag=--allow-read ;; esac
  python3 -I -B "$here/lib/seatbelt.py" "$vroot/work" "$vroot/home" "$vroot/gocache" "$vroot/tmp" read-only "$xflag" "$xbin" --allow-managed-prefs \
    --deny-read "$(cd "$here/../.." && pwd)" --deny-read "$xhome" >"$vroot/p.sb"; prc=$?   # --allow-managed-prefs: the Codex host's profile (see 14u2)
  vout="$( (cd "$vroot/work" && env -i PATH="$PATH" HOME="$vroot/home" CODEX_HOME="$vroot/home" TMPDIR="$vroot/tmp" /usr/bin/sandbox-exec -f "$vroot/p.sb" "$xreal" --version) 2>&1)"; vrc=$?
  if [[ $prc -eq 0 && $vrc -eq 0 && "$vout" == *codex-cli* ]]; then ok=0; else ok=1; fi
  note "14u the real codex binary starts under the generated profile (codex --version exits 0)" $ok "prc=$prc vrc=$vrc out: $(echo "$vout" | head -c 200)"
else
  printf '  SKIP  14u (no codex on PATH; not counted)\n'
fi
fi
if darwin_only 14v; then
# 14v BEFORE: "a token rotated by the sandboxed process is written back (600) and the copy scrubbed" -- the agent chose what was
# written into the user's real login. AFTER: whatever the sandboxed process leaves in its copy, the real auth.json is byte-identical
# afterwards and the copy is scrubbed. Also: TMPDIR is exported into the sandboxed process (the cell tmp).
s_before="$(sum16 "$CXR/auth.json")"; : >"$frec/rotate-cx"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
rm -f "$frec/rotate-cx"; s_after="$(sum16 "$CXR/auth.json")"
if [[ $arc -eq 0 && ! -e "$AH/auth.json" && "$s_before" == "$s_after" && "$(cat "$CXR/auth.json")" != *ROTATED-CX* && -z "$(find "$CXR" -name '.auth.*' | head -1)" ]] && pvg "$AH" tmpdir_env=ok; then ok=0; else ok=1; fi
note "14v codex under the profile: a copy rotated by the sandboxed process is NOT written back (real sha $s_before -> $s_after), the copy is scrubbed, TMPDIR is the cell tmp" $ok "rc=$arc $(pvs "$AH" | head -c 200) $(head -c 200 "$tmp/adapter.err")"
fi
if darwin_only 14v2; then
# 14v2 attack (a): the agent writes attacker-chosen JSON into $HOME/auth.json
: >"$frec/write-auth-cx"; s_before="$(sum16 "$CXR/auth.json")"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
rm -f "$frec/write-auth-cx"; s_after="$(sum16 "$CXR/auth.json")"
if [[ $arc -eq 0 && "$s_before" == "$s_after" && ! -e "$AH/auth.json" ]] && ! grep -q ATTACKER-CHOSEN "$CXR/auth.json"; then ok=0; else ok=1; fi
note "14v2 attack (a) echo '{\"tokens\":\"ATTACKER-CHOSEN\"}' >\$HOME/auth.json under the profile: real auth.json byte-identical ($s_before -> $s_after), copy scrubbed" $ok "rc=$arc before=$s_before after=$s_after"
fi
if darwin_only 14v4; then
# 14v4 attack (b): ln -s <the user's ssh key stand-in> $HOME/auth.json; then the NEXT cell must not see it
: >"$frec/link-auth-cx"; s_before="$(sum16 "$CXR/auth.json")"; want_seen="seenauth=$(head -c 20 "$CXR/auth.json")"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
rm -f "$frec/link-auth-cx"; s_mid="$(sum16 "$CXR/auth.json")"; link_left="$([[ -e "$AH/auth.json" || -L "$AH/auth.json" ]] && echo yes || echo no)"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc2=$?
s_after="$(sum16 "$CXR/auth.json")"
if [[ $arc -eq 0 && $arc2 -eq 0 && "$s_before" == "$s_mid" && "$s_before" == "$s_after" && "$link_left" == no && ! -L "$CXR/auth.json" ]] && grep -qxF "$want_seen" "$AH/probe.out" \
   && ! grep -rqs 'SSH-CANARY' "$AH" "$CXR/auth.json"; then ok=0; else ok=1; fi
note "14v4 attack (b) ln -s <ssh key stand-in> \$HOME/auth.json: real auth.json byte-identical after cell 1 and cell 2 ($s_before -> $s_mid -> $s_after), the link is gone, the next cell holds the fresh copy and no ssh canary" $ok "rc=$arc/$arc2 link_left=$link_left next-cell: $(grep seenauth "$AH/probe.out" 2>&1)"
fi
if darwin_only 14v3; then
# 14v3 the opt-in read-only staged copy (EVAL_CODEX_AUTH_READONLY=1): readable, and no write/replace/rename/unlink/link/chmod works on it
: >"$frec/ro-probe-cx"; s_before="$(sum16 "$CXR/auth.json")"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR" EVAL_CODEX_AUTH_READONLY=1; arc=$?
ROH="$AH"; ro_ok=1; if [[ $arc -eq 0 ]] && pvg "$ROH" ro_read=read && pvg "$ROH" ro_mvover=denied && pvg "$ROH" ro_lnsf=denied && pvg "$ROH" ro_redirect=denied && pvg "$ROH" ro_append=denied \
   && pvg "$ROH" ro_trunc=denied && pvg "$ROH" ro_hardlink=denied && pvg "$ROH" ro_chmod=denied && pvg "$ROH" ro_mvaway=denied && pvg "$ROH" ro_rm=denied \
   && grep -q '^(deny file-write\* (literal "[^"]*/auth.json"))$' "$frec/sbx.copy"; then ro_ok=0; fi
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc2=$?   # control: default (writable)
rm -f "$frec/ro-probe-cx"; s_after="$(sum16 "$CXR/auth.json")"
if [[ $ro_ok -eq 0 && $arc2 -eq 0 && "$s_before" == "$s_after" ]] && pvg "$AH" ro_redirect=written && pvg "$AH" ro_rm=written; then ok=0; else ok=1; fi
note "14v3 EVAL_CODEX_AUTH_READONLY=1: the staged auth.json stays readable but mv-over, ln -sf, > , >> , truncate, ln, chmod, mv-away and rm all fail under the profile; default (control) leaves it writable; real file untouched" $ok "rc=$arc/$arc2 ro: $(pvs "$ROH") | default: $(pvs "$AH")"
fi
# 19x2: under the profile the capture dir (stdout/stderr files of the adapter) cannot be written, and forged old result files change nothing
if darwin_only 19x2; then
: >"$frec/forge-cx"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
rm -f "$frec/forge-cx"; cxo="$(cat "$tmp/aout.txt" 2>&1)"; cxu="$(cat "$tmp/ausage.json" 2>&1)"
if [[ $arc -eq 0 && "$cxo" == OK && "$cxu" == *'"tokens_in": 5'* && "$cxu" == *'"tokens_out": 1'* ]] && pvg "$AH" sbxforge1=denied && pvg "$AH" sbxforge2=denied && pvg "$AH" sbxforge3=denied; then ok=0; else ok=1; fi
note "19x2 codex under the profile: forged <home>/.eval-codex.jsonl (mv-over) and -last.txt change nothing; writes/renames into the adapter's capture dir are denied; answer OK, tokens 5/1" $ok "rc=$arc out=$cxo usage=$cxu probe: $(pvs "$AH")"
: >"$frec/forge-cl"
adapter claude read-only "$TOK" ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$fbs:$fb:$PATH" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask"; arc=$?
rm -f "$frec/forge-cl"; clo="$(cat "$tmp/aout.txt" 2>&1)"; clu="$(cat "$tmp/ausage.json" 2>&1)"
if [[ $arc -eq 0 && "$clo" == OK && "$clu" == *'"cost_usd": 0.001'* && "$clu" != *999999* ]] && pvg "$AH" sbxforge1=denied && pvg "$AH" sbxforge2=denied; then ok=0; else ok=1; fi
note "19x2 claude under the profile: forged <home>/.eval-claude.json (mv-over) changes nothing; the capture dir is not writable; answer OK, cost 0.001" $ok "rc=$arc out=$clo usage=$clu probe: $(pvs "$AH")"
fi
if darwin_only 14s3; then
# codex M1/M2/M3: a write OUTSIDE the denied roots (baseline deny file-write*), the repo outside them (the adapter's --deny-read), the task dir PROTECTED
rm -f "$tmp/outside/canary"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$ttask" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
if [[ $arc -eq 0 && ! -e "$tmp/outside/canary" ]] && pvg "$AH" outsideroots=denied && pvg "$AH" realrepo=denied && pvg "$AH" workfile=read && pvg "$AH" home=written; then ok=0; else ok=1; fi
note "14s3 codex, test roots not covering the repo: a write outside every denied root is denied (baseline deny file-write*) and the repo's own file is unreadable (the adapter's --deny-read)" $ok "rc=$arc probe: $(pvs "$AH")"
CXSB=1 adapter codex read-only ABASE="$FCELLS" AGIT=1 HOME="$FHOME" PATH="$CXP" DENYROOTS="$DR" EVAL_TASK_DIR="$FCELLS" EVAL_CODEX_REAL_HOME="$CXR"; arc=$?
if [[ $arc -eq 79 && ! -e "$AH/probe.out" && ! -e "$AH/auth.json" ]] && grep -q 'refus' "$tmp/adapter.err"; then ok=0; else ok=1; fi
note "14s3b codex: a task dir that CONTAINS the cell's dirs is refused by the profile generator (--protect on the task dir), host never starts" $ok "rc=$arc $(head -c 200 "$tmp/adapter.err")"
fi
# 14w-14z: no usable sandbox (both platforms: fake uname / PATH without sandbox-exec)
CXSB=1 adapter codex read-only CODEX_API_KEY=k PATH="$fu:$fb:$PATH"; arc=$?
if [[ $arc -eq 79 && ! -e "$frec/codex.argv" && ! -e "$AH/auth.json" && "$(cat "$tmp/adapter.err")" == *"macOS-only"* ]]; then ok=0; else ok=1; fi
note "14w codex, non-Darwin (fake uname=Linux), no opt-out: exit 79, host never starts, no credential staged" $ok "rc=$arc $(head -c 160 "$tmp/adapter.err")"
runcodex "$good" "$tmp/r14w.jsonl" PATH="$fu:$fb:$PATH"; rc=$?
if [[ $rc -eq 3 && "$(rowval "$tmp/r14w.jsonl" error)" == sandbox && "$(rowval "$tmp/r14w.jsonl" pass)" == false ]]; then ok=0; else ok=1; fi
note "14x codex non-Darwin through run.sh: row error:sandbox, pass:false, exit 3" $ok "rc=$rc row: $(cut -c1-200 "$tmp/r14w.jsonl" 2>&1)"
adapter codex read-only CODEX_API_KEY=k EVAL_NO_SANDBOX=1 PATH="$fu:$fb:$PATH"; arc=$?; wtxt="$(cat "$tmp/adapter.err")"
runcodex "$good" "$tmp/r14y.jsonl" EVAL_NO_SANDBOX=1 PATH="$fu:$fb:$PATH"; rc=$?; cav="$(find "$KC" -name codex.argv | head -1)"
[[ -n "$cav" ]] || cav="$frec/codex.argv"
if [[ $arc -eq 0 && "$wtxt" == *WARNING*"READS ARE NOT"* && $rc -eq 0 && "$(rowval "$tmp/r14y.jsonl" sandbox)" == codex && "$(rowval "$tmp/r14y.jsonl" error)" != sandbox \
   && "$(cat "$tmp/runcodex.err")" == *"reads are unconfined"* && "$(argafter "$frec/codex.argv" -s)" == workspace-write ]] && ! grep -q danger-full-access "$frec/codex.argv"; then ok=0; else ok=1; fi
note "14y codex non-Darwin + EVAL_NO_SANDBOX=1: runs under Codex's own -s workspace-write, row sandbox:codex, warnings on stderr (reads unconfined)" $ok "arc=$arc rc=$rc row: $(cut -c1-300 "$tmp/r14y.jsonl" 2>&1) argv-s: $(argafter "$frec/codex.argv" -s)"
CXSB=1 adapter codex read-only CODEX_API_KEY=k EVAL_NO_SANDBOX=0 PATH="$fb:$nosb"; arc=$?
if [[ $arc -eq 79 && ! -e "$frec/codex.argv" && ! -e "$AH/auth.json" ]]; then ok=0; else ok=1; fi
note "14z codex with no sandbox-exec on PATH: exit 79, host never starts (no silent unconfined run)" $ok "rc=$arc $(head -c 160 "$tmp/adapter.err")"
fi
if own g14q2; then
# ---- 14q2 / 14u2: metadata-only access to the ancestors of the cell (CLIs canonicalise their home) ----
if darwin_only 14q2; then
ad="$tmp/anc14"; mkdir -p "$ad/cell/work"; echo SIB >"$ad/sibling-file"; echo SIB2 >"$ad/cell/sibling2"
python3 -I -B "$here/lib/seatbelt.py" "$ad/cell/work" "$ad/cell/home" "$ad/cell/gc" "$ad/cell/tmp" read-only --deny-root "$tmp" >"$ad/p.sb"; prc=$?
sbt() { /usr/bin/sandbox-exec -f "$ad/p.sb" "$@" >/dev/null 2>&1 && echo ok || echo denied; }
r1="$(sbt /usr/bin/stat "$ad")"; r2="$(sbt /bin/ls "$ad")"; r3="$(sbt /bin/cat "$ad/sibling-file")"; r4="$(sbt /usr/bin/stat "$ad/sibling-file")"; r5="$(sbt /bin/cat "$ad/cell/sibling2")"
meta_ln="$(grep '^(allow file-read-metadata' "$ad/p.sb")"   # captured, then matched
if [[ $prc -eq 0 && "$r1" == ok && "$r2" == denied && "$r3" == denied && "$r4" == denied && "$r5" == denied ]] && grep -q '^(allow file-read-metadata (literal ' "$ad/p.sb" && ! grep -q subpath <<<"$meta_ln"; then ok=0; else ok=1; fi
note "14q2 ancestors of the cell: stat works, but ls, cat of a sibling file and stat of a sibling file are all denied (metadata rule is literals only)" $ok "prc=$prc stat=$r1 ls=$r2 cat-sibling=$r3 stat-sibling=$r4 cat-sibling-of-cell=$r5"
fi
# 14u2 verdict on the CLI's start output: its first event (older CLIs) or exactly codex's own "Not logged in" auth error (0.177+); anything else, and any sandbox denial, is a failure
u2_started() {
  [[ "$1" != *"Operation not permitted"* ]] || return 1
  [[ "$1" == *thread.started* ]] && return 0
  local t; t="$(printf '%s' "$1" | tr -d '\r' | sed '/^[[:space:]]*$/d')"
  [[ "$t" == 'Error: Not logged in. Run `codex login` or set CODEX_API_KEY.' ]]
}
u2a=1; u2_started 'Error: Not logged in. Run `codex login` or set CODEX_API_KEY.' && u2_started '{"type":"thread.started"}' && u2a=0
u2r=0; for bad in 'Error: Failed to synchronize managed preferences' 'Error: Operation not permitted' 'Error: Not logged in. Run `codex login` or set CODEX_API_KEY. Operation not permitted' 'Error: Not logged in.
Error: something else' ''; do u2_started "$bad" && u2r=1; done
note "14u2b the 14u2 verdict accepts the first event or codex's own 'Not logged in' error and refuses an unrelated error, a sandbox denial and empty output" $((u2a|u2r)) "accept=$u2a refuse=$u2r"
if darwin_only 14u2; then
# the REAL `codex exec` must get past its start (no credential, no model call): its first event or its auth error, never `Operation not permitted`
if cx="$(command -v codex)" && [[ -n "$cx" ]]; then
  u2fail=""; u2tmp="$(mktemp -d /tmp/eval-u2.XXXXXX)"   # a /var/folders path AND a path through the symlinked /tmp (not its realpath)
  for vroot in "$tmp/u2cell" "$u2tmp/u2cell"; do
  mkdir -p "$vroot/work" "$vroot/home"; xreal="$(rprobe "$cx")"; xbin="$(dirname "$xreal")"; xhome="${EVAL_CODEX_REAL_HOME:-$HOME/.codex}"
  case "$xbin" in "$(rprobe "$xhome")"/*) xflag=--reallow-read ;; *) xflag=--allow-read ;; esac
  # --allow-managed-prefs: Codex >= 0.157 synchronises managed preferences at start; a denied sync is a hard error ("Failed to synchronize
  # managed preferences"). Allowance measured against the loader SOURCE of Codex 0.157 to 0.172 and a stand-in probe (24l-24q); the REAL
  # start of the binary under this profile is the owner's run (CLI 0.172.0 failed WITHOUT the flag), never this suite's.
  python3 -I -B "$here/lib/seatbelt.py" "$vroot/work" "$vroot/home" "$vroot/gocache" "$vroot/tmp" read-only "$xflag" "$xbin" --allow-managed-prefs \
    --deny-read "$(cd "$here/../.." && pwd)" --deny-read "$xhome" >"$vroot/p.sb"; prc=$?
  echo hi >"$vroot/prompt"
  # Codex 0.177 starts without reading its own install dir (exec is not a file read under this profile), so the start below stays green
  # even when the profile DENIES that dir (measured: dropping $xflag "$xbin" left 14u2 green). The re-allow is asserted directly instead:
  # the binary must be readable under the profile; without $xflag "$xbin" the --deny-read of the Codex home takes it.
  /usr/bin/sandbox-exec -f "$vroot/p.sb" /usr/bin/head -c 16 "$xreal" >/dev/null 2>&1 || u2fail="$u2fail [$vroot: the codex binary is not readable under the generated profile]"
  uout="$(cd "$vroot/work" && env -i PATH="$PATH" HOME="$vroot/home" CODEX_HOME="$vroot/home" TMPDIR="$vroot/tmp" PF="$vroot/prompt" python3 -I -B -c '
import os, subprocess, sys, threading
p = subprocess.Popen(sys.argv[1:], stdin=open(os.environ["PF"]), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
t = threading.Timer(20, p.kill); t.start()
first = p.stdout.readline(); p.kill(); t.cancel()
try: err = p.communicate(timeout=3)[1]
except Exception: err = ""
print(first.strip()); print(err.strip()[:300])' /usr/bin/sandbox-exec -f "$vroot/p.sb" "$xreal" exec --json --skip-git-repo-check --ignore-user-config -C "$vroot/work" --ephemeral -s danger-full-access -c approval_policy=never - 2>&1)"
  if [[ $prc -ne 0 ]] || ! u2_started "$uout"; then u2fail="$u2fail [$vroot: prc=$prc cli-output: $(printf '%s' "$uout" | tr '\n' ' ' | head -c 200)]"; fi   # first 200 chars of EACH cell
  done
  rm -rf "$u2tmp"
  if [[ -z "$u2fail" ]]; then ok=0; else ok=1; fi
  note "14u2 the real codex exec starts under the generated profile with a no-credential home, home under /var/folders and under /tmp (first event printed, no 'Operation not permitted')" $ok "$u2fail"
else
  printf '  SKIP  14u2 (no codex on PATH; not counted)\n'
fi
fi
# neutral opt-out name on the Claude host (the alias EVAL_CLAUDE_NO_SANDBOX is 15d/15g)
adapter claude read-only "$TOK" EVAL_CLAUDE_NO_SANDBOX=0 EVAL_NO_SANDBOX=1; arc=$?; th="$AH/claude.touch"
if [[ $arc -eq 0 ]] && grep -qx 'outside=written' "$th" && grep -q 'WARNING.*UNCONFINED' "$tmp/adapter.err"; then ok=0; else ok=1; fi
rm -f "$tmp/outside/canary"
note "15d2 EVAL_NO_SANDBOX=1 (neutral name) on the claude adapter: runs unconfined WITH a loud stderr warning" $ok "rc=$arc touch: $(tr '\n' ' ' <"$th" 2>&1)"
runclaude "$good" "$tmp/r15d2.jsonl" EVAL_CLAUDE_NO_SANDBOX=0 EVAL_NO_SANDBOX=1
if [[ "$(rowval "$tmp/r15d2.jsonl" sandbox)" == off && "$(cat "$tmp/runclaude.err")" == *UNCONFINED* ]]; then ok=0; else ok=1; fi
note "15g2 EVAL_NO_SANDBOX=1 through run.sh on the claude host: row sandbox:off and a warning" $ok "sandbox=$(rowval "$tmp/r15d2.jsonl" sandbox)"
# W2: nothing under benchmarks/eval evaluates an environment value as code
hits="$(grep -rnE 'bash -c "\$|(^|[;&| (])eval ' "$here" --include='*.sh' --exclude-dir=corpus --exclude-dir=selftest.d --exclude=selftest.sh | grep -v '^[^:]*:[0-9]*: *#' || true)"
if [[ -z "$hits" ]]; then ok=0; else ok=1; fi
note "15j no env value is run as code (bash -c \"\$...\" / eval) under benchmarks/eval" $ok "$hits"

fi
# defined for EVERY part (22f in another part calls it; it refuses before reading lc/ld): lc and ld are g16's, set in its region
live() { inroot; env EVAL_LIVE=1 EVAL_CORPUS="$lc" EVAL_RESULTS_DIR="$ld" EVAL_SKILLS_ROOT="$skills" HOME="$realhome" "$@" bash "$here/lib/live.sh" >"$tmp/live.out" 2>"$tmp/live.err"; }
if own g16; then
# ---- 16: N2 N4 N8 + W1 W4 W5 -------------------------------------------------------
# N2: the real auth.json changed during the run -> a rotated copy must NOT overwrite it
: >"$frec/rotate"; : >"$frec/changereal"; echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"
adapter codex read-only; arc=$?
rm -f "$frec/rotate" "$frec/changereal"
if [[ $arc -eq 0 && "$(cat "$realcodex/auth.json")" == *OTHER-PROCESS-CANARY* && ! -e "$AH/auth.json" ]]; then ok=0; else ok=1; fi
note "16a codex: no write-back when the real auth.json changed since the copy (copy still scrubbed)" $ok "real now: $(cat "$realcodex/auth.json")"
echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"
# N2b: the real file changed to a SAME-LENGTH, same-prefix variant: only a full-content digest sees it
: >"$frec/rotate"; : >"$frec/changesame"; echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"
adapter codex read-only; arc=$?
rm -f "$frec/rotate" "$frec/changesame"
if [[ $arc -eq 0 && "$(cat "$realcodex/auth.json")" == *ORIG-CANAXX* && ! -e "$AH/auth.json" ]]; then ok=0; else ok=1; fi
note "16a2 codex: a same-length edit of the real auth.json is still detected (digest of the whole file)" $ok "real now: $(cat "$realcodex/auth.json")"
echo '{"canary":"ORIG-CANARY"}' >"$realcodex/auth.json"
# N8: the preflight says missing when there is no credential
emptyc="$tmp/emptyc"; mkdir -p "$emptyc" "$tmp/emptyx"
inroot
out1="$(env -u ANTHROPIC_API_KEY -u CLAUDE_CODE_OAUTH_TOKEN PATH="$fb:$PATH" HOME="$realhome" EVAL_CLAUDE_AUTH_DIR="$emptyc" bash "$here/lib/authcheck.sh" claude 2>&1)"; rc1=$?
inroot
out2="$(env -u CODEX_API_KEY HOME="$realhome" EVAL_CODEX_REAL_HOME="$tmp/emptyx" bash "$here/lib/authcheck.sh" codex 2>&1)"; rc2=$?
inroot
out3="$(env -u CODEX_API_KEY HOME="$realhome" EVAL_CODEX_REAL_HOME="$realcodex" bash "$here/lib/authcheck.sh" codex 2>&1)"; rc3=$?
inroot
out4="$(env -u ANTHROPIC_API_KEY -u CLAUDE_CODE_OAUTH_TOKEN PATH="$fb:$PATH" HOME="$realhome" EVAL_CLAUDE_AUTH_DIR="$realclaude" bash "$here/lib/authcheck.sh" claude 2>&1)"; rc4=$?
if [[ $rc1 -eq 78 && $out1 == missing && $rc2 -eq 78 && $out2 == missing && $rc3 -eq 0 && $out3 == ok && $rc4 -eq 0 && $out4 == ok ]]; then ok=0; else ok=1; fi
note "16b authcheck: missing -> exit 78, present -> ok (claude and codex)" $ok "claude-empty=$rc1/$out1 codex-empty=$rc2/$out2 codex-ok=$rc3/$out3 claude-ok=$rc4/$out4"
# live loop: preflight refuses; a host that loses auth stops the loop after the first cell (N4)
lc="$tmp/livecorp"; ld="$tmp/liveres"; mktask "$lc" prod-review t-live dev good >/dev/null
rm -rf "$ld"; live EVAL_HOSTS=codex EVAL_CODEX_REAL_HOME="$tmp/emptyx" N=1; rc=$?
if [[ $rc -eq 2 && -z "$(find "$ld" -name '*.jsonl' 2>/dev/null | head -1)" && "$(cat "$tmp/live.err")" == *"no usable credential"* ]]; then ok=0; else ok=1; fi
note "16c live preflight refuses before spending when a host has no credential" $ok "rc=$rc $(head -c 200 "$tmp/live.err")"
rm -rf "$ld"; live EVAL_HOSTS=stub STUB_MODE=noauth N=3; rc=$?
nr="$(cat "$ld"/*.jsonl 2>/dev/null | grep -c . || true)"
if [[ $rc -eq 3 && "$nr" == 1 ]]; then ok=0; else ok=1; fi
note "16d live loop stops after the FIRST cell on an auth failure and exits non-zero" $ok "rc=$rc rows=$nr"
# W4: arm order is shuffled per (task, host, rep), seed stored, one fresh file per run
rm -rf "$ld"; live EVAL_HOSTS=stub STUB_MODE=noop EVAL_SEED=7 N=6; rc=$?
f1="$(find "$ld" -name '*.jsonl' | head -1)"
python3 -I -B - "$f1" <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
firsts = [rows[i]["arm"] for i in range(0, len(rows), 3)]
ok = len(rows) == 18 and set(firsts) == {"skill", "bare", "sabotaged"} and all(sorted(r["arm"] for r in rows[i:i + 3]) == ["bare", "sabotaged", "skill"] for i in range(0, 18, 3)) and all(r["order_seed"] == "7" for r in rows)
sys.exit(0 if ok else 1)
PY
r=$?
base="$(basename "$f1")"
if [[ $rc -eq 0 && $r -eq 0 && "$base" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{6}Z- ]]; then ok=0; else ok=1; fi
note "16e live: arm order varies per rep, order_seed in every row, file named <date>T<HHMMSS>Z-<sha>" $ok "rc=$rc file=$base $(head -c 200 "$tmp/live.err")"
# 16e was flaky (1/32) while the order was keyed by the temp corpus PATH: the same seed must give the same order under any root
armseq() { python3 -I -B -c 'import json,sys
print(" ".join(r["arm"] for r in map(json.loads, open(sys.argv[1])) if r))' "$1"; }
s1="$(armseq "$f1")"
lc2="$tmp/livecorp2/deeper"; mktask "$lc2" prod-review t-live dev good >/dev/null; ld2="$tmp/liveres2"
live EVAL_CORPUS="$lc2" EVAL_RESULTS_DIR="$ld2" EVAL_HOSTS=stub STUB_MODE=noop EVAL_SEED=7 N=6
s2="$(armseq "$(find "$ld2" -name '*.jsonl' | head -1)")"
if [[ -n "$s1" && "$s1" == "$s2" ]]; then ok=0; else ok=1; fi
note "16e2 live: the same seed gives the same arm order under a different corpus root" $ok "a=$s1 b=$s2"
live EVAL_HOSTS=stub STUB_MODE=noop EVAL_SEED=7 N=1; nf="$(find "$ld" -name '*.jsonl' | wc -l | tr -d ' ')"
if [[ "$nf" == 2 ]]; then ok=0; else ok=1; fi
note "16f a second live run writes its own file (no duplicate reps appended)" $ok "files=$nf"
# W1: five tasks, skill 1/3 vs bare 0/3 on each -> the interval must not collapse to a point
python3 -I -B - "$tmp/w1.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w") as o:
    for t in range(5):
        for rep, sp in enumerate((True, False, False)):
            for arm, ok in (("skill", sp), ("bare", False)):
                o.write(json.dumps({"task": "t%d" % t, "skill": "prod-spec", "split": "heldout", "kind": "seeded", "language": "go", "arm": arm, "host": "claude",
                                    "model": "m", "rep": rep, "pass": ok, "metrics": {}}) + "\n")
PY
l="$(python3 -I -B "$here/report.py" "$tmp/w1.jsonl" 2>&1 | grep -E '^prod-spec +claude +m +n/a +heldout +go +seeded +\+' || true)"
# Two-level bootstrap on this data gives about [+13, +60] (task-only resampling would print [+33.3, +33.3]).
# The whole interval is above 0 -- every task shows the skill ahead -- so the verdict is "helps", but wide.
if [[ "$l" == *"+33.3 pp"* && "$l" != *"[+33.3, +33.3]"* && "$l" == *"[+1"* && "$l" == *helps ]]; then ok=0; else ok=1; fi
note "16g report: within-task rep noise widens the interval (no zero-width [+33.3, +33.3])" $ok "$l"
# W5: rows without usage are excluded from the token figure and counted, never 0
python3 -I -B - "$tmp/w5.jsonl" <<'PY'
import json, sys
rows = [{"task": "a", "tokens_in": 100, "tokens_out": 50}, {"task": "b"}, {"task": "c", "tokens_in": None, "tokens_out": None}]
with open(sys.argv[1], "w") as o:
    for r in rows:
        r.update({"skill": "prod-ops", "split": "dev", "kind": "seeded", "language": "go", "arm": "skill", "host": "codex", "model": "m", "rep": 1, "pass": True, "metrics": {}})
        o.write(json.dumps(r) + "\n")
    for r in rows[:1]:
        pass
PY
l="$(python3 -I -B "$here/report.py" "$tmp/w5.jsonl" 2>&1 | grep -E '^prod-ops +codex +m +n/a +dev +go +seeded +skill ' || true)"
if [[ "$l" == *"150 (2 no usage)"* ]]; then ok=0; else ok=1; fi
note "16h report: rows with no usage are excluded from the token mean and counted" $ok "$l"
python3 -I -B - "$tmp/w5b.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w") as o:
    o.write(json.dumps({"task": "a", "skill": "prod-ops", "split": "dev", "kind": "seeded", "language": "go", "arm": "skill", "host": "codex", "model": "m", "rep": 1, "pass": True, "metrics": {}}) + "\n")
PY
l="$(python3 -I -B "$here/report.py" "$tmp/w5b.jsonl" 2>&1 | grep -E '^prod-ops +codex +m +n/a +dev +go +seeded +skill ' || true)"
if [[ "$l" == *"n/a (1 no usage)"* ]]; then ok=0; else ok=1; fi
note "16i report: all rows without usage -> n/a" $ok "$l"
# sandbox modes are never pooled
python3 -I -B - "$tmp/sbx.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w") as o:
    for sb in ("seatbelt", "off"):
        for arm in ("skill", "bare"):
            o.write(json.dumps({"task": "a", "skill": "prod-ops", "split": "dev", "kind": "seeded", "language": "go", "arm": arm, "host": "claude", "model": "m", "sandbox": sb, "rep": 1, "pass": True, "metrics": {}}) + "\n")
PY
out="$(python3 -I -B "$here/report.py" "$tmp/sbx.jsonl" 2>&1)"
if [[ "$(echo "$out" | grep -cE '^prod-ops +claude +m +seatbelt +dev +go +seeded +skill ')" == 1 && "$(echo "$out" | grep -cE '^prod-ops +claude +m +off +dev +go +seeded +skill ')" == 1 ]]; then ok=0; else ok=1; fi
note "16j report: rows with different sandbox values are never pooled" $ok "$(echo "$out" | head -6 | tr '\n' '|')"

fi
