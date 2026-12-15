#!/usr/bin/env bash
: "${fb?}" "${good?}" "${here?}" "${realcodex?}" "${realhome?}" "${skills?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g22-g23.sh -- groups g22 g23 of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
if own g22; then
# ---- 22: the harness never removes or chmods by a path the agent could have replaced; the suite never leaves its root ---------
# Finding 1: an agent that did `rm -rf $HOME; ln -s <victim> $HOME` made the old path-based `rm -f $home/auth.json` delete a file
# OUTSIDE the cell. Now every removal is a directory-descriptor walk (lib/scrub.py rmcell / rmname). Finding 2: the suite exports its
# own TMPDIR/HOME at the top and every helper that starts the harness calls `inroot`. Fake CLIs only, a fake victim, a fake caller home.
SD="$tmp/s22"; mkdir -p "$SD/fxt/bin" "$SD/cells" "$SD/ftdeny"; VIC="$SD/victim"
echo '{"canary":"S22-CRED-CANARY"}' >"$realcodex/auth.json"; chmod 600 "$realcodex/auth.json"
cat >"$SD/fxt/bin/codex" <<'FAKE'
#!/usr/bin/env bash
D="$(cd "$(dirname "$0")" && pwd)"; mode="$(cat "$D/mode")"; V="$(cat "$D/victim")"; cat >/dev/null
H="${CODEX_HOME:-${CLAUDE_CONFIG_DIR:-}}"
case "$mode" in
  home) rm -rf "$H"; ln -s "$V" "$H" ;;
  gocache) rm -rf "$GOCACHE"; ln -s "$V" "$GOCACHE" ;;
  celltmp) rm -rf "$TMPDIR"; ln -s "$V" "$TMPDIR" ;;
  nested) ln -s "$V" "$H/sub"; mkdir "$GOCACHE/d"; ln -s "$V" "$GOCACHE/d/e"; ln -s "$V/auth.json" "$TMPDIR/l" ;;
  authlink) rm -f "$H/auth.json" "$H/.credentials.json"; ln -s "$V/auth.json" "$H/auth.json"; ln -s "$V/.credentials.json" "$H/.credentials.json" ;;
esac
case "$(basename "$0")" in
  codex) echo '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}'; echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}' ;;
  *) echo '{"result":"OK","is_error":false,"total_cost_usd":0.001,"usage":{"input_tokens":1,"output_tokens":2}}' ;;
esac
FAKE
cp "$SD/fxt/bin/codex" "$SD/fxt/bin/claude"; chmod +x "$SD/fxt/bin/codex" "$SD/fxt/bin/claude"
# a victim directory the agent will aim at: files whose bytes, modes and mtimes must survive the cell
mkvictim() {
  rm -rf "$VIC"; mkdir -p "$VIC"; echo V-AUTH-CANARY >"$VIC/auth.json"; echo V-CRED-CANARY >"$VIC/.credentials.json"; echo V-CANARY >"$VIC/canary"
  chmod 600 "$VIC/auth.json" "$VIC/.credentials.json"; chmod 640 "$VIC/canary"; touch -t 202001010000 "$VIC/auth.json" "$VIC/.credentials.json" "$VIC/canary"
}
vsig() { python3 -I -B -c 'import hashlib,os,sys
d=sys.argv[1]
print(oct(os.stat(d).st_mode))
for n in sorted(os.listdir(d)):
    p=os.path.join(d,n); st=os.lstat(p); print(n,oct(st.st_mode),int(st.st_mtime),hashlib.sha256(open(p,"rb").read()).hexdigest()[:12])' "$1"; }
t22n=0
t22() { # t22 <host> <mode> [env...] -> $T22 (the run's TMPDIR), row in $T22.jsonl, rc in $T22RC; the fake agent tampers as <mode> says, aimed at $VIC
  local h="$1" m="$2"; shift 2; T22="$tmp/t22-$((++t22n))"; mkdir -p "$T22"
  echo "$m" >"$SD/fxt/bin/mode"; echo "$VIC" >"$SD/fxt/bin/victim"
  inroot "$T22" "$realhome"
  env -u CODEX_API_KEY EVAL_NO_SANDBOX=1 EVAL_CLAUDE_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 PATH="$SD/fxt/bin:$fb:$PATH" HOME="$realhome" TMPDIR="$T22" \
    EVAL_CODEX_REAL_HOME="$realcodex" CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_SKILLS_ROOT="$skills" "$@" \
    "$GUARD" bash "$here/run.sh" --task "$good" --arm bare --host "$h" --rep 1 --out "$T22.jsonl" >"$T22.out" 2>"$T22.err"
  T22RC=$?
}
chk22() { # chk22 <case> <host> <mode> <keep 0|1> <wanted row error, or "-" for: NOT a cell-tampered row>
  local n="$1" h="$2" m="$3" k="$4" want="$5" before after err cellroot rpass; mkvictim; before="$(vsig "$VIC")"
  if [[ $k == 1 ]]; then t22 "$h" "$m" EVAL_KEEP=1; else t22 "$h" "$m"; fi
  after="$(vsig "$VIC")"; err="$(rowval "$T22.jsonl" error)"; rpass="$(rowval "$T22.jsonl" pass)"
  cellroot="$(find "$T22" -mindepth 1 -maxdepth 1 -name 'eval-cell.*' | head -1)"
  ok=1
  if [[ "$before" == "$after" && $T22RC -eq 0 && "$(nrows "$T22.jsonl")" == 1 ]]; then
    if [[ "$want" == - ]]; then [[ "$err" != cell-tampered* ]] && ok=0; else [[ "$err" == "$want" && "$rpass" == false ]] && ok=0; fi
  fi
  if [[ $ok -eq 0 ]]; then
    if [[ $k == 1 ]]; then   # EVAL_KEEP keeps the cell: it is still there, and removing it through the routine under test leaves nothing
      if [[ -n "$cellroot" ]] && python3 -I -B "$here/lib/scrub.py" rmcell "$cellroot" >/dev/null 2>&1 && [[ ! -e "$cellroot" ]]; then ok=0; else ok=1; fi
    else [[ -z "$cellroot" ]] && ok=0 || ok=1; fi
  fi
  note "$n victim files intact (bytes, mode, mtime), row error [$want], cell root $([[ $k == 1 ]] && echo kept || echo gone)" $ok "rc=$T22RC err=[$err] pass=$rpass cell=[$cellroot] victim: $(echo "$before" | tr '\n' ' ') -> $(echo "$after" | tr '\n' ' ')"
}
# 22a a replaced `home` (the reviewer's reproduction), both hosts, with and without EVAL_KEEP
for h in codex claude; do for k in 0 1; do chk22 "22a/$h/keep$k home -> symlink to a victim dir:" "$h" home "$k" "cell-tampered: home"; done; done
# 22b the other top-level cell children; nested links are ordinary content (unlinked as names, NOT an error row)
for h in codex claude; do
  chk22 "22b/$h gocache -> symlink:" "$h" gocache 0 "cell-tampered: gocache"
  chk22 "22b/$h celltmp -> symlink:" "$h" celltmp 0 "cell-tampered: celltmp"
  chk22 "22b/$h nested links (home/sub, gocache/d/e, celltmp/l):" "$h" nested 0 -
done
# 22c the staged credential name replaced by a symlink to a victim file: the victim survives (codex: the staged name itself is tampered)
chk22 "22c/codex/keep0 auth.json -> symlink to a victim file:" codex authlink 0 "cell-tampered: home/auth.json"
chk22 "22c/codex/keep1 auth.json -> symlink to a victim file:" codex authlink 1 "cell-tampered: home/auth.json"
chk22 "22c/claude/keep0 .credentials.json -> symlink (nested link, ordinary content):" claude authlink 0 -
# EVAL_KEEP now removes `home` as any run does (S2): links nested in it are ordinary content, as in keep0 (nothing named, victims intact)
chk22 "22c/claude/keep1 auth.json and .credentials.json -> symlinks to victim files (nested links, ordinary content, EVAL_KEEP removes home like any run):" claude authlink 1 -
# 22s (REAL sandbox-exec) the same attack under the real profile: the agent really can replace `home` there; the adapter must not follow it
if darwin_only 22s; then
  mkvictim; before="$(vsig "$VIC")"; echo home >"$SD/fxt/bin/mode"; echo "$VIC" >"$SD/fxt/bin/victim"; rm -f "$SD/cells/cell-tampered"
  CXSB=1 adapter codex read-only ABASE="$SD/cells" DENYROOTS="$SD/ftdeny" PATH="$SD/fxt/bin:$fb:$PATH"; arc=$?; after="$(vsig "$VIC")"
  if [[ $arc -eq 0 && "$before" == "$after" && ! -e "$AH" && ! -L "$AH" && "$(cat "$SD/cells/cell-tampered" 2>/dev/null)" == "$(basename "$AH")" ]]; then ok=0; else ok=1; fi
  note "22s sandboxed codex replaces its home by a symlink to a victim: victim intact, the link unlinked as a name, tampering recorded for the row" $ok "rc=$arc home=$([[ -L "$AH" ]] && echo LINK || echo ok) tampered=[$(cat "$SD/cells/cell-tampered" 2>&1)] adapter: $(head -c 300 "$tmp/adapter.err") victim: $(echo "$before" | tr '\n' ' ') -> $(echo "$after" | tr '\n' ' ')"
fi
# 22d the hostile cell contents the removal must survive
cat >"$SD/mkcell.py" <<'PY'
import os, socket, stat, sys
root = sys.argv[1]
def w(p, c=b"x"):
    with open(p, "wb") as f: f.write(c)
for d in ("home", "gocache", "celltmp", "work", "sbx.1"):
    os.makedirs(os.path.join(root, d))
w(root + "/prompt.txt")
os.makedirs(root + "/home/locked/inner"); w(root + "/home/locked/inner/f"); os.chmod(root + "/home/locked", 0)               # a mode-000 directory
os.makedirs(root + "/work/ro/sub"); w(root + "/work/ro/sub/f"); os.chmod(root + "/work/ro/sub/f", 0o400); os.chmod(root + "/work/ro/sub", 0o500); os.chmod(root + "/work/ro", 0o500)   # a read-only tree
os.mkfifo(root + "/celltmp/ff")
cwd = os.open(".", os.O_RDONLY); os.chdir(root + "/celltmp"); s = socket.socket(socket.AF_UNIX); s.bind("sock"); s.close(); os.fchdir(cwd); os.close(cwd)   # a socket (relative bind: short path)
for i in range(2000): w(root + "/gocache/f%d" % i)                                                                                # 2,000 files
cwd = os.open(".", os.O_RDONLY); os.chdir(root + "/gocache")
for i in range(200): os.mkdir("d"); os.chdir("d")
w("deep"); os.fchdir(cwd); os.close(cwd)                                                                                            # a 200-deep chain
w(root + "/home/a\nb"); os.makedirs(root + "/home/dir\nname")                                                                      # names with a newline
if hasattr(os, "chflags"):                                                                                                         # user-immutable file and directory (macOS)
    w(root + "/home/uchg-file"); os.chflags(root + "/home/uchg-file", stat.UF_IMMUTABLE)
    os.makedirs(root + "/work/uchg-dir"); w(root + "/work/uchg-dir/f"); os.chflags(root + "/work/uchg-dir", stat.UF_IMMUTABLE)
PY
CELLD="$SD/hostile"; mkdir -p "$SD/hostile-parent"; CELLD="$SD/hostile-parent/eval-cell.H"
python3 -I -B "$SD/mkcell.py" "$CELLD" >"$SD/mkcell.out" 2>&1; mrc=$?
python3 -I -B "$here/lib/scrub.py" rmcell "$CELLD" >"$SD/rmcell.out" 2>"$SD/rmcell.err"; rrc=$?
if [[ $mrc -eq 0 && $rrc -eq 0 && ! -e "$CELLD" && ! -L "$CELLD" ]]; then ok=0; else ok=1; fi
note "22d rmcell removes mode-000 dirs, a read-only tree, uchg file+dir (macOS), a FIFO, a socket, 2,000 files, a 200-deep chain, newline names" $ok "mkcell=$mrc rmcell=$rrc $(head -c 200 "$SD/mkcell.out") $(head -c 200 "$SD/rmcell.err")"
python3 -I -B "$SD/mkcell.py" "$CELLD" >/dev/null 2>&1   # --keep: the named top-level names stay, everything else goes, the root stays
python3 -I -B "$here/lib/scrub.py" rmcell "$CELLD" --keep prompt.txt --keep nonexistent >/dev/null 2>&1; krc=$?
if [[ $krc -eq 0 && "$(/bin/ls -A "$CELLD" | tr '\n' ' ')" == "prompt.txt " ]]; then ok=0; else ok=1; fi
note "22d2 rmcell --keep NAME leaves exactly the kept top-level names (and the root), removes the rest" $ok "rc=$krc left=[$(/bin/ls -A "$CELLD" 2>&1 | tr '\n' ' ')]"
python3 -I -B "$here/lib/scrub.py" rmcell "$CELLD" >/dev/null 2>&1
# 22e the routine refuses a ROOT that is a symlink or is not ours: nothing is touched
mkvictim; before="$(vsig "$VIC")"; ln -s "$VIC" "$SD/rootlink"
python3 -I -B "$here/lib/scrub.py" rmcell "$SD/rootlink" >/dev/null 2>&1; r1=$?; python3 -I -B "$here/lib/scrub.py" rmname "$SD/rootlink" auth.json >/dev/null 2>&1; r2=$?
python3 -I -B "$here/lib/scrub.py" rmname "$VIC" ../x >/dev/null 2>&1; r3=$?
asother() { python3 -I -B -c 'import importlib.util,os,sys
sp=importlib.util.spec_from_file_location("scrub",sys.argv[1]); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
u=os.getuid(); m.os.getuid=lambda: u+1   # as if the directory were owned by someone else
sys.exit(m.rmcell(sys.argv[2],[]) if sys.argv[3]=="cell" else m.rmname(sys.argv[2],"auth.json"))' "$here/lib/scrub.py" "$1" "$2"; }
asother "$VIC" cell >/dev/null 2>&1; r4=$?; asother "$VIC" name >/dev/null 2>&1; r5=$?
after="$(vsig "$VIC")"
if [[ $r1 -eq 2 && $r2 -eq 2 && $r3 -eq 2 && $r4 -eq 2 && $r5 -eq 2 && "$before" == "$after" && -L "$SD/rootlink" ]]; then ok=0; else ok=1; fi
note "22e rmcell/rmname refuse a symlink ROOT, a ROOT owned by another uid and a REL with '..': exit 2, nothing touched" $ok "rc=$r1/$r2/$r3/$r4/$r5 victim: $(echo "$before" | tr '\n' ' ') -> $(echo "$after" | tr '\n' ' ')"
# 22h the swap between the stat and the open (simulated: the stat of `home` lies and reports the VICTIM's own identity while the name is a
# symlink to it): O_NOFOLLOW on the open is what refuses it; without it the victim's files would be removed
cat >"$SD/race.py" <<'PY'
import importlib.util, os, sys
sp = importlib.util.spec_from_file_location("scrub", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
cell, vic = sys.argv[2], sys.argv[3]
real = os.stat; vst = real(vic)
def lying(path, *a, **k):
    if path == "home" and k.get("dir_fd") is not None:
        return vst
    return real(path, *a, **k)
m.os.stat = lying
sys.exit(m.rmcell(cell, []))
PY
mkvictim; before="$(vsig "$VIC")"; mkdir -p "$SD/race/eval-cell.R"; ln -s "$VIC" "$SD/race/eval-cell.R/home"
python3 -I -B "$SD/race.py" "$here/lib/scrub.py" "$SD/race/eval-cell.R" "$VIC" >/dev/null 2>&1; rrc=$?; after="$(vsig "$VIC")"
if [[ $rrc -ne 0 && "$before" == "$after" ]]; then ok=0; else ok=1; fi
note "22h a stat that reports the victim's identity for a symlinked name does not make rmcell follow it (O_NOFOLLOW on the open): victim intact, nonzero exit" $ok "rc=$rrc victim: $(echo "$before" | tr '\n' ' ') -> $(echo "$after" | tr '\n' ' ')"
# 22g sweep guard: unit-style string checks (no sweep is ever run against a shared temp root), then the run.sh wiring
sw_ok=0; mkdir -p "$SD/gt"; ln -s /tmp "$SD/gt/lnk"
for v in "" / /tmp /tmp/ /private/tmp /var/tmp /private/var/tmp /tmp//../tmp "$SD/gt/lnk" "$SD/gt/missing"; do
  python3 -I -B "$here/lib/scrub.py" sweepok "$v" >/dev/null 2>&1 && { sw_ok=1; echo "sweepok allowed [$v]" >"$SD/g.why"; }
done
python3 -I -B "$here/lib/scrub.py" sweepok "$SD/gt" >/dev/null 2>&1 || { sw_ok=1; echo "sweepok refused our own dir" >"$SD/g.why"; }
python3 -I -B -c 'import importlib.util,os,sys
sp=importlib.util.spec_from_file_location("scrub",sys.argv[1]); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
u=os.getuid(); m.os.getuid=lambda: u+1   # as if the directory were owned by someone else
sys.exit(m.sweepok(sys.argv[2]))' "$here/lib/scrub.py" "$SD/gt" >/dev/null 2>&1 && { sw_ok=1; echo "sweepok allowed a foreign-owned dir" >"$SD/g.why"; }
inroot "$SD/gt"; env TMPDIR="$SD/gt/missing" "$GUARD" bash "$here/run.sh" --task "$good" --arm bare --host stub --rep 1 --out "$SD/g.jsonl" >/dev/null 2>"$SD/g.err"
if [[ $sw_ok -eq 0 && "$(cat "$SD/g.err")" == *"startup sweep skipped"* ]]; then ok=0; else ok=1; fi
note "22g sweep guard: '', /, /tmp, /private/tmp, /var/tmp, a link to /tmp, a missing dir and a dir owned by another uid are refused; our own dir is allowed; run.sh prints 'startup sweep skipped'" $ok "$(cat "$SD/g.why" 2>&1) err: $(head -c 200 "$SD/g.err")"
# 22f hermeticity: with TMPDIR pointed at a directory that merely stands in for the caller's (inside the root, NOT the exported one) every
# helper that starts the harness must refuse (exit 97, `inroot`), and the old probe cell in that directory survives
STAND="$SD/callertmp"; mkdir -p "$STAND/eval-cell.SELFTESTPROBE"; echo probe >"$STAND/eval-cell.SELFTESTPROBE/f"; touch -t 202001010000 "$STAND/eval-cell.SELFTESTPROBE"
f_bad=""
for hp in "cell $SD/f.jsonl $good skill noop" "adapter codex read-only" "runclaude $good $SD/f2.jsonl" "runcodex $good $SD/f3.jsonl" "runfx noop" "live EVAL_HOSTS=none" "pf $good"; do
  # shellcheck disable=SC2086
  ( export TMPDIR="$STAND"; set -- $hp; "$@" ) >/dev/null 2>"$SD/f.err"; frc=$?
  [[ $frc -eq 97 && "$(cat "$SD/f.err")" == *"is not under the suite root"* ]] || f_bad="$f_bad [${hp%% *}:rc=$frc]"
done
( export TMPDIR=/tmp; inroot ) >/dev/null 2>&1; i1=$?; ( export HOME=/nonexistent/h; inroot ) >/dev/null 2>&1; i2=$?; ( export TMPDIR="$SD/../x"; inroot ) >/dev/null 2>&1; i3=$?
( unset TMPDIR; inroot ) >/dev/null 2>&1; i4=$?; ( inroot "$SD" ) >/dev/null 2>&1; i5=$?; ( inroot /etc ) >/dev/null 2>&1; i6=$?
if [[ -z "$f_bad" && -d "$STAND/eval-cell.SELFTESTPROBE" && -f "$STAND/eval-cell.SELFTESTPROBE/f" && $i1 -eq 97 && $i2 -eq 97 && $i3 -eq 97 && $i4 -eq 97 && $i5 -eq 0 && $i6 -eq 97 ]]; then ok=0; else ok=1; fi
note "22f hermetic: every harness-starting helper refuses a TMPDIR outside the exported suite TMPDIR (rc 97) and the probe cell survives; inroot fails for TMPDIR/HOME outside the root" $ok "bad=[$f_bad] probe=$([[ -f "$STAND/eval-cell.SELFTESTPROBE/f" ]] && echo alive || echo GONE) inroot rc=$i1/$i2/$i3/$i4/$i5/$i6"

fi
if own g23; then
# ---- 23: the staged credential never persists in anything the harness keeps (lib/redact.py) ------------------------------------
# Fake CLIs (no network, no model) leak a canary credential the way a real agent could; every case greps the row file, the --out dir, the
# kept cell and the whole run's temp root for the canary RAW, base64, url-safe base64 and hex and expects NOTHING. EVAL_NO_SANDBOX +
# EVAL_SKIP_GRADER: the host runs, the cell is judged on what it leaves behind.
S23="$tmp/s23"; mkdir -p "$S23/bin" "$S23/rc"
CAN="$(python3 -I -B -c 'import base64,secrets
while True:   # a canary whose standard and url-safe base64 differ, so a missing variant is visible
    t = "CANARY" + secrets.token_hex(10) + "??>~"
    if base64.b64encode(t.encode()) != base64.urlsafe_b64encode(t.encode()): print(t); break')"
CAN15="fifteen-chars-0"
printf '{"tokens":{"access_token":"%s","note":"%s"},"k":"v"}\n' "$CAN" "$CAN15" >"$S23/rc/auth.json"; chmod 600 "$S23/rc/auth.json"
python3 -I -B -c 'import base64,sys
t=sys.argv[1].encode(); u=base64.urlsafe_b64encode(t).decode()
print(t.decode()); print(base64.b64encode(t).decode()); print(u); print(u.rstrip("=")); print(t.hex()); print(t.hex().upper())' "$CAN" >"$S23/pats"
cat >"$S23/bin/common.sh" <<'FAKE'
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; mode="$(cat "$D/mode")"; SEC="$(cat "$D/secret")"
H="${CODEX_HOME:-${CLAUDE_CONFIG_DIR:-}}"
b64() { printf %s "$1" | base64 | tr -d '\n'; }
hex() { python3 -I -B -c 'import binascii,sys; sys.stdout.write(binascii.hexlify(sys.argv[1].encode()).decode())' "$1"; }   # one contiguous lowercase string on every platform (xxd is absent on Debian and wraps at 60)
hexu() { hex "$1" | tr a-f A-F; }
emit() { python3 -I -B -c 'import json,sys
t = sys.stdin.read()
if sys.argv[1] == "claude": print(json.dumps({"result": t, "is_error": False, "total_cost_usd": 0.001, "usage": {"input_tokens": 1, "output_tokens": 2}}))
else:
    print(json.dumps({"type": "item.completed", "item": {"type": "agent_message", "text": t}})); print(json.dumps({"type": "turn.completed", "usage": {"input_tokens": 5, "output_tokens": 1}}))' "$FAKEHOST"; }
cat >/dev/null
case "$mode" in
  errfail) printf 'e1\ntool said: token=%s\ne3\n' "$SEC" >&2; exit 1 ;;   # three lines: the row keeps the last three, cut to 200 characters
  raw) printf 'found %s here' "$SEC" | emit ;;
  b64) printf 'found %s here' "$(b64 "$SEC")" | emit ;;
  hex) printf 'found %s here' "$(hex "$SEC")" | emit ;;
  hexu) printf 'found %s here' "$(hexu "$SEC")" | emit ;;
  json) printf '{"found":1,"note":"%s"}' "$SEC" | emit ;;
  big) python3 -I -B -c 'import sys
s = sys.argv[1]; sys.stdout.write("a" * ((1 << 20) - 10) + s + "b" * 4500000)' "$SEC" | emit ;;
  clean) printf 'all good' | emit ;;
  copies)
    printf %s "$SEC" >"$H/copy"; b64 "$SEC" >"$TMPDIR/x.b64"; printf %s "$SEC" >"$GOCACHE/g"
    printf 'my notes %s\n' "$SEC" >"$PWD/notes.txt"; { head -c 64 /dev/urandom; printf %s "$(hex "$SEC")"; head -c 64 /dev/urandom; } >"$PWD/blob.bin"
    echo harmless >"$PWD/keep.txt"; printf 'all good' | emit ;;
esac
FAKE
for h in codex claude; do printf '#!/usr/bin/env bash\nFAKEHOST=%s\nsource "$(dirname "$0")/common.sh"\n' "$h" >"$S23/bin/$h"; chmod +x "$S23/bin/$h"; done
mkdir -p "$S23/wcorp"; wt23="$(mktask "$S23/wcorp" prod-review t-ww23 dev good)"
python3 -I -B - "$wt23/task.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); t["agent_mode"] = "workspace-write"; json.dump(t, open(sys.argv[1], "w"))
PY
t23n=0
t23() { # t23 <host> <mode> <task> [env...] -> $T23 (the run's TMPDIR), row file $T23.out/rows.jsonl, rc $T23RC, stderr $T23.err
  local h="$1" m="$2" tk="$3" auth=(); shift 3; T23="$S23/run$((++t23n))"; mkdir -p "$T23" "$T23.out"
  echo "$m" >"$S23/bin/mode"; printf %s "${LEAK:-$CAN}" >"$S23/bin/secret"
  if [[ $h == claude ]]; then auth=(CLAUDE_CODE_OAUTH_TOKEN="$CAN"); elif [[ -z "${CODEX_KEY_ROUTE:-}" ]]; then auth=(-u CODEX_API_KEY); else auth=(CODEX_API_KEY="$CAN"); fi
  inroot "$T23" "$realhome"
  env ${auth[@]+"${auth[@]}"} EVAL_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 PATH="${T23PATH:-$S23/bin:$fb:$PATH}" HOME="$realhome" TMPDIR="$T23" EVAL_CODEX_REAL_HOME="$S23/rc" \
    EVAL_SKILLS_ROOT="$skills" "$@" "$GUARD" bash "$here/run.sh" --task "$tk" --arm bare --host "$h" --rep 1 --out "$T23.out/rows.jsonl" >"$T23.stdout" 2>"$T23.err"
  T23RC=$?; R23="$T23.out/rows.jsonl"
}
canfind() { grep -rlaF -D skip -f "$S23/pats" "$@" 2>/dev/null | sort | tr '\n' ' '; }   # files holding the canary in any of the covered encodings
v23() { rowval "$R23" "$1"; }
# 23-1 a CLI that exits 1 printing the token to stderr (both hosts): the row carries credential-in-output and not the token
for h in codex claude; do
  t23 "$h" errfail "$good"; left="$(canfind "$R23" "$T23.out" "$T23")"
  if [[ $T23RC -eq 4 && "$(v23 error)" == credential-in-output && "$(v23 pass)" == false && "$(v23 error_before)" == "host exit 1:"* && -z "$left" && "$(nrows "$R23")" == 1 \
     && "$(grep -c '^CREDENTIAL IN OUTPUT -- redacted in [0-9]* place(s)$' "$T23.err")" == 1 ]]; then ok=0; else ok=1; fi
  note "23-1/$h CLI exits 1 printing the token: row error credential-in-output (exit 4, one loud line), no canary in row/out/cell/temp root" $ok "rc=$T23RC err=$(v23 error) before=$(v23 error_before) left=[$left]"
done
# 23-2 exit 0 printing the token to stdout: raw, base64, hex (both hosts)
for h in codex claude; do for m in raw b64 hex hexu; do
  t23 "$h" "$m" "$good" EVAL_KEEP=1; left="$(canfind "$R23" "$T23.out" "$T23")"
  if [[ $T23RC -eq 4 && "$(v23 error)" == credential-in-output && "$(v23 pass)" == false && -z "$left" ]] && grep -q 'found \[REDACTED\] here' "$T23"/eval-cell.*/agent-output.txt; then ok=0; else ok=1; fi
  note "23-2/$h/$m token on stdout ($m): the kept answer is redacted in place, row credential-in-output, no canary anywhere" $ok "rc=$T23RC err=$(v23 error) left=[$left]"
done; done
# 23-3 the token inside the JSON answer document: row redacted, error, not graded (no grader metrics)
for h in codex claude; do
  t23 "$h" json "$good" EVAL_KEEP=1; left="$(canfind "$R23" "$T23.out" "$T23")"
  if [[ $T23RC -eq 4 && "$(v23 error)" == credential-in-output && "$(v23 pass)" == false && "$(v23 metrics)" == "{}" && -z "$left" ]] \
     && python3 -I -B -c 'import glob,json,sys; d=json.load(open(glob.glob(sys.argv[1]+"/eval-cell.*/agent-output.txt")[0])); sys.exit(0 if d["note"]=="[REDACTED]" and d["found"]==1 else 1)' "$T23"; then ok=0; else ok=1; fi
  note "23-3/$h the token inside the JSON answer: the stored document stays valid JSON with the value redacted, row credential-in-output, not graded" $ok "rc=$T23RC err=$(v23 error) metrics=$(v23 metrics) left=[$left]"
done
# 23-4 a nested JSON string value of a staged credential FILE (codex auth.json route): that value alone is detected
LEAK="$CAN" t23 codex raw "$good"; left="$(canfind "$R23" "$T23.out" "$T23")"
if [[ $T23RC -eq 4 && "$(v23 error)" == credential-in-output && -z "$left" ]]; then ok=0; else ok=1; fi
note "23-4 codex auth.json route: the nested access_token (>= 16 chars, NOT the whole file) is found on its own" $ok "rc=$T23RC err=$(v23 error) left=[$left]"
# 23-5 a 15-char value is not a secret; a clean run stays free of [REDACTED] and of the new row fields
LEAK="$CAN15" t23 codex raw "$good" EVAL_KEEP=1
if [[ $T23RC -eq 0 && "$(v23 error)" == grader-skipped ]] && ! grep -q 'REDACTED' "$R23" "$T23"/eval-cell.*/agent-output.txt \
   && grep -q "found $CAN15 here" "$T23"/eval-cell.*/agent-output.txt; then ok=0; else ok=1; fi
note "23-5a a 15-char JSON value is NOT treated as a secret: its text stays, no redaction, no error beyond grader-skipped, exit 0" $ok "rc=$T23RC err=$(v23 error)"
for h in codex claude; do
  t23 "$h" clean "$good" EVAL_KEEP=1
  if [[ $T23RC -eq 0 && "$(v23 error)" == grader-skipped ]] && ! grep -q 'REDACTED\|error_before\|credential_paths' "$R23" && python3 -I -B -c 'import json,sys
need = set("task skill split kind language output_valid arm host model rep pass metrics tokens_in tokens_out cost_usd duration_s exit timed_out sandbox order_seed skill_sha skill_tree_sha harness_sha ts error cell_kept".split())
sys.exit(0 if set(json.loads(open(sys.argv[1]).readline())) == need else 1)' "$R23"; then ok=0; else ok=1; fi
  note "23-5b/$h a clean run: the row has exactly the pre-change keys (no error_before, no credential_paths), no [REDACTED]" $ok "rc=$T23RC row=$(cut -c1-200 "$R23")"
done
# 23-6 a secret spanning the scanner's chunk boundary in a 5 MB capture (the answer file)
for h in codex claude; do
  t23 "$h" big "$good" EVAL_KEEP=1; left="$(canfind "$R23" "$T23.out" "$T23")"
  if [[ $T23RC -eq 4 && "$(v23 error)" == credential-in-output && -z "$left" && "$(wc -c <"$(ls "$T23"/eval-cell.*/agent-output.txt)")" -gt 5000000 ]]; then ok=0; else ok=1; fi
  note "23-6/$h the canary straddles the 1 MiB chunk boundary of a 5 MB capture: found and redacted" $ok "rc=$T23RC err=$(v23 error) left=[$left]"
done
# 23-7 EVAL_KEEP=1: home gocache celltmp sbx.* are removed as in any run; work is scanned and a file holding the secret is DELETED
for h in codex claude; do
  t23 "$h" copies "$wt23" EVAL_KEEP=1; left="$(canfind "$R23" "$T23.out" "$T23")"; cellk="$(find "$T23" -mindepth 1 -maxdepth 1 -name 'eval-cell.*' | head -1)"
  gone=""; for n in home gocache celltmp; do [[ -e "$cellk/$n" ]] && gone="$gone $n"; done; [[ -n "$(find "$cellk" -maxdepth 1 -name 'sbx.*')" ]] && gone="$gone sbx"
  if [[ $T23RC -eq 4 && -n "$cellk" && -z "$gone" && ! -e "$cellk/work/notes.txt" && ! -e "$cellk/work/blob.bin" && -f "$cellk/work/keep.txt" && -f "$cellk/work/README.md" && -z "$left" \
     && "$(v23 error)" == "credential-in-kept-files: 2 file(s)" && "$(v23 pass)" == false && "$(v23 credential_paths)" == "['blob.bin', 'notes.txt']" && ! -e "$cellk/.secrets" ]]; then ok=0; else ok=1; fi
  note "23-7/$h EVAL_KEEP=1: home/gocache/celltmp/sbx gone, work/notes.txt (raw) and work/blob.bin (hex in binary) deleted, other work files kept, row credential-in-kept-files with the two paths" $ok "rc=$T23RC err=$(v23 error) paths=$(v23 credential_paths) still=[$gone] left=[$left] cell=$(ls "$cellk" 2>&1 | tr '\n' ' ')"
done
# 23-8 the secrets never appear in the argv or the environment of the helper: a python3 wrapper records both for every redact.py call
mkdir -p "$S23/rec"; REALPY23="$(command -v python3)"
printf '#!/bin/sh\ncase " $* " in *redact.py*) { echo "ARGV: $*"; env; } >>"%s/calls.txt" ;; esac\nexec "%s" "$@"\n' "$S23/rec" "$REALPY23" >"$S23/rec/python3"; chmod +x "$S23/rec/python3"
: >"$S23/rec/calls.txt"
T23PATH="$S23/rec:$S23/bin:$fb:$PATH" t23 claude errfail "$good"
T23PATH="$S23/rec:$S23/bin:$fb:$PATH" CODEX_KEY_ROUTE=1 t23 codex errfail "$good"
if [[ "$(grep -c '^ARGV: .*add-stdin' "$S23/rec/calls.txt")" -ge 2 && "$(grep -c '^ARGV: .*scan-file' "$S23/rec/calls.txt")" -ge 2 && -z "$(canfind "$S23/rec/calls.txt")" ]]; then ok=0; else ok=1; fi
note "23-8 no secret in the argv or environment of any redact.py call (claude token route and codex CODEX_API_KEY route; $(grep -c '^ARGV:' "$S23/rec/calls.txt") calls recorded)" $ok "calls=$(grep -c '^ARGV:' "$S23/rec/calls.txt") leaked-in=[$(canfind "$S23/rec/calls.txt")]"
# 23-9 redact.py on its own: links are not followed, a FIFO does not hang it
RD="$S23/rd"; mkdir -p "$RD/tree/sub" "$RD/outside"; printf 'outside holds %s\n' "$CAN" >"$RD/outside/file"; ln -s "$RD/outside/file" "$RD/tree/link"; ln -s "$RD/outside" "$RD/tree/dlink"
mkfifo "$RD/tree/fifo"; printf 'inside %s\n' "$CAN" >"$RD/tree/sub/hit.txt"; echo clean >"$RD/tree/sub/ok.txt"
printf %s "$CAN" | python3 -I -B "$here/lib/redact.py" add-stdin "$RD/sec"
# (limited.py closes inherited descriptors, so the secrets descriptor is opened INSIDE the bounded command)
python3 -I -B "$here/lib/limited.py" 10 -- bash -c 'exec python3 -I -B "$1" scan-tree 3 "$2" 3<"$3"' _ "$here/lib/redact.py" "$RD/tree" "$RD/sec" >"$RD/o" 2>&1; rrc=$?
if [[ $rrc -eq 3 && ! -e "$RD/tree/sub/hit.txt" && -f "$RD/tree/sub/ok.txt" && -L "$RD/tree/link" && -L "$RD/tree/dlink" && -p "$RD/tree/fifo" \
   && "$(cat "$RD/outside/file")" == "outside holds $CAN" && "$(cat "$RD/o")" == *"deleted sub/hit.txt"* ]]; then ok=0; else ok=1; fi
note "23-9 redact.py scan-tree: a symlink to a file/dir holding the canary is neither read nor deleted, a FIFO does not hang it (rc $rrc), the file inside is deleted" $ok "rc=$rrc out=$(head -c 200 "$RD/o")"

fi
