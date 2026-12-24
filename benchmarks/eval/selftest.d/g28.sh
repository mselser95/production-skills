#!/usr/bin/env bash
: "${here?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g28.sh -- group g28 of ../selftest.sh, sourced by it in file order (never run alone).
if own g28; then
# ---- 28: the grader sandbox (lib/grader_sandbox.py), one case per trap: ACCEPTED with the sandbox off (the control: proves the trap is not vacuous),
# REJECTED with it on. macOS runs seatbelt, Linux runs Landlock+seccomp (lib/landlock_exec.py); the setsid-escape, fixture-rewrite and write-outside traps
# are the same on both. Both platforms: no network (28m), a per-process memory cap (28n, Linux only; macOS cannot enforce one), a process-count bound, a group kill on timeout and memfd refusal (28s-28y, Linux only), and AGGREGATE memory/tasks through a delegated cgroup v2 where the host has one (28za-28zc), else the logged fallback (28zd). macOS: no delegation to system services (28p-28r). Linux-only: fail-closed when the mechanism cannot load, a logged opt-out.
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
    # trap 3e: a hard bound on the NUMBER of processes (RLIMIT_NPROC, set in the helper: current tasks of this uid + EVAL_GRADER_MAX_PROCS). Bound 40 here; the step forks 200
    # children that live for 2.5 s. Unconfined all 200 forks succeed; confined fork() fails (EAGAIN) long before. NOTE it counts per UID, not per step (stated in the docstring).
    os.environ["EVAL_GRADER_MAX_PROCS"] = "40"
    code = ("import os,time\nok=0\nfor i in range(200):\n try:\n  p=os.fork()\n except OSError:\n  continue\n if p==0:\n  time.sleep(2.5); os._exit(0)\n ok+=1\nprint('FORKED', ok)\n")
    for on in (0, 1):
        r = run(code, on)
        res.append("procbound %s %s" % (on, AR("FORKED 200" in r["so"])))
    code = "import os\nfor i in range(5):\n os.waitpid(os.fork() or os._exit(0), 0)\nprint('LIVE ok')\n"   # liveness: a handful of children under the bound still runs
    res.append("procbound-ok 1 %s" % ("ok" if "LIVE ok" in run(code, 1)["so"] else "BROKEN"))
    del os.environ["EVAL_GRADER_MAX_PROCS"]
    # trap 3f (the graders' own timeout path, lib/grader_sandbox.py run_step / kill_step): a step that forks children is timed out after 1 s; 2.5 s later none of them may be
    # alive (a survivor writes a marker). The step stays in the process group the grader started (no setsid), so the group kill reaches it and its children. The control (0) uses
    # children that leave the group with setsid: they survive, which proves the marker mechanism. (A setsid escapee is NOT killed in the confined case either; Landlock only
    # confines it, trap 1.)
    for on in (0, 1):
        code = ("import os,time\nfor i in range(3):\n if os.fork()==0:\n  %s\n  time.sleep(2.5)\n  open(os.path.join(os.environ['G28_WD'],'t%%d.txt'%%i),'w').write('x')\n  os._exit(0)\ntime.sleep(60)\n"
                % ("os.setsid()" if not on else "pass"))
        pre, e, wd = prep(on)
        try:
            gs.run_step(pre + ["python3", "-I", "-B", "-c", code], 1.0, cwd=wd, env=e)
        except subprocess.TimeoutExpired:
            pass
        time.sleep(3.5)
        res.append("timeout-tree %s %s" % (on, AR(any(f.startswith("t") for f in os.listdir(wd)))))
    # trap 3g: the same for the plain os.killpg(SIGKILL) the graders' worker loops use on the group they started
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
    # trap 3h: anonymous memory with no file behind it (memfd_create), refused by a plain seccomp rule
    code = "import os\ntry: os.close(os.memfd_create('x')); print('MEMFD ok')\nexcept OSError: print('MEMFD refused')\n"
    for on in (0, 1):
        r = run(code, on)
        res.append("memfd %s %s" % (on, AR("MEMFD ok" in r["so"])))
    # trap 3i: setsid and setpgid are refused, so no descendant can leave the group the caller's killpg reaches. A forked child tries each.
    code = ("import os,sys\nr=[]\nfor f in (os.setsid, lambda: os.setpgid(0,0)):\n p=os.fork()\n if p==0:\n  try: f(); os._exit(0)\n  except OSError: os._exit(1)\n"
            " if os.waitpid(p,0)[1]==0: r.append('x')\nprint('SESS', len(r))\n")
    for on in (0, 1):
        r = run(code, on)
        res.append("setsid-deny %s %s" % (on, AR("SESS 0" not in r["so"] and "SESS" in r["so"])))
    # trap 3j: on a kernel without Landlock signal scoping (ABI 5, as ubuntu-24.04's 6.8) the step must not signal its caller, the caller's group, or everything.
    # Every vector sends SIGCONT (harmless) at the driver (the caller here); the count that WENT THROUGH is printed. Unconfined they all do.
    code = ("import os,ctypes,signal\nl=ctypes.CDLL(None,use_errno=True)\nm=os.uname().machine\nT={'x86_64':(200,234,129),'aarch64':(130,131,138)}[m]\nP=os.getppid();ok=[]\n"
            "def t(n,f):\n try:\n  f(); ok.append(n)\n except OSError: pass\n"
            "t('kill',lambda: os.kill(P,18)); t('kill-1',lambda: os.kill(-1,18)); t('killpg',lambda: os.killpg(os.getpgid(P),18))\n"
            "def sc(*a):\n r=l.syscall(*a)\n if r<0: raise OSError(ctypes.get_errno(),'x')\n"
            "t('tkill',lambda: sc(T[0],P,18)); t('tgkill',lambda: sc(T[1],P,P,18))\n"
            "t('rtsigq',lambda: sc(T[2],P,18,ctypes.create_string_buffer(b'\\0'*8+(-1).to_bytes(4,'little',signed=True)+b'\\0'*116)))\n"
            "t('pidfd',lambda: signal.pidfd_send_signal(os.pidfd_open(P),18))\nprint('SIG',len(ok),','.join(ok))\n")
    for on in (0, 1):
        r = run(code, on, maxabi=5 if on else None)
        m = [l for l in r["so"].splitlines() if l.startswith("SIG ")]
        res.append("sig-grader %s %s" % (on, AR(bool(m) and not m[0].startswith("SIG 0"))))
else:
    res.append("memcap 0 NA"); res.append("memcap 1 NA")
    for n in ("procbound", "timeout-tree", "killpg-reach", "memfd", "setsid-deny", "sig-grader"):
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
    # trap 5b: a PATHNAME unix socket outside every granted tree (the systemd user manager's, dbus's, docker's: a service that starts a process outside the step's cgroup).
    # Landlock before ABI 9 does not restrict it, so seccomp's refusal of socket(AF_UNIX) is what must reject it. socketpair (anonymous, names nothing) stays available.
    psd = tempfile.mkdtemp(prefix="ps.", dir=BASE)
    psock = os.path.join(psd, "s")
    psrv = socket.socket(socket.AF_UNIX); psrv.bind(psock); psrv.listen(4)
    code = ("import os,socket\ntry:\n s=socket.socket(socket.AF_UNIX); s.connect(os.environ['G28_NET']); print('NET connected')\nexcept OSError: print('NET')\n")
    for on in (0, 1):
        r = run(code, on, net=psock)
        res.append("pathname-socket %s %s" % (on, AR("NET connected" in r["so"])))
    code = "import socket\na,b=socket.socketpair(); a.send(b'x'); print('PAIR', b.recv(1).decode())\n"
    res.append("socketpair 1 %s" % ("ok" if "PAIR x" in run(code, 1).get("so", "") else "BROKEN"))
    # a DGRAM socketpair end is unconnected: it could sendto()/connect() a pathname listener outside the trees. Unconfined it works (A), confined it is refused (R), also with CLOEXEC|NONBLOCK or'ed in.
    code = ("import socket\nr=[]\nfor t in (socket.SOCK_DGRAM, socket.SOCK_DGRAM | socket.SOCK_CLOEXEC | socket.SOCK_NONBLOCK):\n try: socket.socketpair(socket.AF_UNIX, t); r.append('d')\n except OSError: pass\n"
            "try: socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET | socket.SOCK_NONBLOCK); r.append('sq')\nexcept OSError: pass\nprint('DG', ','.join(r))\n")
    for on in (0, 1):
        o_ = run(code, on).get("so", "")
        res.append("socketpair-dgram %s %s" % (on, AR("DG d,d" in o_)))
        if on:
            res.append("socketpair-seqpacket 1 %s" % ("ok" if o_.strip() == "DG sq" else "BROKEN %r" % o_))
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
    # trap 9: AGGREGATE memory and task count through a delegated cgroup v2 (lib/grader_sandbox.py cgroup_parent, landlock_exec.py --cgroup-parent). cg-mode says which
    # world this host is: "delegated" (the cases below run, A off / R on) or "none <reason>" (the shell part SKIPS with the reason, and FAILS under CI=true: CI must run it).
    par = gs.cgroup_parent()
    res.append("cg-mode %s" % ("delegated" if par else "none " + str(gs._cg.get("why"))))
    # placement rules on a FAKE cgroup tree (plain files), so they run on every Linux host: the step's parent is under the grader's OWN cgroup, never above it
    def fake(tag, own_writable=True, other_procs=False):
        rt = tempfile.mkdtemp(prefix="fcg.", dir=BASE)
        def mk(path, ctl="memory pids", extra=None):
            os.makedirs(path, exist_ok=True)
            for n_, v in (("cgroup.controllers", ctl), ("cgroup.subtree_control", ""), ("cgroup.procs", ""), ("memory.max", "max")):
                open(os.path.join(path, n_), "w").write(v)
            for n_, v in (extra or {}).items():
                open(os.path.join(path, n_), "w").write(v)
        mk(rt); mk(rt + "/a", extra={"memory.max": "104857600", "pids.max": "50"}); mk(rt + "/a/own", extra={"cgroup.procs": "999999\n" if other_procs else ""})
        if not own_writable:
            os.chmod(rt + "/a/own", 0o555)
        return rt
    try:
        rt = fake("ok")
        pr, why = gs._cg_find(rt, own="/a/own")
        parent_ok = pr == rt + "/a/own/eval-grader-%d" % os.getpid() and not [e for e in os.listdir(rt + "/a") if e.startswith("eval-grader")] and not [e for e in os.listdir(rt) if e.startswith("eval-grader")]
        in_leaf = open(rt + "/a/own/eval-grader-leaf-%d/cgroup.procs" % os.getpid()).read().strip() == str(os.getpid())
        subtree = open(rt + "/a/own/cgroup.subtree_control").read().split() == ["+memory", "+pids"] and open(pr + "/cgroup.subtree_control").read().split() == ["+memory", "+pids"]
        res.append("cg-place-own 1 %s" % ("ok" if parent_ok and in_leaf and subtree else "BROKEN %r %r parent_ok=%s in_leaf=%s subtree=%s" % (pr, why, parent_ok, in_leaf, subtree)))
        rt = fake("ro", own_writable=False)   # own is read-only, its parent writable: the ancestor is NOT used
        pr2, why2 = gs._cg_find(rt, own="/a/own") if os.geteuid() != 0 else (None, "root: chmod is not a barrier")
        os.chmod(rt + "/a/own", 0o755)   # so the temp tree can be removed
        res.append("cg-place-ancestor 1 %s" % ("ok" if pr2 is None and not [e for e in os.listdir(rt + "/a") if e.startswith("eval-grader")] else "BROKEN %r" % (pr2,)))
        rt = fake("shared", other_procs=True)   # another process lives in own: no leaf trick, fallback
        pr3, why3 = gs._cg_find(rt, own="/a/own")
        res.append("cg-place-shared 1 %s" % ("ok" if pr3 is None and "other process" in str(why3) and not [e for e in os.listdir(rt + "/a/own") if e.startswith("eval-grader")] else "BROKEN %r %r" % (pr3, why3)))
    except Exception as e_:
        res.append("cg-place-own 1 BROKEN exception %r" % (e_,))
    if par:
        # four children of 200 MiB each, touched, all alive together = 800 MiB, each far under the per-process RLIMIT_AS (1 GiB) but over the step's 384 MiB memory.max.
        # Off: all four finish (DONE 4). On: the kernel OOM-kills the whole step cgroup (memory.oom.group), the marker never prints.
        os.environ["EVAL_GRADER_MAX_AS_MB"] = "1024"; os.environ["EVAL_GRADER_CG_MEM_MB"] = "384"
        code4 = ("import os,time\nD=os.environ['G28_WD']\nkids=[]\nfor i in range(4):\n p=os.fork()\n if p==0:\n  x=bytearray(200<<20)\n  for j in range(0,len(x),4096): x[j]=1\n"
                "  open(os.path.join(D,'r%d'%i),'w').close()\n  t=time.time()\n  while len([f for f in os.listdir(D) if f[0]=='r'])<4 and time.time()-t<20: time.sleep(0.05)\n"
                "  open(os.path.join(D,'d%d'%i),'w').close()\n  os._exit(0)\n kids.append(p)\nfor p in kids: os.waitpid(p,0)\nprint('DONE', len([f for f in os.listdir(D) if f[0]=='d']))\n")
        for on in (0, 1):
            r = run(code4, on)
            res.append("agg-mem %s %s" % (on, AR("DONE 4" in r.get("so", ""))))
        code = "x=bytearray(64<<20)\nfor j in range(0,len(x),4096): x[j]=1\nprint('DONE 1')\n"   # liveness: one worker well under the cap still runs
        res.append("agg-mem-ok 1 %s" % ("ok" if "DONE 1" in run(code, 1).get("so", "") else "BROKEN"))
        # the grader's cgroup ancestors bound the step: a finite memory.max on the PARENT (here 384 MiB; the step's own is 4 GiB) still kills the same 800 MiB. Off: DONE 4.
        os.environ["EVAL_GRADER_CG_MEM_MB"] = "4096"
        _cgw = lambda v: open(os.path.join(par, "memory.max"), "w").write(v)
        _cgw(str(384 << 20))
        try:
            for on in (0, 1):
                r = run(code4, on)
                res.append("agg-mem-parent %s %s" % (on, AR("DONE 4" in r.get("so", ""))))
        finally:
            _cgw("max")
        del os.environ["EVAL_GRADER_MAX_AS_MB"], os.environ["EVAL_GRADER_CG_MEM_MB"]
        os.environ["EVAL_GRADER_CG_PIDS"] = "20"   # pids.max 20: forking 100 sleepers fails confined (RLIMIT_NPROC is far above, so this is the cgroup)
        code = ("import os,time\nok=0\nfor i in range(100):\n try:\n  p=os.fork()\n except OSError:\n  continue\n if p==0:\n  time.sleep(1.5); os._exit(0)\n ok+=1\nprint('FORKED', ok)\n")
        for on in (0, 1):
            r = run(code, on)
            res.append("agg-pids %s %s" % (on, AR("FORKED 100" in r.get("so", ""))))
        del os.environ["EVAL_GRADER_CG_PIDS"]
        # cleanup: a step's cgroup exists while it runs, and kill_step leaves neither it nor a process behind
        pre, e, wd = prep(1)
        pp = subprocess.Popen(pre + ["python3", "-I", "-B", "-c", "import os,time\nfor i in range(3):\n if os.fork()==0:\n  time.sleep(60)\ntime.sleep(60)\n"], cwd=wd, env=e, start_new_session=True,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(1.0)
        cgd = os.path.join(par, "s%d" % pp.pid)
        npr = len(open(os.path.join(cgd, "cgroup.procs")).read().split()) if os.path.isdir(cgd) else -1
        gs.kill_step(pp, grace=0.2)
        res.append("cg-cleanup 1 %s" % ("ok" if npr == 4 and not os.path.exists(cgd) else "BROKEN npr=%d gone=%s" % (npr, not os.path.exists(cgd))))
    # the fallback: no cgroup v2 at the (test) root -> the step's limits are the existing ones, no --cgroup-parent, and exactly ONE line says aggregate memory is not enforced
    nocg = tempfile.mkdtemp(prefix="nocg.", dir=BASE)
    for n_ in ("w", "s1", "s2"):
        os.mkdir(os.path.join(nocg, n_))
    fb = ("import sys,os;sys.path.insert(0,%r);import grader_sandbox as g;PE={'PATH': os.environ.get('PATH', '')};a=g.sandbox_prefix(%r,%r,'EVAL_G28_NOCG',PE);b=g.sandbox_prefix(%r,%r,'EVAL_G28_NOCG',PE)\n"
          "print(a if a=='fail' else ' '.join(a[0]))\nprint(b if b=='fail' else ' '.join(b[0]))\n" % (LIB, nocg + "/s1", nocg + "/w", nocg + "/s2", nocg + "/w"))
    fe = {k: v for k, v in os.environ.items() if k != "EVAL_GRADER_CGROUP"}; fe["EVAL_GRADER_CGROUP_ROOT"] = nocg
    fr = subprocess.run([sys.executable, "-I", "-B", "-c", fb], capture_output=True, text=True, env=fe)
    lines = [l for l in fr.stdout.splitlines() if l]
    okfb = (fr.returncode == 0 and len(lines) == 2 and all("--max-as" in l and "--max-nproc" in l and "--cgroup-parent" not in l and l != "fail" for l in lines)
            and fr.stderr.count("aggregate memory is NOT enforced") == 1)
    res.append("cg-fallback 1 %s" % ("ok" if okfb else "BROKEN rc=%s lines=%d logged=%d" % (fr.returncode, len(lines), fr.stderr.count("aggregate memory is NOT enforced"))))
print("\n".join(res))
PY
S28DRV=(python3 -I -B "$S28/drive.py" "$here/lib" "$S28")
# No sudo harness that makes a delegated cgroup on a CI runner: it was never proven on the GitHub runner, and a harness that fails there would turn master red on a path nobody ran.
# Where no delegation exists (the GitHub runner included) 28za-28zc SKIP with the reason, and that is a KNOWN GAP (README, "Grader sandbox scope"); 28zd and 28ze run everywhere.
S28R="$("${S28DRV[@]}" 2>"$S28/drive.err")"; S28RC=$?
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
  s28 28s "grader sandbox (linux): forking 200 children under a process-count bound of 40 is ACCEPTED off, REJECTED (fork fails) on (RLIMIT_NPROC, per uid)" procbound
  ok=1; grep -qx "procbound-ok 1 ok" <<<"$S28R" && ok=0
  note "28t grader sandbox (linux): a handful of children under the process-count bound still runs" $ok "$S28R"
  s28 28u "grader sandbox (linux): a timeout through the graders' run_step leaves no survivor in the step's group (control: children that leave the group survive)" timeout-tree
  s28 28v "grader sandbox (linux): the graders' killpg(SIGKILL) on the group they started reaches the step and its children (control: children that leave the group survive)" killpg-reach
  s28 28w "grader sandbox (linux): memfd_create is ACCEPTED off, REFUSED on" memfd
  s28 28x "grader sandbox (linux): setsid and setpgid in a forked child are ACCEPTED off, REFUSED on (no descendant leaves the group killpg reaches)" setsid-deny
  s28 28y "grader sandbox (linux): on a kernel without Landlock signal scoping (as ABI 5) the step cannot signal its caller, the caller's group or -1 (kill, killpg, tkill, tgkill, rt_sigqueueinfo, pidfd_send_signal)" sig-grader
  # aggregate memory / tasks: the delegated-cgroup path (A off, R on), or the fallback every host takes without one. CI=true: the delegated path must RUN (a skip is a FAIL).
  if grep -qx "cg-mode delegated" <<<"$S28R"; then
    s28 28za "grader sandbox (linux, delegated cgroup v2): four 200 MiB children, each under RLIMIT_AS but 800 MiB together over the step's memory.max, finish ACCEPTED off, are OOM-killed as one REJECTED on; forking 100 children under pids.max 20 is ACCEPTED off, REJECTED on" agg-mem agg-pids
    ok=1; grep -qx "agg-mem-ok 1 ok" <<<"$S28R" && ok=0
    note "28zb grader sandbox (linux, delegated cgroup v2): a worker well under memory.max still runs (the cap is not just a broken run)" $ok "$S28R"
    ok=1; grep -qx "cg-cleanup 1 ok" <<<"$S28R" && ok=0
    note "28zc grader sandbox (linux, delegated cgroup v2): the step's cgroup holds the step and its children while it runs, and kill_step leaves no cgroup and no process behind" $ok "$S28R"
    ok=1; grep -qx "agg-mem-parent 0 A" <<<"$S28R" && grep -qx "agg-mem-parent 1 R" <<<"$S28R" && ok=0
    note "28zf grader sandbox (linux, delegated cgroup v2): a finite memory.max on the step's PARENT cgroup bounds a step whose own memory.max is far larger (4 GiB): ACCEPTED off, REJECTED on" $ok "$S28R"
  else
    echo "  note  28za-28zc,28zf: delegated-cgroup cases SKIPPED, $(grep '^cg-mode ' <<<"$S28R" | sed 's/^cg-mode none //'): the fallback (28zd) and the placement rules (28ze) ran instead; KNOWN GAP: no delegated cgroup on the CI runner, so CI does not run them (README)"
  fi
  ok=1; grep -qx "cg-place-own 1 ok" <<<"$S28R" && grep -qx "cg-place-ancestor 1 ok" <<<"$S28R" && grep -qx "cg-place-shared 1 ok" <<<"$S28R" && ok=0
  note "28ze grader sandbox (linux): the step's cgroup parent is made UNDER the grader's own cgroup (the grader moves into a leaf), never in a writable ancestor that may carry memory.max/pids.max/cpu.max, and not in a cgroup shared with other processes (fake cgroup tree)" $ok "$S28R"
  ok=1; grep -qx "cg-fallback 1 ok" <<<"$S28R" && ok=0
  note "28zd grader sandbox (linux): with no cgroup v2 the existing RLIMIT_AS/RLIMIT_NPROC args are kept, no --cgroup-parent is added, and exactly ONE line says aggregate memory is not enforced" $ok "$S28R"
else
  if [[ "${CI:-}" == true ]]; then
    note "28n grader sandbox: the memory cap is not enforceable on $(uname -s) and CI=true: CI must be a platform that enforces it (Linux)" 1 "no RLIMIT_AS on $(uname -s)"
    note "28s grader sandbox: the process-count bound (Linux RLIMIT_NPROC in landlock_exec.py) cannot run on $(uname -s) and CI=true: CI must run it (Linux)" 1 "no landlock_exec.py on $(uname -s)"
  else
    echo "  note  28s-28y: the process-count bound, the group kill and the memfd refusal are properties of lib/landlock_exec.py (Linux only); Linux CI runs them, and under CI=true on another platform they FAIL"
    echo "  note  28n: memory cap SKIPPED on $(uname -s): macOS refuses setrlimit(RLIMIT_AS/RLIMIT_DATA) (measured, 27.3), so the grader step is uncapped here and a WARNING says so; CI (Linux) enforces it"
  fi
fi
if [[ "$(uname -s)" == Linux ]]; then
  s28 28e "grader sandbox (linux): TCP connect and UDP sockets are ACCEPTED off, REJECTED on" network
  s28 28h "grader sandbox (linux): an abstract unix socket connect (also as on a kernel below Landlock ABI 6) is ACCEPTED off, REJECTED on" abstract-socket abstract-socket-oldabi
  s28 28ha "grader sandbox (linux): a connect to a PATHNAME unix socket outside the granted trees (e.g. the systemd user manager's, to start a process outside the cgroup) is ACCEPTED off, REJECTED on" pathname-socket
  ok=1; grep -qx "socketpair 1 ok" <<<"$S28R" && ok=0
  note "28hb grader sandbox (linux): socketpair() still works confined (the AF_UNIX refusal is socket() only, not a broken run)" $ok "$S28R"
  s28 28hc "grader sandbox (linux): socketpair(AF_UNIX, SOCK_DGRAM) (an unconnected end that could sendto a pathname/abstract listener) is ACCEPTED off, REFUSED on, with or without CLOEXEC|NONBLOCK" socketpair-dgram
  ok=1; grep -qx "socketpair-seqpacket 1 ok" <<<"$S28R" && ok=0
  note "28hd grader sandbox (linux): socketpair SOCK_SEQPACKET|NONBLOCK still works confined (type is masked with 0xf)" $ok "$S28R"
  s28 28i "grader sandbox (linux): io_uring_setup is ACCEPTED off, REJECTED on" io_uring
  s28 28j "grader sandbox (linux): TIOCSTI on the step's terminal is ACCEPTED off, REJECTED on" tiocsti
  s28 28l "grader sandbox (linux): /dev/tty is not granted (opening it is a permission error confined, never off)" dev-tty
  s28 28k "grader sandbox (linux): a deny path that is a symlink into a granted dir is ACCEPTED off, REJECTED (fail closed) on" deny-symlink
  s28 28f "grader sandbox (linux): a mechanism that cannot load fails CLOSED, the step does not run" fail-closed
  ok=1; grep -qx "optout-logged 0 R" <<<"$S28R" && ok=0
  note "28g grader sandbox (linux): the explicit opt-out returns no prefix and logs an UNSANDBOXED warning" $ok "$S28R"
else
  for c in 28e 28f 28g 28h 28ha 28hb 28hc 28hd 28i 28j 28k 28l; do note "$c grader sandbox (linux only): n/a on $(uname -s) [not run]" 0 ""; done
fi
fi
