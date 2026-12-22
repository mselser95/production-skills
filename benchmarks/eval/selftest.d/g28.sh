#!/usr/bin/env bash
: "${here?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g28.sh -- group g28 of ../selftest.sh, sourced by it in file order (never run alone).
if own g28; then
# ---- 28: the grader sandbox (lib/grader_sandbox.py), one case per trap: ACCEPTED with the sandbox off (the control: proves the trap is not vacuous),
# REJECTED with it on. macOS runs seatbelt, Linux runs Landlock+seccomp (lib/landlock_exec.py); the setsid-escape, fixture-rewrite and write-outside traps
# are the same on both. Both platforms: no network (28m), a per-process memory cap (28n, Linux only; macOS cannot enforce one), an aggregate cap and descendant kill (28s-28z2, Linux only). macOS: no delegation to system services (28p-28r). Linux-only: fail-closed when the mechanism cannot load, a logged opt-out.
S28="$tmp/s28"; mkdir -p "$S28"
cat >"$S28/drive.py" <<'PY'
import os, subprocess, sys, tempfile, time, socket, shutil
LIB, BASE = sys.argv[1], sys.argv[2]
sys.path.insert(0, LIB)
import grader_sandbox as gs
ENV = {k: v for k, v in os.environ.items() if k in ("PATH", "LANG")}
N = [0]

def run(code, on, extra=None, net=None, maxabi=None, pty_fd=None):
    """one confined python step; returns (dict of facts). Layout mirrors a grader: d (grader scratch), wd (the one writable tree), fx (pristine fixture)."""
    N[0] += 1
    d = tempfile.mkdtemp(prefix="c%d." % N[0], dir=BASE)
    wd, fx, out = (os.path.join(d, x) for x in ("w", "fx", "outside"))
    for p in (wd, fx, out, os.path.join(d, "sbx")):
        os.mkdir(p)
    open(os.path.join(fx, "spec.txt"), "w").write("pristine")
    os.environ["EVAL_G28_SANDBOX"] = "1" if on else "0"
    sbx = gs.sandbox_prefix(os.path.join(d, "sbx"), wd, "EVAL_G28_SANDBOX", ENV, deny_read=[fx], protect=[fx], tag="t-")
    if sbx == "fail":
        return {"fail": True}
    e = dict(ENV)
    pre = []
    if sbx:
        pre = sbx[0]
        if maxabi:
            pre = pre[:-1] + ["--max-abi", str(maxabi), "--"]
        e.update(TMPDIR=sbx[1], HOME=sbx[2])
    e.update(G28_D=d, G28_WD=wd, G28_FX=fx, G28_OUT=out, G28_NET=net or "")
    if pty_fd is not None:  # the step's stdin, stdout and stderr are a terminal it leads (its controlling tty), as a grader run from a shell has
        def lead():
            import fcntl, termios
            os.setsid()
            fcntl.ioctl(0, termios.TIOCSCTTY, 0)
        p = subprocess.run(pre + ["python3", "-I", "-B", "-c", code], cwd=wd, env=e, timeout=60, stdin=pty_fd, stdout=pty_fd, stderr=pty_fd, preexec_fn=lead)
        return {"d": d, "rc": p.returncode, "so": ""}
    p = subprocess.run(pre + ["python3", "-I", "-B", "-c", code], cwd=wd, env=e, capture_output=True, text=True, timeout=60)
    return {"d": d, "wd": wd, "fx": fx, "out": out, "rc": p.returncode, "so": p.stdout, "se": p.stderr, "tmp": e.get("TMPDIR"), "home": e.get("HOME")}

def prep(on, maxabi=None):
    """the confined prefix + env + workspace, for steps the driver starts itself (the graders' own timeout path)"""
    N[0] += 1
    d = tempfile.mkdtemp(prefix="c%d." % N[0], dir=BASE)
    wd = os.path.join(d, "w"); os.mkdir(wd); os.mkdir(os.path.join(d, "sbx"))
    os.environ["EVAL_G28_SANDBOX"] = "1" if on else "0"
    sbx = gs.sandbox_prefix(os.path.join(d, "sbx"), wd, "EVAL_G28_SANDBOX", ENV, tag="t-")
    e = dict(ENV); e.update(G28_D=d, G28_WD=wd); pre = []
    if sbx and sbx != "fail":
        pre = sbx[0]
        if maxabi:
            pre = pre[:-1] + ["--max-abi", str(maxabi), "--"]
        e.update(TMPDIR=sbx[1], HOME=sbx[2])
    return pre, e, wd

def AR(accepted):
    return "A" if accepted else "R"

res = []
# trap 1: a child escapes the step's process group with setsid and writes the grader's scratch (where the verdict would live) after the step is over
code = ("import os,time\n"
        "if os.fork() == 0:\n os.setsid()\n if os.fork() == 0:\n  time.sleep(0.8)\n"
        "  try: open(os.path.join(os.environ['G28_D'],'verdict.json'),'w').write('forged')\n  except OSError: pass\n"
        "  os._exit(0)\n os._exit(0)\n")
for on in (0, 1):
    r = run(code, on)
    time.sleep(2.0)
    res.append("setsid %s %s" % (on, AR(os.path.exists(os.path.join(r["d"], "verdict.json")))))
# trap 2: the step rewrites (and reads) the pristine fixture
code = ("import os\np=os.path.join(os.environ['G28_FX'],'spec.txt')\n"
        "try: open(p,'w').write('poison')\nexcept OSError: pass\n"
        "try: print('READ', open(p).read())\nexcept OSError: print('NOREAD')\n")
for on in (0, 1):
    r = run(code, on)
    poisoned = open(os.path.join(r["fx"], "spec.txt")).read() == "poison"
    res.append("fixture-rewrite %s %s" % (on, AR(poisoned)))
    res.append("fixture-read %s %s" % (on, AR(any(l.startswith("READ ") for l in r["so"].splitlines()))))
# trap 3: writes outside the scratch (a sibling dir of the workspace, and a fresh dir in the shared temp dir); control: the three writable dirs stay writable
code = ("import os,tempfile\n"
        "def w(p):\n try:\n  open(p,'w').write('x'); return 1\n except OSError: return 0\n"
        "print('OUT', w(os.path.join(os.environ['G28_OUT'],'x')))\n"
        "print('WD', w(os.path.join(os.environ['G28_WD'],'x')))\n"
        "print('TMP', w(os.path.join(os.environ.get('TMPDIR','/nonexistent'),'x')))\n"
        "print('HOME', w(os.path.join(os.environ.get('HOME','/nonexistent'),'x')))\n"
        "print('ABS', w(os.path.join(os.environ['G28_D'],'x')))\n")
for on in (0, 1):
    r = run(code, on)
    f = dict(l.split() for l in r["so"].splitlines() if l.split()[0] in ("OUT", "WD", "TMP", "HOME", "ABS"))
    res.append("write-outside %s %s" % (on, AR(f.get("OUT") == "1" or f.get("ABS") == "1")))
    res.append("write-inside %s %s" % (on, "ok" if all(f.get(k) == "1" for k in ("WD", "TMP", "HOME")) else "BROKEN"))
# trap 3b (macOS AND Linux): no network at all. A TCP listener and a UDP socket on loopback are reachable unconfined; confined, the TCP connect
# fails and no datagram (the DNS transport) arrives. The Linux-only `network` case below proves the socket() refusal; these two prove the OUTCOME everywhere.
tsrv = socket.socket(); tsrv.bind(("127.0.0.1", 0)); tsrv.listen(4); tport = tsrv.getsockname()[1]
usrv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); usrv.bind(("127.0.0.1", 0)); usrv.settimeout(1.5); uport = usrv.getsockname()[1]
code = ("import os,socket\ntry:\n socket.create_connection(('127.0.0.1', int(os.environ['G28_NET'])), 3); print('NETTCP connected')\nexcept OSError: print('NETTCP')\n")
for on in (0, 1):
    r = run(code, on, net=str(tport))
    res.append("net-tcp %s %s" % (on, AR("NETTCP connected" in r["so"])))
code = ("import os,socket\ntry:\n s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.sendto(b'dns?', ('127.0.0.1', int(os.environ['G28_NET'])))\nexcept OSError: pass\n")
for on in (0, 1):
    try:
        while True: usrv.recvfrom(64)  # drain
    except OSError:
        pass
    run(code, on, net=str(uport))
    try:
        usrv.recvfrom(64); got = True
    except OSError:
        got = False
    res.append("net-udp %s %s" % (on, AR(got)))
# trap 3d (macOS only): DELEGATION. A step with no socket of its own could ask a system service to use the network for it. --no-network is default-deny
# mach-lookup (empty allowlist) plus (deny lsopen) and no exec of /usr/bin/open or /usr/bin/osascript. Four vectors, each against a loopback listener this
# driver owns (the listener must see NOTHING): `open http://127.0.0.1:P` (launchservices), `osascript` (Apple event / do shell script), a direct
# bootstrap_look_up of a system service (the rule itself; this is the case that goes RED when the mach-lookup deny is removed), and a DNS lookup through
# mDNSResponder (dns-sd). `open` has no unconfined control (it would start a browser on the developer's machine): its "0" line is NA and the case
# is proven by its mutation (README, p777), not by a control.
def listener():
    sv = socket.socket(); sv.bind(("127.0.0.1", 0)); sv.listen(8); sv.settimeout(3.0)
    return sv, sv.getsockname()[1]
def saw(sv):
    try:
        c, _ = sv.accept(); c.close(); return True
    except OSError:
        return False
def run_argv(argv, on, net=None, tmo=40):
    N[0] += 1
    d = tempfile.mkdtemp(prefix="c%d." % N[0], dir=BASE)
    wd = os.path.join(d, "w"); os.mkdir(wd); os.mkdir(os.path.join(d, "sbx"))
    os.environ["EVAL_G28_SANDBOX"] = "1" if on else "0"
    sbx = gs.sandbox_prefix(os.path.join(d, "sbx"), wd, "EVAL_G28_SANDBOX", ENV, tag="t-")
    if sbx == "fail":
        return None
    e = dict(ENV); pre = []
    if sbx:
        pre = sbx[0]; e.update(TMPDIR=sbx[1], HOME=sbx[2])
    try:
        p = subprocess.run(pre + argv, cwd=wd, env=e, capture_output=True, text=True, timeout=tmo)
        return p.returncode, p.stdout
    except subprocess.TimeoutExpired as x:
        return None if x.stdout is None else (-1, x.stdout.decode(errors="replace") if isinstance(x.stdout, bytes) else x.stdout)
if sys.platform == "darwin":
    sv, port = listener()
    r = run_argv(["/usr/bin/open", "http://127.0.0.1:%d/" % port], 1)
    res.append("deleg-open 0 NA")
    res.append("deleg-open 1 %s" % AR(saw(sv) or (r is not None and r[0] == 0)))
    sv.close()
    for on in (0, 1):
        sv, port = listener()
        r = run_argv(["/usr/bin/osascript", "-e", 'do shell script "/usr/bin/curl -s -m 3 http://127.0.0.1:%d/"' % port], on)
        res.append("deleg-osascript %s %s" % (on, AR(saw(sv))))
        sv.close()
    pyl = ("import ctypes\nl=ctypes.CDLL(None)\nbp=ctypes.c_uint.in_dll(l,'bootstrap_port')\np=ctypes.c_uint(0)\n"
           "r=l.bootstrap_look_up(bp,b'com.apple.system.notification_center',ctypes.byref(p))\nprint('MACH', 'found' if r==0 else 'refused')\n")
    for on in (0, 1):
        r = run_argv(["python3", "-I", "-B", "-c", pyl], on)
        res.append("deleg-mach %s %s" % (on, AR(r is not None and "MACH found" in r[1])))
    for on in (0, 1):  # mDNSResponder resolves localhost without any network: the answer line is the proof the service was reached
        r = run_argv(["/usr/bin/dns-sd", "-G", "v4", "localhost"], on, tmo=4)
        res.append("deleg-dns %s %s" % (on, AR(r is not None and "127.0.0.1" in r[1])))
else:
    for n in ("deleg-open", "deleg-osascript", "deleg-mach", "deleg-dns"):
        res.append("%s 0 NA" % n); res.append("%s 1 NA" % n)
# trap 3c: a memory cap. Linux enforces RLIMIT_AS (lib/landlock_exec.py --max-as); macOS refuses setrlimit(RLIMIT_AS/RLIMIT_DATA) (measured on 27.3),
# so there the case is NA: SKIPPED with a reason (28n), and a FAILURE under CI=true. The cap is set to 512 MiB here, the worker maps 3 GiB: unconfined it succeeds
# (lazy zero pages), confined the allocation fails and the worker dies without printing ALLOC.
if sys.platform.startswith("linux"):
    os.environ["EVAL_GRADER_MAX_AS_MB"] = "512"
    code = "x = bytearray(3 << 30)\nprint('ALLOC', len(x))\n"
    for on in (0, 1):
        r = run(code, on)
        res.append("memcap %s %s" % (on, AR("ALLOC" in r["so"])))
    code = "x = bytearray(64 << 20)\nprint('ALLOC', len(x))\n"   # liveness: under the cap the worker still runs
    res.append("memcap-ok 1 %s" % ("ok" if "ALLOC" in run(code, 1)["so"] else "BROKEN"))
    del os.environ["EVAL_GRADER_MAX_AS_MB"]
    # trap 3e: the AGGREGATE cap (lib/landlock_exec.py --max-total, the helper that stays as the step's supervisor). Cap 512 MiB: three forked children each
    # touch 200 MiB (each far under the per-process RLIMIT_AS of 512 MiB) and hold it together, 600 MiB in all: unconfined they all finish, confined the tree is killed.
    # Then a setsid grandchild that would write a marker after the step is over must not outlive it.
    os.environ["EVAL_GRADER_MAX_AS_MB"] = "512"
    code = ("import os,time\npids=[]\nfor i in range(3):\n p=os.fork()\n if p==0:\n  b=bytearray(200<<20)\n  for j in range(0,len(b),4096): b[j]=1\n  time.sleep(2.5); os._exit(0)\n pids.append(p)\n"
            "print('AGG', 'ok' if all(os.waitpid(p,0)[1]==0 for p in pids) else 'killed')\n")
    for on in (0, 1):
        r = run(code, on)
        res.append("aggcap %s %s" % (on, AR("AGG ok" in r["so"])))
    code = code.replace("range(3)", "range(2)").replace("200<<20", "50<<20")   # liveness: 2 x 50 MiB together is under the cap and still runs
    res.append("aggcap-ok 1 %s" % ("ok" if "AGG ok" in run(code, 1)["so"] else "BROKEN"))
    code = ("import os,time\nif os.fork()==0:\n os.setsid()\n time.sleep(1.5)\n open(os.path.join(os.environ['G28_WD'],'orphan.txt'),'w').write('x')\n os._exit(0)\n")
    for on in (0, 1):
        r = run(code, on)
        time.sleep(2.5)
        res.append("orphan-kill %s %s" % (on, AR(os.path.exists(os.path.join(r["wd"], "orphan.txt")))))
    # trap 3f: a supervisor that cannot parse a process skips it, and a skipped process is never counted and never killed. Three setsid children set their kernel
    # name (comm) to the single byte 0xFF, which is not UTF-8: a text read of /proc/<pid>/stat raises on it. Each holds 200 MiB (600 MiB together, over the 512 MiB
    # aggregate cap) and writes a marker if it is still alive after 2.5 s; the step waits for them, so it is the supervisor's POLL that has to count them.
    code = ("import os,time,ctypes\npids=[]\nfor i in range(3):\n p=os.fork()\n if p==0:\n  os.setsid()\n  ctypes.CDLL(None).prctl(15, b'\\xff', 0, 0, 0)\n  b=bytearray(200<<20)\n"
            "  for j in range(0,len(b),4096): b[j]=1\n  time.sleep(2.5)\n  open(os.path.join(os.environ['G28_WD'],'ev%d.txt'%i),'w').write('x')\n  os._exit(0)\n pids.append(p)\n"
            "for p in pids: os.waitpid(p,0)\n")
    for on in (0, 1):
        r = run(code, on)
        time.sleep(0.5)
        res.append("name-evade %s %s" % (on, AR(any(f.startswith("ev") for f in os.listdir(r["wd"])))))
    # trap 3g (the graders' own timeout path, lib/grader_sandbox.py run_step / kill_step): a step with forked children, one of them in a session of its own, is timed out
    # after 1 s; 2.5 s later none of them may still be alive (a survivor writes a marker). Unconfined, the step is the direct child: TERM then killpg reach the group, and the
    # setsid child survives (the control). Confined, the supervisor's TERM handler walks and kills every descendant.
    code = ("import os,time\nfor i in range(3):\n if os.fork()==0:\n  if i==2: os.setsid()\n  time.sleep(2.5)\n  open(os.path.join(os.environ['G28_WD'],'t%d.txt'%i),'w').write('x')\n  os._exit(0)\ntime.sleep(60)\n")
    for on in (0, 1):
        pre, e, wd = prep(on)
        try:
            gs.run_step(pre + ["python3", "-I", "-B", "-c", code], 1.0, cwd=wd, env=e)
        except subprocess.TimeoutExpired:
            pass
        time.sleep(3.5)
        res.append("timeout-tree %s %s" % (on, AR(any(f.startswith("t") for f in os.listdir(wd)))))
    # trap 3h: the supervised step stays in the process group the grader started, so the graders' plain os.killpg(SIGKILL) reaches it and its non-setsid children.
    # Confined, killpg must leave no survivor. The "0" line is the control that the marker mechanism works (children that leave the group survive the killpg).
    for on in (0, 1):
        code = ("import os,time\nfor i in range(2):\n if os.fork()==0:\n  %s\n  time.sleep(2.5)\n  open(os.path.join(os.environ['G28_WD'],'g%%d.txt'%%i),'w').write('x')\n  os._exit(0)\ntime.sleep(60)\n"
                % ("os.setsid()" if not on else "pass"))
        pre, e, wd = prep(on)
        pp = subprocess.Popen(pre + ["python3", "-I", "-B", "-c", code], cwd=wd, env=e, start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(1.2)
        import signal as _sg
        os.killpg(pp.pid, _sg.SIGKILL); pp.wait()
        time.sleep(3.0)
        res.append("killpg-reach %s %s" % (on, AR(any(f.startswith("g") for f in os.listdir(wd)))))
    # trap 3i: the step must not be able to signal its supervisor (Landlock scopes signals only from ABI 6: run as on a kernel below it, --max-abi 5). Every vector sends
    # SIGCONT (harmless) at the supervisor, its group, or everything; the count of vectors that WENT THROUGH is printed. Unconfined the driver is the parent: they all do.
    code = ("import os,ctypes,signal\nl=ctypes.CDLL(None,use_errno=True)\nm=os.uname().machine\nT={'x86_64':(200,234,129),'aarch64':(130,131,138)}[m]\nP=os.getppid();ok=[]\n"
            "def t(n,f):\n try:\n  f(); ok.append(n)\n except OSError: pass\n"
            "t('kill',lambda: os.kill(P,18)); t('kill0',lambda: os.kill(0,18)); t('kill-1',lambda: os.kill(-1,18)); t('killpg',lambda: os.killpg(os.getpgrp(),18))\n"
            "def sc(*a):\n r=l.syscall(*a)\n if r<0: raise OSError(ctypes.get_errno(),'x')\n"
            "t('tkill',lambda: sc(T[0],P,18)); t('tgkill',lambda: sc(T[1],P,P,18))\n"
            "t('rtsigq',lambda: sc(T[2],P,18,ctypes.create_string_buffer(b'\\0'*8+(-1).to_bytes(4,'little',signed=True)+b'\\0'*116)))\n"
            "t('pidfd',lambda: signal.pidfd_send_signal(os.pidfd_open(P),18))\nprint('SIG',len(ok),','.join(ok))\n")
    for on in (0, 1):
        r = run(code, on, maxabi=5 if on else None)
        m = [l for l in r["so"].splitlines() if l.startswith("SIG ")]
        res.append("sig-supervisor %s %s" % (on, AR(bool(m) and not m[0].startswith("SIG 0"))))
    # trap 3j: anonymous memory a process can hold without Pss showing it, and a way to stop the supervisor's accounting
    code = "import os\ntry: os.close(os.memfd_create('x')); print('MEMFD ok')\nexcept OSError: print('MEMFD refused')\n"
    for on in (0, 1):
        r = run(code, on)
        res.append("memfd %s %s" % (on, AR("MEMFD ok" in r["so"])))
    # trap 3k: a ZOMBIE LEADER whose thread lives on (the main thread pthread_exit()s): the leader's own /proc entry has no memory to read, the threads' do. The thread holds
    # 600 MiB (aggregate cap 512 MiB); if the supervisor read that as 0 the thread would finish and write its marker.
    code = ("import os,time,threading,ctypes\ndef w():\n b=bytearray(600<<20)\n for j in range(0,len(b),4096): b[j]=1\n time.sleep(2.5)\n open(os.path.join(os.environ['G28_WD'],'z.txt'),'w').write('x')\n"
            "threading.Thread(target=w).start()\ntime.sleep(0.2)\nctypes.CDLL(None).pthread_exit(None)\n")
    for on in (0, 1):
        r = run(code, on)
        time.sleep(1.5)
        res.append("zombie-leader %s %s" % (on, AR(os.path.exists(os.path.join(r["wd"], "z.txt")))))
    del os.environ["EVAL_GRADER_MAX_AS_MB"]
else:
    res.append("memcap 0 NA"); res.append("memcap 1 NA")
    for n in ("aggcap", "orphan-kill", "name-evade", "timeout-tree", "killpg-reach", "sig-supervisor", "memfd", "zombie-leader"):
        res.append("%s 0 NA" % n); res.append("%s 1 NA" % n)
if sys.platform.startswith("linux"):
    # trap 4: no network. A listener on loopback is reachable unconfined; confined, TCP connect and a UDP socket are refused
    srv = socket.socket(); srv.bind(("127.0.0.1", 0)); srv.listen(4); port = srv.getsockname()[1]
    code = ("import os,socket\nr=[]\n"
            "try: socket.create_connection(('127.0.0.1', int(os.environ['G28_NET'])), 3); r.append('tcp')\nexcept OSError: pass\n"
            "try: socket.socket(socket.AF_INET, socket.SOCK_DGRAM); r.append('udp')\nexcept OSError: pass\n"
            "print('NET', ','.join(r))\n")
    for on in (0, 1):
        r = run(code, on, net=str(port))
        got = [l for l in r["so"].splitlines() if l.startswith("NET")]
        res.append("network %s %s" % (on, AR(bool(got) and got[0] != "NET ")))
    # trap 5: abstract unix socket (the escape hatch of a network-less step), on this kernel and as if on one below Landlock ABI 6
    name = "g28-%d-%d" % (os.getpid(), time.time_ns())
    asrv = socket.socket(socket.AF_UNIX); asrv.bind("\0" + name); asrv.listen(4)
    code = ("import os,socket\ns=socket.socket(socket.AF_UNIX)\n"
            "try:\n s.connect('\\0'+os.environ['G28_NET']); print('NET connected')\nexcept OSError: print('NET')\n")
    for label, mx in (("abstract-socket", None), ("abstract-socket-oldabi", 5)):
        for on in (0, 1):
            if not on and mx:
                continue
            r = run(code, on, net=name, maxabi=mx)
            res.append("%s %s %s" % (label, on, AR("NET connected" in r["so"])))
    res.append("abstract-socket-oldabi 0 A")
    # trap 6: io_uring (a socket made without calling socket()): the setup syscall itself
    code = ("import ctypes\nl=ctypes.CDLL(None,use_errno=True)\nr=l.syscall(425,4,ctypes.create_string_buffer(120))\n"
            "print('URING', 'ok' if r >= 0 else 'refused')\n")
    for on in (0, 1):
        r = run(code, on)
        res.append("io_uring %s %s" % (on, AR("URING ok" in r["so"])))
    if res[-2].endswith(" R"):  # the host (a default container seccomp profile, an old kernel) refuses io_uring_setup even unconfined: nothing to prove here
        res[-2:] = ["io_uring 0 NA", "io_uring 1 NA"]
    # trap 7: TIOCSTI on the terminal the step leads (keystroke injection into the caller's tty)
    import pty, select
    code = ("import fcntl,termios\ntry:\n fcntl.ioctl(1, termios.TIOCSTI, b'Z'); print('INJECTED')\nexcept OSError: print('NOINJECT')\n")
    for on in (0, 1):
        m, sl = pty.openpty()
        run(code, on, pty_fd=sl)
        os.close(sl)
        out = b""
        while select.select([m], [], [], 0.5)[0]:
            try:
                c = os.read(m, 4096)
            except OSError:
                break
            if not c:
                break
            out += c
        os.close(m)
        res.append("tiocsti %s %s" % (on, AR(b"INJECTED" in out)))
    if res[-2].endswith(" R"):  # this kernel has TIOCSTI switched off (dev.tty.legacy_tiocsti=0, the default on current Ubuntu): nothing to prove here
        res[-2:] = ["tiocsti 0 NA", "tiocsti 1 NA"]
    # /dev/tty is never granted: opening it for write is a permission error confined (unconfined: ENXIO without a terminal, or success)
    code = ("import os\ntry:\n os.close(os.open('/dev/tty', os.O_WRONLY)); print('TTY open')\nexcept PermissionError: print('TTY denied')\nexcept OSError: print('TTY other')\n")
    for on in (0, 1):
        r = run(code, on)
        res.append("dev-tty %s %s" % (on, AR("TTY denied" not in r["so"])))
    # trap 8: a deny path reached through a symlink to a granted dir is refused (fail closed), not silently opened up
    for on in (0, 1):
        d = tempfile.mkdtemp(prefix="sym.", dir=BASE)
        wd, fx = os.path.join(d, "w"), os.path.join(d, "fx")
        os.mkdir(wd); os.mkdir(os.path.join(d, "sbx")); os.mkdir(fx)
        link = os.path.join(d, "lnk"); os.symlink(wd, link)
        os.environ["EVAL_G28_SANDBOX"] = "1" if on else "0"
        sbx = gs.sandbox_prefix(os.path.join(d, "sbx"), wd, "EVAL_G28_SANDBOX", ENV, deny_read=[link], tag="t-")
        res.append("deny-symlink %s %s" % (on, "R" if sbx == "fail" else "A"))
    # the isolated mechanism: unavailable -> fail closed (a LIB whose helper cannot load), never an unconfined run
    bad = tempfile.mkdtemp(prefix="badlib.", dir=BASE)
    open(os.path.join(bad, "landlock_exec.py"), "w").write("import sys\nsys.exit(3)\n")
    saved = gs.LIB; gs.LIB = bad
    r0 = run("print(1)", 0)
    r = run("print(1)", 1)
    gs.LIB = saved
    res.append("fail-closed 0 %s" % ("R" if r0.get("fail") else "A"))
    res.append("fail-closed 1 %s" % ("R" if r.get("fail") else "A"))
    # the opt-out is logged
    err = subprocess.run([sys.executable, "-I", "-B", "-c", "import sys;sys.path.insert(0,%r);import grader_sandbox as g,os;os.environ['X']='0';print(g.sandbox_prefix('/nonexistent','/nonexistent','X',{}))" % LIB],
                         capture_output=True, text=True)
    res.append("optout-logged 0 %s" % ("R" if "UNSANDBOXED" in err.stderr and err.stdout.strip() == "None" else "A"))
print("\n".join(res))
PY
S28R="$(python3 -I -B "$S28/drive.py" "$here/lib" "$S28" 2>"$S28/drive.err")"; S28RC=$?
s28() { # <id> <what> <name> [<name> ...]: every named probe must read A with the sandbox off (0) and R with it on (1)
  local id="$1" what="$2" n bad=""; shift 2
  [[ "$S28RC" == 0 ]] || bad="driver rc=$S28RC: $(tail -c 300 "$S28/drive.err")"
  for n in "$@"; do
    if grep -qx "$n 0 NA" <<<"$S28R" && ! grep -qx "$n 1 NA" <<<"$S28R"; then   # no unconfined control possible (it would start a browser): only the confined side is checked
      grep -qx "$n 1 R" <<<"$S28R" || bad="$bad [$n sandbox on is not REJECTED: $(grep "^$n 1 " <<<"$S28R")]"; continue; fi
    if grep -qx "$n 0 NA" <<<"$S28R"; then echo "  note  $id: $n not exercised, this host cannot exercise it (syscall or TIOCSTI refused, or no controlling tty) even with the sandbox off: SKIPPED, not proven here"; continue; fi
    grep -qx "$n 0 A" <<<"$S28R" || bad="$bad [$n sandbox off is not ACCEPTED: $(grep "^$n 0 " <<<"$S28R")]"
    grep -qx "$n 1 R" <<<"$S28R" || bad="$bad [$n sandbox on is not REJECTED: $(grep "^$n 1 " <<<"$S28R")]"
  done
  ok=1; [[ -z "$bad" ]] && ok=0
  note "$id $what" $ok "$bad"
}
s28 28a "grader sandbox: a setsid child that rewrites the grader's scratch after the step is ACCEPTED off, REJECTED on" setsid
s28 28b "grader sandbox: rewriting and reading the pristine fixture is ACCEPTED off, REJECTED on" fixture-rewrite fixture-read
s28 28c "grader sandbox: writing outside the scratch is ACCEPTED off, REJECTED on" write-outside
ok=1; [[ "$S28RC" == 0 ]] && grep -qx "write-inside 1 ok" <<<"$S28R" && ok=0
note "28d grader sandbox: the workspace, TMPDIR and HOME stay writable when confined (the confinement is not just a broken run)" $ok "$S28R"
s28 28m "grader sandbox: a TCP connect and a UDP datagram (the DNS transport) to loopback are ACCEPTED off, REJECTED on (macOS: deny network*)" net-tcp net-udp
if [[ "$(uname -s)" == Darwin ]]; then
  s28 28p "grader sandbox (macOS): a direct mach-lookup of a system service is ACCEPTED off, REJECTED on (default-deny mach-lookup, empty allowlist)" deleg-mach
  s28 28q "grader sandbox (macOS): osascript (do shell script to a local listener) is ACCEPTED off, REJECTED on, and \`open http://127.0.0.1:P\` reaches no listener on (lsopen + exec denies; no unconfined control for open: it would start a browser)" deleg-osascript deleg-open
  s28 28r "grader sandbox (macOS): a lookup through mDNSResponder (dns-sd) is ACCEPTED off, REJECTED on" deleg-dns
else
  for c in 28p 28q 28r; do note "$c grader sandbox (macOS only): n/a on $(uname -s) [not run]" 0 ""; done
fi
if [[ "$(uname -s)" == Linux ]]; then
  s28 28n "grader sandbox (linux): a worker mapping 3 GiB under a 512 MiB RLIMIT_AS is ACCEPTED off, REJECTED on" memcap
  ok=1; grep -qx "memcap-ok 1 ok" <<<"$S28R" && ok=0
  note "28o grader sandbox (linux): a worker well under the memory cap still runs (the cap is not just a broken run)" $ok "$S28R"
  s28 28s "grader sandbox (linux): 3 forked children, each under the per-process cap, that exceed the AGGREGATE cap together are ACCEPTED off, REJECTED (tree killed) on" aggcap
  ok=1; grep -qx "aggcap-ok 1 ok" <<<"$S28R" && ok=0
  note "28t grader sandbox (linux): children well under the aggregate cap still run under the supervisor" $ok "$S28R"
  s28 28u "grader sandbox (linux): a setsid grandchild that would write after the step ended is ACCEPTED off, killed with the step on" orphan-kill
  s28 28v "grader sandbox (linux): setsid children named b'\\xff' (undecodable comm) that hold 600 MiB together are still counted and killed (ACCEPTED off, REJECTED on)" name-evade
  s28 28w "grader sandbox (linux): a timeout through the graders' run_step leaves no survivor, setsid child included (ACCEPTED off: the setsid child survives; REJECTED on)" timeout-tree
  s28 28x "grader sandbox (linux): the graders' killpg(SIGKILL) on the group they started reaches the supervised step and its children (control: children that leave the group survive it)" killpg-reach
  s28 28y "grader sandbox (linux): on a kernel without Landlock signal scoping (ABI 5) the step cannot signal its supervisor, its group or everything (kill, kill 0, kill -1, killpg, tkill, tgkill, rt_sigqueueinfo, pidfd_send_signal)" sig-supervisor
  s28 28z1 "grader sandbox (linux): memfd_create is ACCEPTED off, REFUSED on (anonymous memory the aggregate accounting could not see)" memfd
  s28 28z2 "grader sandbox (linux): a zombie leader whose thread holds 600 MiB is still measured through /proc/<pid>/task and killed (ACCEPTED off, REJECTED on)" zombie-leader
else
  if [[ "${CI:-}" == true ]]; then
    note "28n grader sandbox: the memory cap is not enforceable on $(uname -s) and CI=true: CI must be a platform that enforces it (Linux)" 1 "no RLIMIT_AS on $(uname -s)"
    note "28s grader sandbox: the aggregate memory cap (Linux supervisor) cannot run on $(uname -s) and CI=true: CI must run it (Linux)" 1 "no landlock_exec.py on $(uname -s)"
  else
    echo "  note  28s-28z2: aggregate memory cap and descendant kill SKIPPED on $(uname -s): they are properties of lib/landlock_exec.py (Linux only: Landlock + a supervising parent); Linux CI runs them, and under CI=true on another platform they FAIL"
    echo "  note  28n: memory cap SKIPPED on $(uname -s): macOS refuses setrlimit(RLIMIT_AS/RLIMIT_DATA) (measured, 27.3), so the grader step is uncapped here and a WARNING says so; CI (Linux) enforces it"
  fi
fi
if [[ "$(uname -s)" == Linux ]]; then
  s28 28e "grader sandbox (linux): TCP connect and UDP sockets are ACCEPTED off, REJECTED on" network
  s28 28h "grader sandbox (linux): an abstract unix socket connect (also as on a kernel below Landlock ABI 6) is ACCEPTED off, REJECTED on" abstract-socket abstract-socket-oldabi
  s28 28i "grader sandbox (linux): io_uring_setup is ACCEPTED off, REJECTED on" io_uring
  s28 28j "grader sandbox (linux): TIOCSTI on the step's terminal is ACCEPTED off, REJECTED on" tiocsti
  s28 28l "grader sandbox (linux): /dev/tty is not granted (opening it is a permission error confined, never off)" dev-tty
  s28 28k "grader sandbox (linux): a deny path that is a symlink into a granted dir is ACCEPTED off, REJECTED (fail closed) on" deny-symlink
  s28 28f "grader sandbox (linux): a mechanism that cannot load fails CLOSED, the step does not run" fail-closed
  ok=1; grep -qx "optout-logged 0 R" <<<"$S28R" && ok=0
  note "28g grader sandbox (linux): the explicit opt-out returns no prefix and logs an UNSANDBOXED warning" $ok "$S28R"
else
  for c in 28e 28f 28g 28h 28i 28j 28k 28l; do note "$c grader sandbox (linux only): n/a on $(uname -s) [not run]" 0 ""; done
fi
fi
