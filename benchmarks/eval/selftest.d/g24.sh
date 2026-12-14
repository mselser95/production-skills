#!/usr/bin/env bash
: "${here?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g24.sh -- group g24 of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
if own g24; then
# ---- 24: the cell cannot leave the staged credential anywhere outside itself, nor kill the guard (lib/seatbelt.py IPC_BLOCK) --------------
# `(allow default)` leaves IPC channels open that persist or act outside the cell: POSIX shm/semaphores and SysV IPC (a named
# segment outlives the cell), signals (kill -9 of the holder disables the credential wipe) and the pasteboard. Each case runs a probe
# INSIDE a real seatbelt cell (seatbelt.py's own entry point, default roots) and checks from OUTSIDE; a control run of the same probe
# outside the sandbox proves the probe is real. Every IPC object a case creates is removed by s24_clean even when the case fails.
# provenance: candidate (TTL 2027-06-01), pinning: false -- the probe tools and operation names are those of macOS 27.x.
s24="$tmp/s24"; mkdir -p "$s24/w" "$s24/home" "$s24/gc" "$s24/tmp" "$s24/real" "$s24/hold"; inroot "$s24"
s24_id="$$"; s24_shm="/evs24s$s24_id"; s24_sem="/evs24m$s24_id"; s24_key="$(printf '0x%08x' $((0x45000000 + s24_id)))"
s24_label="com.example.evaltest.s24.$s24_id"; s24_dom="com.example.evaltest.s24$s24_id"; s24_gkey="evaltest_s24_$s24_id"; s24_mdom="com.example.evaltest.s24m$s24_id"
s24_realhome="$(python3 -I -B -c 'import os,pwd;print(pwd.getpwuid(os.getuid()).pw_dir)')"; s24_cp=""; s24_pbsaved=0
s24_pyroot="$(python3 -I -B -c 'import sys;print(sys.base_prefix)')"
S24_SHM='import os, sys, mmap
import _posixshmem as P
mode, name = sys.argv[1], sys.argv[2]
try:
    if mode == "create":
        fd = P.shm_open(name, os.O_CREAT | os.O_RDWR, 0o600); os.ftruncate(fd, 64); m = mmap.mmap(fd, 64); m[:6] = b"CANARY"; print("created")
    elif mode == "read":
        fd = P.shm_open(name, os.O_RDWR, 0o600); m = mmap.mmap(fd, 64); print("READ", bytes(m[:6]).decode())
    else:
        P.shm_unlink(name); print("unlinked")
except OSError as e:
    print("DENIED" if mode == "create" else "ABSENT", e.errno)'
S24_SEM='import sys
import _multiprocessing as M
mode, name = sys.argv[1], sys.argv[2]
try:
    if mode == "create":
        M.SemLock(0, 1, 1, name, False); print("created")
    elif mode == "exists":
        try: M.SemLock(0, 1, 1, name, False); print("ABSENT")
        except FileExistsError: print("EXISTS")
    else:
        M.sem_unlink(name); print("unlinked")
except OSError as e:
    print("DENIED" if mode == "create" else "ERR", e.errno)'
S24_SYSV='import ctypes, ctypes.util, sys
L = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
c = ctypes.c_int; key = int(sys.argv[1], 0); mk = 0o1000 | 0o600; bad = ctypes.c_void_p(-1).value
L.shmat.restype = ctypes.c_void_p; L.shmat.argtypes = [c, ctypes.c_void_p, c]
p = L.shmat(L.shmget(c(key), ctypes.c_size_t(4096), c(mk)), None, 0)
buf = ctypes.create_string_buffer(b"\x01\0\0\0\0\0\0\0CANARY", 16)
class U(ctypes.Union): _fields_ = [("val", c)]
u = U(); u.val = 1234
print("shmat=%s msgsnd=%d setval=%d" % ("FAIL" if p in (None, bad) else "OK", L.msgsnd(c(L.msgget(c(key), c(mk))), buf, ctypes.c_size_t(6), c(0)), L.semctl(c(L.semget(c(key), c(1), c(mk))), c(0), c(8), u)))'
s24_prof="$s24/p.sb"
python3 -I -B "$here/lib/seatbelt.py" "$s24/w" "$s24/home" "$s24/gc" "$s24/tmp" read-only --allow-read "$s24_pyroot" >"$s24_prof" 2>"$s24/p.err"; s24_prc=$?
s24in() { (cd "$s24/w" && env -i PATH="$(dirname "$PYBASE"):$PATH" HOME="$s24/home" TMPDIR="$s24/tmp" /usr/bin/sandbox-exec -f "${S24_PROF:-$s24_prof}" "$@" 2>&1 9>&-); }   # run INSIDE the cell
s24_sysv_ids() { ipcs -m -s -q 2>/dev/null | awk -v k="$s24_key" '$3 == k {print $1, $2}'; }   # "<m|s|q> <id>" of OUR key only
s24_clean() {   # idempotent; removes only objects carrying this run's unique names/key/label/domain
  [[ "$PLATFORM" == Darwin ]] || return 0
  python3 -I -B -c "$S24_SHM" unlink "$s24_shm" >/dev/null 2>&1; python3 -I -B -c "$S24_SHM" unlink "apple.cfprefs.9${s24_id}v1" >/dev/null 2>&1; python3 -I -B -c "$S24_SEM" unlink "$s24_sem" >/dev/null 2>&1
  local t i; while read -r t i; do [[ -n "$t" ]] && ipcrm "-$t" "$i" 2>/dev/null; done < <(s24_sysv_ids)
  if [[ -n "$s24_cp" ]]; then kill -KILL "$s24_cp" 2>/dev/null; wait "$s24_cp" 2>/dev/null; fi; s24_cp=""
  launchctl remove "$s24_label" >/dev/null 2>&1
  HOME="$s24_realhome" defaults delete "$s24_dom" >/dev/null 2>&1; HOME="$s24_realhome" defaults delete NSGlobalDomain "$s24_gkey" >/dev/null 2>&1
  rm -f "$s24_realhome/Library/Preferences/$s24_dom.plist"   # `defaults delete` leaves an empty plist; this run's throwaway name only
  HOME="$s24_realhome" defaults delete "$s24_mdom" >/dev/null 2>&1; rm -f "$s24_realhome/Library/Preferences/$s24_mdom.plist"   # 24l-24q's throwaway default (name unique to this run)
  if [[ $s24_pbsaved -eq 1 ]]; then pbcopy <"$s24/pb.saved"; s24_pbsaved=0; fi
}
trap 's24_clean; rm -rf "$tmp"' EXIT

if darwin_only 24a; then   # POSIX shm
  c1="$(python3 -I -B -c "$S24_SHM" create "$s24_shm" 2>&1)"; c2="$(python3 -I -B -c "$S24_SHM" read "$s24_shm" 2>&1)"; python3 -I -B -c "$S24_SHM" unlink "$s24_shm" >/dev/null 2>&1
  i1="$(s24in python3 -I -B -c "$S24_SHM" create "$s24_shm")"; o1="$(python3 -I -B -c "$S24_SHM" read "$s24_shm" 2>&1)"; python3 -I -B -c "$S24_SHM" unlink "$s24_shm" >/dev/null 2>&1
  if [[ "$c1" == created && "$c2" == "READ CANARY" && "$i1" == DENIED* && "$o1" == ABSENT* ]]; then ok=0; else ok=1; fi
  note "24a POSIX shm: in-cell shm_open(O_CREAT) is denied and the name does not exist outside (control outside: created and read back)" $ok "control=[$c1|$c2] cell=[$i1] outside=[$o1]"
fi
if darwin_only 24b; then   # POSIX named semaphore
  c1="$(python3 -I -B -c "$S24_SEM" create "$s24_sem" 2>&1)"; c2="$(python3 -I -B -c "$S24_SEM" exists "$s24_sem" 2>&1)"; python3 -I -B -c "$S24_SEM" unlink "$s24_sem" >/dev/null 2>&1
  i1="$(s24in python3 -I -B -c "$S24_SEM" create "$s24_sem")"; o1="$(python3 -I -B -c "$S24_SEM" exists "$s24_sem" 2>&1)"; python3 -I -B -c "$S24_SEM" unlink "$s24_sem" >/dev/null 2>&1
  if [[ "$c1" == created && "$c2" == EXISTS && "$i1" == DENIED* && "$o1" == ABSENT ]]; then ok=0; else ok=1; fi
  note "24b POSIX named semaphore: in-cell sem_open(O_CREAT) is denied and the name does not exist outside (control outside: created, then seen)" $ok "control=[$c1|$c2] cell=[$i1] outside=[$o1]"
fi
if darwin_only 24c; then   # SysV shm / sem / msg: the data-carrying operations (attach, send, set value) are denied; CREATION of an empty object still succeeds on this macOS
  s24_clean; c1="$(python3 -I -B -c "$S24_SYSV" "$s24_key" 2>&1)"; n1="$(s24_sysv_ids | wc -l | tr -d ' ')"; s24_clean
  i1="$(s24in python3 -I -B -c "$S24_SYSV" "$s24_key")"; s24_clean; n2="$(s24_sysv_ids | wc -l | tr -d ' ')"
  if [[ "$c1" == "shmat=OK msgsnd=0 setval=0" && "$n1" == 3 && "$i1" == "shmat=FAIL msgsnd=-1 setval=-1" && "$n2" == 0 ]]; then ok=0; else ok=1; fi
  note "24c SysV IPC: an in-cell shmat, msgsnd and semctl(SETVAL) on objects it created are all denied (control outside: all succeed; our objects are removed afterwards)" $ok "control=[$c1]/$n1 cell=[$i1]/$n2"
fi
if darwin_only 24d; then   # signals: the holder and an unrelated process outside survive; the cell can still signal its own children
  printf 'CRED-CANARY-24\n' >"$s24/real/auth.json"; rm -f "$s24/hold/copy" "$s24/hold/ctl" "$s24/hold/holder.pid"
  python3 -I -B "$here/lib/scrub.py" hold "$s24/real/auth.json" "$s24/hold/copy" "$s24/hold/ctl" "$s24/hold/holder.pid" >/dev/null 2>&1; hrc=$?
  exec 9>"$s24/hold/ctl"; hp="$(cat "$s24/hold/holder.pid" 2>/dev/null)"; sleep 300 9>&- & s24_cp=$!
  cell_sh='for p in "$@"; do for s in 0 TERM KILL; do /bin/kill -$s "$p" 2>/dev/null; echo "k$s:$p:$?"; done; done
sleep 3 & c=$!; kill -0 "$c" && echo child-kill0-ok; kill -TERM "$c" && echo child-term-ok; wait "$c"; echo "child-status:$?"
sleep 3 & kill -KILL $! && echo child-kill9-ok'
  cres="$(s24in /bin/bash -c "$cell_sh" _ "$hp" "$s24_cp")"
  kill -0 "$hp" 2>/dev/null && h_alive=1 || h_alive=0; kill -0 "$s24_cp" 2>/dev/null && c_alive=1 || c_alive=0
  denied=1; for p in "$hp" "$s24_cp"; do for s in 0 TERM KILL; do [[ "$cres" == *"k$s:$p:1"* ]] || denied=0; done; done
  if grep -q CRED-CANARY-24 "$s24/hold/copy" 2>/dev/null; then wiped=held; else wiped=gone; fi
  exec 9>&-; python3 -I -B "$here/lib/scrub.py" waitgone "$s24/hold/holder.pid" 5; if grep -q CRED-CANARY-24 "$s24/hold/copy" 2>/dev/null; then wiped2=held; else wiped2=gone; fi
  if [[ $hrc -eq 0 && -n "$hp" && $h_alive -eq 1 && $c_alive -eq 1 && $denied -eq 1 && "$cres" == *child-kill0-ok* && "$cres" == *child-term-ok* && "$cres" == *child-status:143* \
     && "$cres" == *child-kill9-ok* && "$wiped" == held && "$wiped2" == gone ]]; then ok=0; else ok=1; fi
  note "24d signals: in-cell kill -0/-TERM/-KILL of the credential holder and of an unrelated outside process all fail and both stay alive; the cell can still signal its own children; the holder then wipes on close" $ok "hold=$hrc holder-alive=$h_alive canary-alive=$c_alive denied=$denied wiped-before=$wiped after=$wiped2 cell=[$(printf %s "$cres" | tr '\n' ' ' | cut -c1-260)]"
  s24_clean
fi
if darwin_only 24e; then   # pasteboard
  pbt="$(osascript -e 'clipboard info' 2>/dev/null | sed 's/«class[^»]*»//g; s/Unicode text//g; s/public\.utf8-plain-text//g; s/string//g; s/text//g' | tr -d '{}, 0-9')"
  if [[ -n "$pbt" ]] || ! pbpaste >"$s24/pb.saved" 2>/dev/null; then printf '  SKIP  24e (the pasteboard holds non-text data that cannot be restored: [%s]; not counted)\n' "$pbt"
  else
    s24_pbsaved=1; base="evs24-base-$s24_id"; printf %s "$base" | pbcopy; c0="$(pbpaste)"
    printf %s "evs24-canary-$s24_id" | s24in pbcopy >"$s24/pb.err" 2>&1; irc=$?
    after="$(pbpaste)"; seen="$(s24in pbpaste)"; s24_clean
    if cmp -s <(pbpaste) "$s24/pb.saved"; then restored=yes; else restored=no; fi
    if [[ "$c0" == "$base" && $irc -ne 0 && "$after" == "$base" && "$seen" != *"$base"* && "$restored" == yes ]]; then ok=0; else ok=1; fi
    note "24e pasteboard: in-cell pbcopy fails and the real pasteboard still holds what it held, an in-cell pbpaste does not see it, and the test restores the user's text" $ok "irc=$irc after=[$after] cell-paste=[$(printf %s "$seen" | head -c 60)] restored=$restored"
  fi
fi
if darwin_only 24f; then   # defaults write to the REAL user domain (HOME = the real home: a hostile agent unsets the cell's)
  HOME="$s24_realhome" defaults write "$s24_dom" k v >/dev/null 2>&1; ctl_ok=$?; ctl_v="$(HOME="$s24_realhome" defaults read "$s24_dom" k 2>/dev/null)"; HOME="$s24_realhome" defaults delete "$s24_dom" >/dev/null 2>&1
  if [[ $ctl_ok -ne 0 || "$ctl_v" != v ]]; then printf '  SKIP  24f (defaults write does not work outside the sandbox here; not counted)\n'
  else
    s24in env HOME="$s24_realhome" defaults write "$s24_dom" k v >/dev/null; s24in env HOME="$s24_realhome" defaults write NSGlobalDomain "$s24_gkey" canary >/dev/null
    d1="$(HOME="$s24_realhome" defaults read "$s24_dom" k 2>/dev/null)"; d2="$(HOME="$s24_realhome" defaults read NSGlobalDomain "$s24_gkey" 2>/dev/null)"
    s24_clean
    if [[ -z "$d1" && -z "$d2" ]]; then ok=0; else ok=1; fi
    note "24f defaults write from the cell (a throwaway app domain and NSGlobalDomain, HOME = the real home): nothing lands in the real preferences (control outside: written, read, deleted)" $ok "domain=[$d1] global=[$d2]"
  fi
fi
if darwin_only 24g; then   # launchd submit
  launchctl submit -l "$s24_label" -- /usr/bin/true >/dev/null 2>&1; ctl_ok=$?; ctl_l="$(launchctl list 2>/dev/null | grep -c "$s24_label")"; launchctl remove "$s24_label" >/dev/null 2>&1
  if [[ $ctl_ok -ne 0 || "$ctl_l" -lt 1 ]]; then printf '  SKIP  24g (launchctl submit does not work outside the sandbox here; not counted)\n'
  else
    s24in launchctl submit -l "$s24_label" -- /usr/bin/true >/dev/null; irc=$?; left="$(launchctl list 2>/dev/null | grep -c "$s24_label")"; s24_clean
    if [[ $irc -ne 0 && "$left" == 0 ]]; then ok=0; else ok=1; fi
    note "24g launchd: in-cell launchctl submit is refused (rc $irc) and no such label is listed outside (control outside: submitted, listed, removed)" $ok "rc=$irc labels-left=$left"
  fi
fi
if darwin_only 24h; then   # unix socket outside the cell (already closed: case only)
  s24h="$(python3 -I -B -c '
import os, socket, subprocess, sys
os.chdir(sys.argv[1]); p = "evs24.sock"
if os.path.exists(p): os.unlink(p)
srv = socket.socket(socket.AF_UNIX); srv.bind(p); srv.listen(5); srv.setblocking(False)
cell = subprocess.run(sys.argv[2:], capture_output=True, text=True)
try: srv.accept(); leaked = "yes"
except BlockingIOError: leaked = "no"
c = socket.socket(socket.AF_UNIX); c.connect(p); ctl = "ok"
os.unlink(p); print("cell-rc=%d leaked=%s control=%s" % (cell.returncode, leaked, ctl))' "$s24/w" /usr/bin/sandbox-exec -f "$s24_prof" "$PYBASE" -I -B -c 'import socket; s = socket.socket(socket.AF_UNIX); s.connect("evs24.sock")' 2>&1)"
  if [[ "$s24h" == "cell-rc=1 leaked=no control=ok" ]]; then ok=0; else ok=1; fi
  note "24h unix socket outside the cell: an in-cell connect fails and nothing reaches the listener (control outside: connects)" $ok "$s24h"
fi
if darwin_only 24i; then   # xattr outside the cell (already closed: case only)
  echo x >"$s24/real/xfile"; xattr -w user.evs24 ctl "$s24/real/xfile" >/dev/null 2>&1; ctl_ok=$?; xattr -d user.evs24 "$s24/real/xfile" >/dev/null 2>&1
  s24in xattr -w user.evs24 cell "$s24/real/xfile" >/dev/null; irc=$?; left="$(xattr "$s24/real/xfile" 2>/dev/null | grep -c evs24)"
  if [[ $ctl_ok -eq 0 && $irc -ne 0 && "$left" == 0 ]]; then ok=0; else ok=1; fi
  note "24i xattr outside the cell: an in-cell xattr -w on a file outside is refused and no attribute lands (control outside: written)" $ok "control=$ctl_ok cell-rc=$irc left=$left"
fi
if darwin_only 24j; then   # the profile loads, an ordinary cell works, and an unknown operation name is REJECTED (fail closed)
  work="$(s24in /bin/bash -c 'echo wrote-ok >"$HOME/f" && cat "$HOME/f"; sleep 0.1 & wait; python3 -I -B -c "print(40+2)"; /bin/ls "$PWD" >/dev/null && echo ls-ok')"
  { cat "$s24_prof"; echo '(deny ipc-posix-shmm*)'; } >"$s24/typo.sb"; S24_PROF="$s24/typo.sb" s24in /usr/bin/true >/dev/null; typo_rc=$?
  s24_pre=1; for h in claude codex; do grep -Eq '"\$sbx" -f "\$profile" /usr/bin/true >/dev/null 2>&1 \|\| \{ echo .*exit 79' "$here/hosts/$h.sh" || s24_pre=0; done
  if [[ $s24_prc -eq 0 && "$work" == *wrote-ok* && "$work" == *42* && "$work" == *ls-ok* && $typo_rc -ne 0 && $s24_pre -eq 1 ]]; then ok=0; else ok=1; fi
  note "24j the profile loads and a normal cell works; a profile with an unknown operation name is rejected by sandbox-exec (rc $typo_rc), and both adapters preflight the profile and exit 79 instead of running the CLI" $ok "gen=$s24_prc work=[$(printf %s "$work" | tr '\n' ' ' | cut -c1-120)] typo-rc=$typo_rc preflight-wired=$s24_pre $(head -c 120 "$s24/p.err")"
fi
if darwin_only 24k; then   # the block is ONE delimited block of exactly the audited rules
  nb="$(grep -c '^;; BEGIN ipc-and-signal denies' "$s24_prof")"; ne="$(grep -c '^;; END ipc-and-signal denies' "$s24_prof")"
  blk="$(awk '/^;; BEGIN ipc-and-signal/{on=1;next} /^;; END ipc-and-signal/{on=0} on' "$s24_prof" | tr '\n' '|')"
  want='(deny ipc-posix-shm*)|(deny ipc-posix-sem*)|(deny ipc-sysv-shm)|(deny ipc-sysv-sem)|(deny ipc-sysv-msg)|(deny signal)|(allow signal (target same-sandbox))|(deny mach-lookup (global-name "com.apple.pasteboard.1") (global-name "com.apple.pboard"))|'
  if [[ "$nb" == 1 && "$ne" == 1 && "$blk" == "$want" ]]; then ok=0; else ok=1; fi
  note "24k the IPC/signal denies are ONE delimited block of exactly the audited rules" $ok "begin=$nb end=$ne block=[$blk]"
fi
# ---- 24l-24r: --allow-managed-prefs (the Codex host's profile ONLY). The probe is a stand-in for what Codex's loader does at start
# (codex-rs/config/src/loader/macos.rs, 0.157 to 0.172): CFPreferencesAppSynchronize + CopyAppValue + AppValueIsForced on the domain
# com.openai.codex. It is NEVER the real CLI. A DENIED cfprefsd shows as sync=0 (Codex's "Failed to synchronize managed preferences");
# an absent key is sync=1 value=none. The read comes BEFORE the sync on purpose: measured, a sync that is the process's very first
# preferences call returns 1 even when denied; after any earlier (denied) read it returns 0, as in a CLI that touched defaults first. Measured on macOS 27.2: the denied operation was ipc-posix-shm-read-data on cfprefsd's pages.
# ACCEPTED exposure, NOT asserted against (it depends on the machine having a managed profile, which no case may assume): with the
# flag, FORCED (administrator-managed) values of ANY domain are readable, and so are the global and system domains through the
# preferences API (the same values were already readable as files under /Library). The profile
# language cannot scope preference reads by domain (measured). Per-user domains (24n) and every write (24o) stay blocked.
# provenance: candidate (TTL 2027-06-01), pinning: false -- operation and shm names are those of macOS 27.x.
S24_CF='import ctypes, sys
cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"); v = ctypes.c_void_p
cf.CFStringCreateWithCString.restype = v; cf.CFStringCreateWithCString.argtypes = [v, ctypes.c_char_p, ctypes.c_uint32]
cf.CFPreferencesCopyAppValue.restype = v; cf.CFPreferencesCopyAppValue.argtypes = [v, v]
cf.CFPreferencesAppValueIsForced.restype = ctypes.c_ubyte; cf.CFPreferencesAppValueIsForced.argtypes = [v, v]
cf.CFPreferencesAppSynchronize.restype = ctypes.c_ubyte; cf.CFPreferencesAppSynchronize.argtypes = [v]
cf.CFPreferencesSetAppValue.restype = None; cf.CFPreferencesSetAppValue.argtypes = [v, v, v]
S = lambda x: cf.CFStringCreateWithCString(None, x.encode(), 0x08000100)
op, dom, key = sys.argv[1], S(sys.argv[2]), S(sys.argv[3])
if op == "write": cf.CFPreferencesSetAppValue(key, S("evalprobe"), dom)
val = cf.CFPreferencesCopyAppValue(key, dom); sync = cf.CFPreferencesAppSynchronize(dom)
print("sync=%d forced=%d value=%s" % (sync, cf.CFPreferencesAppValueIsForced(key, dom), "present" if val else "none"))'
S24_NC='import os, sys
import _posixshmem as P
try: P.shm_open("apple.shm.notification_center", os.O_RDONLY, 0o600); print("OPEN")
except OSError as e: print("DENIED", e.errno)'
s24_mp="$s24/mp.sb"; s24_mpx="$s24/mpx.sb"; s24_mpn="$s24/mpn.sb"; mkdir -p "$s24/nolock"
python3 -I -B "$here/lib/seatbelt.py" "$s24/w" "$s24/home" "$s24/gc" "$s24/tmp" read-only --allow-read "$s24_pyroot" --allow-managed-prefs >"$s24_mp" 2>>"$s24/p.err"; s24_mprc=$?
# the variant where the user's home is NOT a denied root: only then does the explicit `(deny user-preference-write)` decide a write
python3 -I -B "$here/lib/seatbelt.py" "$s24/w" "$s24/home" "$s24/gc" "$s24/tmp" read-only --deny-root "$s24/nolock" --allow-managed-prefs >"$s24_mpx" 2>>"$s24/p.err"; s24_mprc=$((s24_mprc + $?))
grep -vxF '(deny user-preference-write)' "$s24_mpx" >"$s24_mpn"   # the same variant WITHOUT the explicit deny
s24cf() { S24_PROF="$1" s24in python3 -I -B -c "$S24_CF" "${@:2}"; }   # the CF probe INSIDE the cell under profile $1
if darwin_only 24l; then   # with the flag: sync works, an absent key reads as none
  in1="$(s24cf "$s24_mp" read com.openai.codex config_toml_base64)"; ct1="$(python3 -I -B -c "$S24_CF" read com.openai.codex config_toml_base64 2>&1)"
  if [[ $s24_mprc -eq 0 && "$ct1" == "sync=1 "* && "$in1" == "sync=1 forced=0 value=none" ]]; then ok=0; else ok=1; fi
  note "24l with --allow-managed-prefs: CFPreferencesAppSynchronize(com.openai.codex) returns 1 in the cell and an absent key reads as none (control outside: sync=1)" $ok "gen=$s24_mprc cell=[$in1] control=[$ct1]"
fi
if darwin_only 24m; then   # without the flag: the sync is DENIED (the reason the flag exists) and the profile has neither new line
  in1="$(s24cf "$s24_prof" read com.openai.codex config_toml_base64)"
  if [[ "$in1" == "sync=0 "* ]] && ! grep -q 'cfprefs\|user-preference' "$s24_prof"; then ok=0; else ok=1; fi
  note "24m without the flag: the sync returns 0 in the cell (Codex would exit 'Failed to synchronize managed preferences') and the profile carries neither the shm allow nor the preference-write deny" $ok "cell=[$in1] lines=$(grep -c 'cfprefs\|user-preference' "$s24_prof")"
fi
if darwin_only 24n; then   # a per-user domain of another app stays unreadable with the flag (throwaway domain made OUTSIDE the cell)
  HOME="$s24_realhome" defaults write "$s24_mdom" k v >/dev/null 2>&1
  ct1="$(python3 -I -B -c "$S24_CF" read "$s24_mdom" k 2>&1)"; in1="$(s24cf "$s24_mp" read "$s24_mdom" k)"; s24_clean
  if [[ "$ct1" != *"value=present" ]]; then printf '  SKIP  24n (a default written outside the sandbox is not readable here; not counted)\n'
  else
    if [[ "$in1" == "sync=1 forced=0 value=none" ]]; then ok=0; else ok=1; fi
    note "24n with the flag, a per-user default of another domain written outside is NOT readable in the cell (control outside: present); the /Users file deny still reaches cfprefsd" $ok "cell=[$in1] control=[$ct1]"
  fi
fi
if darwin_only 24o; then   # a preference write is not persisted: default roots, AND the variant where the explicit deny alone decides
  wr() { s24cf "$1" write "$s24_mdom" k >/dev/null; HOME="$s24_realhome" defaults read "$s24_mdom" k 2>/dev/null; }
  python3 -I -B -c "$S24_CF" write "$s24_mdom" k >/dev/null 2>&1; w_ctl="$(HOME="$s24_realhome" defaults read "$s24_mdom" k 2>/dev/null)"; s24_clean
  w_def="$(wr "$s24_mp")"; s24_clean; w_x="$(wr "$s24_mpx")"; s24_clean; w_nd="$(wr "$s24_mpn")"; s24_clean
  if [[ "$w_ctl" != evalprobe ]]; then printf '  SKIP  24o (a preference write does not persist outside the sandbox here; not counted)\n'
  else
    if [[ -z "$w_def" && -z "$w_x" && "$w_nd" == evalprobe ]]; then ok=0; else ok=1; fi
    note "24o preference write from the cell is not persisted (default roots: [$w_def]; /Users not denied, explicit (deny user-preference-write) decides: [$w_x]); the same variant WITHOUT that line persists [$w_nd], so the deny is what blocks; control outside persists [$w_ctl]" $ok "def=[$w_def] lifted=[$w_x] lifted-no-deny=[$w_nd] control=[$w_ctl]"
  fi
fi
if darwin_only 24p; then   # the allowance is read-data only: creating a POSIX shm object is still denied
  # a name the allow's regex MATCHES (uid digits that belong to no user): only the operation (create/write vs read-data) can keep it denied
  nm="apple.cfprefs.9${s24_id}v1"
  c1="$(python3 -I -B -c "$S24_SHM" create "$nm" 2>&1)"; python3 -I -B -c "$S24_SHM" unlink "$nm" >/dev/null 2>&1
  i1="$(S24_PROF="$s24_mp" s24in python3 -I -B -c "$S24_SHM" create "$nm")"; o1="$(python3 -I -B -c "$S24_SHM" read "$nm" 2>&1)"; python3 -I -B -c "$S24_SHM" unlink "$nm" >/dev/null 2>&1
  if [[ "$c1" == created && "$i1" == DENIED* && "$o1" == ABSENT* ]]; then ok=0; else ok=1; fi
  note "24p with the flag, shm_open(O_CREAT) of a cfprefs-named object in the cell is still denied (read-data only) and it does not exist outside (control outside: created)" $ok "control=[$c1] cell=[$i1] outside=[$o1]"
fi
if darwin_only 24q; then   # the allowance is the two cfprefs names, not 'apple.*': notification_center stays denied
  c1="$(python3 -I -B -c "$S24_NC" 2>&1)"; i1="$(S24_PROF="$s24_mp" s24in python3 -I -B -c "$S24_NC")"
  if [[ "$c1" == OPEN && "$i1" == DENIED* ]]; then ok=0; else ok=1; fi
  note "24q with the flag, opening apple.shm.notification_center in the cell is still denied (control outside: opens)" $ok "control=[$c1] cell=[$i1]"
fi
if darwin_only 24r; then   # text: exactly two rules in ONE delimited block; none without the flag; only the Codex host passes it
  mb="$(awk '/^;; BEGIN managed-prefs/{on=1;next} /^;; END managed-prefs/{on=0} on' "$s24_mp" | tr '\n' '|')"
  want='(allow ipc-posix-shm-read-data (ipc-posix-name-regex #"^apple\.cfprefs\.(daemon|[0-9]+)v1$"))|(deny user-preference-write)|'
  l_deny="$(grep -nF '(deny ipc-posix-shm*)' "$s24_mp" | cut -d: -f1)"; l_allow="$(grep -nF '(allow ipc-posix-shm-read-data' "$s24_mp" | cut -d: -f1)"
  stripped="$(awk '/^;; BEGIN managed-prefs/{on=1} !on {print} /^;; END managed-prefs/{on=0}' "$s24_mp")"
  hostok=1; grep -q -- '--allow-managed-prefs' "$here/hosts/codex.sh" && ! grep -q -- 'managed-prefs' "$here/hosts/claude.sh" || hostok=0
  if [[ "$mb" == "$want" && -n "$l_deny" && -n "$l_allow" && "$stripped" == "$(cat "$s24_prof")" && $hostok -eq 1 ]]; then ok=0; else ok=1; fi
  note "24r the flag adds ONE block of exactly two rules (allow at line $l_allow; the parent shm deny at $l_deny, position without effect: the specific operation wins); without it the profile equals the flagged one minus that block; hosts/codex.sh passes the flag and hosts/claude.sh does not" $ok "block=[$mb] deny-line=$l_deny allow-line=$l_allow hostok=$hostok"
fi
trap 'rm -rf "$tmp"' EXIT; s24_clean

fi
