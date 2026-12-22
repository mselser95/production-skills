#!/usr/bin/env python3
"""landlock_exec.py [--max-as BYTES] [--max-total BYTES] [--rw P]... [--ro P]... [--deny P]... -- CMD [ARG]...

The Linux counterpart of lib/seatbelt.py: confine THIS process (then exec CMD, which inherits it) with two unprivileged
kernel mechanisms, no root, no user namespace (a default container seccomp profile refuses those; Landlock it allows):

  1. Landlock (kernel >= 6.2, ABI >= 3): every filesystem access is denied except what is granted here. READ+EXEC on the
     system roots (SYSTEM_RO) and on each --ro P; everything on each --rw P (the workspace, home, gocache, tmp); write on
     /dev/null. Nothing else is granted, so user data, the repo, the task dir, the pristine fixture, /tmp, /var/tmp and
     /run (docker.sock) are neither readable nor writable, and a setsid child that outlives the step is just as confined.
     Where the kernel has them (ABI >= 4 / 6): TCP connect+bind denied, abstract unix sockets and signals outside the
     sandbox scoped out.
  2. seccomp: socket() of any family but AF_UNIX is refused, so UDP, raw and netlink sockets are gone on any kernel; AF_UNIX is
     refused too below Landlock ABI 6 (abstract unix sockets are not scoped there). io_uring and ioctl TIOCSTI/TIOCLINUX are refused.
     Together: no network. A pathname unix socket can only be reached where Landlock grants its directory. The step gets a
     session of its own (no controlling terminal) and /dev/null as stdin when stdin was a terminal.
  3. memory, TWO limits, both applied when given (a worker may be many processes):
     --max-as BYTES: RLIMIT_AS (soft = hard) before exec: PER PROCESS (and so per forked child, each child gets its own BYTES). One process
     cannot map more address space than that. It does NOT bound the sum over forked children.
     --max-total BYTES: AGGREGATE over the step and every descendant, setsid ones and reparented orphans included. No cgroup is used (a cgroup v2
     `memory.max` / `pids.max` needs a delegated hierarchy: systemd-run --user --scope or a root-created subtree, neither is available to a plain
     unprivileged step on a GitHub ubuntu runner, which was NOT measured here); instead this helper stays as the step's parent and SUPERVISOR:
     PR_SET_CHILD_SUBREAPER (every orphan reparents to it), polls the descendants every 50 ms, sums their proportional set size (smaps_rollup Pss,
     else RSS), and SIGKILLs the whole tree when the sum exceeds BYTES (exit 137, message on stderr; the grader sees a failed run and REJECTS).
     It is a POLL, not a kernel limit: between two polls the tree can overshoot (bounded by per-process --max-as times the processes forked
     in 50 ms); swap is not counted; RLIMIT_NPROC is NOT used (it is per uid, not per step). When the step ends, every remaining
     descendant is killed too (the supervisor walks /proc, so a setsid child cannot outlive it; /proc/<pid>/stat is parsed as BYTES from the last ')', so a hostile comm name cannot hide a process, and a live process that cannot be parsed kills the tree, never skipped). If the supervisor itself is SIGKILLed only the
     direct child dies (PDEATHSIG). Without --max-total the helper execs the step in place, as before.
  4. no_new_privs, so neither can be shed by exec'ing a setuid binary.

Fail closed: exit 2 with a message on stderr when Landlock is missing / too old, a path cannot be opened, a --deny P lies
inside (or is) a granted tree (Landlock cannot carve a hole out of a grant), or the architecture has no seccomp table here.
The caller (lib/grader_sandbox.py) turns any non-zero probe into "fail" and does NOT run the step.
"""
import ctypes
import os
import struct
import sys

SYSTEM_RO = ["/usr", "/lib", "/lib32", "/lib64", "/bin", "/sbin", "/etc", "/opt", "/dev",
             "/proc/cpuinfo", "/proc/meminfo", "/proc/stat", "/proc/version", "/proc/filesystems", "/proc/sys",
             "/sys/devices/system/cpu", "/sys/kernel/mm"]
WRITE_FILES = ["/dev/null"]  # never /dev/tty: with the ioctl right it would be a way to inject keystrokes (TIOCSTI) into the caller's terminal

EXEC, WRITE_FILE, READ_FILE, READ_DIR = 1 << 0, 1 << 1, 1 << 2, 1 << 3
FILE_OK = EXEC | WRITE_FILE | READ_FILE | (1 << 14) | (1 << 15)  # rights a rule on a non-directory may carry
ABI_MASK = {1: (1 << 13) - 1, 2: (1 << 14) - 1, 3: (1 << 15) - 1, 4: (1 << 15) - 1, 5: (1 << 16) - 1}


def die(msg):
    sys.stderr.write("landlock_exec: %s\n" % msg)
    sys.exit(2)


libc = ctypes.CDLL(None, use_errno=True)


def sc(nr, *a):
    r = libc.syscall(nr, *a)
    if r < 0:
        e = ctypes.get_errno()
        return -e
    return r


def seccomp_filter(allow_unix, sup=None):
    """socket(): AF_UNIX only, and only when the kernel scopes abstract unix sockets (ABI >= 6; below it every connect to an abstract name,
    ours or anyone's, would be open); io_uring (a way round any filter on socket) and ioctl TIOCSTI / TIOCLINUX (keystroke injection) refused;
    a foreign or x32 syscall ABI killed (a socketcall or a 0x40000000|nr call would slip past the number test)."""
    m = os.uname().machine
    if m == "x86_64":
        arch, sock, ioctl, x32 = 0xC000003E, 41, 16, True
        nr = dict(memfd_create=319, shmget=29, ptrace=101, kill=62, tkill=200, tgkill=234, rt_sigqueueinfo=129, rt_tgsigqueueinfo=297)
    elif m in ("aarch64", "arm64"):
        arch, sock, ioctl, x32 = 0xC00000B7, 198, 29, False
        nr = dict(memfd_create=279, shmget=194, ptrace=117, kill=129, tkill=130, tgkill=131, rt_sigqueueinfo=138, rt_tgsigqueueinfo=240)
    else:
        die("no seccomp table for architecture %s" % m)
    ALLOW, DENY, KILL = 0x7FFF0000, 0x00050000 | 1, 0x80000000  # RET_ALLOW, RET_ERRNO|EPERM, RET_KILL_PROCESS
    ops = [("ld", 4), ("jeq", arch, "L1", "KILL"), ("L1",), ("ld", 0)]
    if x32:
        ops += [("jge", 0x40000000, "KILL", "L2"), ("L2",)]
    if sup:
        # SUPERVISED (--max-total): the step must not be able to stop its supervisor (that would lift the aggregate cap) nor hide memory from it.
        # Landlock scopes signals only from ABI 6, so this is done here for every ABI. memfd_create / memfd_secret (anonymous memory that Pss of a
        # process that merely holds the fd does not show), SysV shmget, ptrace and pidfd_send_signal are refused outright; kill / tkill / tgkill /
        # rt_sigqueueinfo / rt_tgsigqueueinfo are refused when their pid argument is the supervisor, the supervisor's process group (-pgid, and 0 and
        # -1, which reach it), and a step may still signal anything else, its own children and their groups included.
        spid, spgid = sup
        for nm in ("memfd_create", "shmget", "ptrace"):
            ops += [("jeq", nr[nm], "DENY", "U%s" % nm), ("U%s" % nm,)]
        for n2 in (447, 424):   # memfd_secret, pidfd_send_signal: the same number on both architectures
            ops += [("jeq", n2, "DENY", "U%d" % n2), ("U%d" % n2,)]
        for nm in ("kill", "tkill", "tgkill", "rt_sigqueueinfo", "rt_tgsigqueueinfo"):
            tg = [spid, 0, 0xFFFFFFFF, (-spgid) & 0xFFFFFFFF] if nm == "kill" else [spid]
            ops += [("jeq", nr[nm], "K%s" % nm, "S%s" % nm), ("K%s" % nm,), ("ld", 16)]
            for i, v in enumerate(tg):
                ops += [("jeq", v, "DENY", "T%s%d" % (nm, i)), ("T%s%d" % (nm, i),)]
            ops += [("jmp", "ALLOW"), ("S%s" % nm,)]
    ops += [("jeq", sock, "SOCK", "N1"), ("N1",)]
    for nr in (425, 426, 427):  # io_uring_setup, io_uring_enter, io_uring_register (same numbers on both archs)
        lab = "N%d" % nr
        ops += [("jeq", nr, "DENY", lab), (lab,)]
    ops += [("jeq", ioctl, "IOCTL", "ALLOW"),
            ("SOCK",), ("ld", 16)]
    ops += [("jeq", 1, "ALLOW", "DENY")] if allow_unix else [("jmp", "DENY")]
    ops += [("IOCTL",), ("ld", 24), ("jeq", 0x5412, "DENY", "I2"), ("I2",), ("jeq", 0x541C, "DENY", "ALLOW"),
            ("ALLOW",), ("ret", ALLOW), ("DENY",), ("ret", DENY), ("KILL",), ("ret", KILL)]
    pos, n = {}, 0
    for o in ops:  # pass 1: label -> instruction index
        if len(o) == 1:
            pos[o[0]] = n
        else:
            n += 1
    ins, n = [], 0
    for o in ops:
        if len(o) == 1:
            continue
        n += 1
        if o[0] == "ld":
            ins.append((0x20, 0, 0, o[1]))
        elif o[0] == "ret":
            ins.append((0x06, 0, 0, o[1]))
        elif o[0] == "jmp":
            ins.append((0x05, 0, 0, pos[o[1]] - n))
        else:
            ins.append((0x15 if o[0] == "jeq" else 0x35, pos[o[2]] - n, pos[o[3]] - n, o[1]))
    for code, jt, jf, k in ins:
        if not (0 <= jt < 256 and 0 <= jf < 256):
            die("seccomp jump out of range")
    buf = b"".join(struct.pack("HBBI", *i) for i in ins)
    arr = ctypes.create_string_buffer(buf, len(buf))

    class Fprog(ctypes.Structure):
        _fields_ = [("len", ctypes.c_ushort), ("filter", ctypes.c_void_p)]
    prog = Fprog(len(ins), ctypes.cast(arr, ctypes.c_void_p))
    if libc.prctl(22, 2, ctypes.byref(prog), 0, 0) != 0:
        die("seccomp filter refused: errno %d" % ctypes.get_errno())


class ProcParseError(Exception):
    """a LIVE process whose /proc entry cannot be parsed: never skipped (a skipped process is never counted and never killed): the supervisor kills the tree and fails"""


def _ppids():
    """{pid: ppid} for every process, plus the pids whose stat is unparseable. /proc/<pid>/stat is read as BYTES and parsed from the LAST b")"": the comm
    field is arbitrary bytes (prctl(PR_SET_NAME, b'\\xff'), parentheses, spaces) and a text decode would raise on it. Only OSError (the process is gone) skips."""
    m, bad = {}, []
    for e in os.listdir("/proc"):
        if not e.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % e, "rb") as f:
                raw = f.read()
        except OSError:
            continue
        try:
            m[int(e)] = int(raw.rsplit(b")", 1)[1].split()[1])
        except (ValueError, IndexError):
            bad.append(int(e))
    return m, bad


def _descendants():
    m, bad = _ppids()
    out, todo = [], [os.getpid()]
    while todo:
        t = todo.pop()
        for p, pp in m.items():
            if pp == t and p not in out:
                out.append(p)
                todo.append(p)
    if bad:  # fail closed: an unparseable live entry is treated as a descendant (killed), and the caller is told
        raise ProcParseError("cannot parse /proc/%s/stat" % bad[0], out + bad)
    return out


def _pss(pid):
    """proportional set size of PID in bytes. A process that has gone away (OSError, and it no longer exists) is 0. A LIVE process that cannot be
    measured is NEVER 0: ProcParseError, and the supervisor kills the tree. A zombie leader whose threads live on is read through
    /proc/<pid>/task/<tid>/ (the threads share its memory)."""
    def one(base):
        try:
            with open(base + "/smaps_rollup", "rb") as f:
                for l in f:
                    if l.startswith(b"Pss:"):
                        return int(l.split()[1]) << 10
        except OSError:
            pass
        except (ValueError, IndexError):
            raise ProcParseError("cannot parse %s/smaps_rollup" % base, [pid])
        try:
            with open(base + "/statm", "rb") as f:
                return int(f.read().split()[1]) * os.sysconf("SC_PAGE_SIZE")
        except OSError:
            return None
        except (ValueError, IndexError):
            raise ProcParseError("cannot parse %s/statm" % base, [pid])
    base = "/proc/%d" % pid
    v = one(base)
    if v is not None:
        return v
    try:
        tids = os.listdir(base + "/task")
    except OSError:
        return 0   # the process is gone
    for t in tids:
        v = one("%s/task/%s" % (base, t))
        if v is not None:
            return v
    try:
        with open(base + "/stat", "rb") as f:
            state = f.read().rsplit(b")", 1)[1].split()[0]
    except OSError:
        return 0   # gone while we looked
    except IndexError:
        raise ProcParseError("cannot parse %s/stat" % base, [pid])
    if state == b"Z" and len(tids) <= 1:
        return 0   # a zombie with no thread left holds no memory
    raise ProcParseError("live process %d cannot be measured" % pid, [pid])


def _kill_all():
    import signal
    for _ in range(200):
        try:
            ds = _descendants()
        except ProcParseError as x:
            ds = x.args[1]
        if not ds:
            return
        for p in ds:
            try:
                os.kill(p, signal.SIGKILL)
            except OSError:
                pass
        try:
            while os.waitpid(-1, os.WNOHANG)[0]:
                pass
        except ChildProcessError:
            pass
        import time
        time.sleep(0.01)


def supervise_fork(total):
    """Fork; the child returns to confine itself and exec the step. The parent (never Landlocked: our own code) is the subreaper and
    the aggregate watchdog described in the docstring, and exits with the step's status."""
    import signal
    import time
    libc.prctl(36, 1, 0, 0, 0)  # PR_SET_CHILD_SUBREAPER
    child = os.fork()
    if child == 0:
        libc.prctl(1, 9, 0, 0, 0)  # PR_SET_PDEATHSIG SIGKILL: the direct child never outlives a killed supervisor
        return

    def on_sig(n, f):
        _kill_all()
        os._exit(128 + n)
    for n in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(n, on_sig)
    status = None
    while status is None:
        try:
            while True:
                pid, st = os.waitpid(-1, os.WNOHANG)
                if pid == 0:
                    break
                if pid == child:
                    status = st
        except ChildProcessError:
            status = 0 if status is None else status
        if status is not None:
            break
        try:
            used = sum(_pss(p) for p in _descendants())
        except ProcParseError as x:
            sys.stderr.write("landlock_exec: %s: the step's process tree cannot be measured, so it is killed (fail closed)\n" % x.args[0])
            _kill_all()
            os._exit(137)
        if used > total:
            sys.stderr.write("landlock_exec: the step and its children together use %d MiB, over the %d MiB aggregate cap: killed\n" % (used >> 20, total >> 20))
            _kill_all()
            os._exit(137)
        time.sleep(0.05)
    _kill_all()
    os._exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 128 + os.WTERMSIG(status))


def main(argv):
    if "--" not in argv:
        die("usage: landlock_exec.py [--rw P]... [--ro P]... [--deny P]... -- CMD...")
    i = argv.index("--")
    opts, cmd = argv[:i], argv[i + 1:]
    if not cmd:
        die("no command")
    rw, ro, deny, maxabi, maxas, maxtotal = [], [], [], 99, 0, 0
    while opts:
        k = opts.pop(0)
        if k == "--max-abi" and opts:  # test hook, can only make the sandbox STRICTER: behave as a kernel of that Landlock ABI
            maxabi = int(opts.pop(0))
            continue
        if k == "--max-total" and opts:
            maxtotal = int(opts.pop(0))
            continue
        if k == "--max-as" and opts:
            maxas = int(opts.pop(0))
            continue
        if k not in ("--rw", "--ro", "--deny") or not opts:
            die("bad option %r" % k)
        {"--rw": rw, "--ro": ro, "--deny": deny}[k].append(os.path.realpath(opts.pop(0)))
    if maxtotal:
        supervise_fork(maxtotal)  # returns in the child only; the parent supervises and exits
    abi = sc(444, None, 0, 1)  # landlock_create_ruleset(NULL, 0, VERSION)
    if abi < 3:
        die("Landlock ABI >= 3 (kernel 6.2) is required, this kernel reports %d (errno %d): the sandbox is unavailable" % (abi, -abi if abi < 0 else 0))
    abi = min(abi, maxabi)
    handled = ABI_MASK.get(abi, ABI_MASK[5])
    net = 3 if abi >= 4 else 0  # CONNECT_TCP | BIND_TCP
    scoped = 3 if abi >= 6 else 0  # abstract unix socket | signal
    size = 24 if abi >= 6 else 16 if abi >= 4 else 8
    attr = struct.pack("QQQ", handled, net, scoped)[:size]
    rfd = sc(444, attr, size, 0)
    if rfd < 0:
        die("landlock_create_ruleset failed, errno %d" % -rfd)
    granted = []

    def grant(path, acc, must):
        try:
            fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
        except OSError as e:
            if must:
                die("cannot open %s: %s" % (path, e))
            return
        try:
            if not os.path.isdir(path):
                acc &= FILE_OK
            r = sc(445, rfd, 1, struct.pack("=Qi", acc & handled, fd), 0)
            if r < 0:
                die("landlock_add_rule %s failed, errno %d" % (path, -r))
        finally:
            os.close(fd)
        granted.append(os.path.realpath(path))  # Landlock resolves symlinks when the rule is added: compare what it resolved

    for p in SYSTEM_RO:
        grant(p, EXEC | READ_FILE | READ_DIR, False)
    for p in ro:
        grant(p, EXEC | READ_FILE | READ_DIR, True)
    for p in WRITE_FILES:
        grant(p, WRITE_FILE | READ_FILE | (1 << 14) | (1 << 15), False)
    for p in rw:
        grant(p, handled, True)
    for d in deny:
        for g in granted:
            if d == g or d.startswith(g.rstrip("/") + "/") or g.startswith(d.rstrip("/") + "/"):
                die("%s overlaps the granted tree %s: Landlock cannot carve it out, refusing" % (d, g))
    if libc.prctl(38, 1, 0, 0, 0) != 0:
        die("no_new_privs refused")
    seccomp_filter(allow_unix=abi >= 6, sup=(os.getppid(), os.getpgrp()) if maxtotal else None)
    if not maxtotal:   # supervised, the step STAYS in the supervisor's process group: the graders' killpg on the group they started reaches it
        try:
            os.setsid()  # no controlling terminal for the step (fails harmlessly when this process already leads a session)
        except OSError:
            pass
    if os.isatty(0):
        nul = os.open("/dev/null", os.O_RDONLY)
        os.dup2(nul, 0)
        os.close(nul)
    r = sc(446, rfd, 0)
    if r < 0:
        die("landlock_restrict_self failed, errno %d" % -r)
    os.close(rfd)
    if maxas:
        import resource
        try:
            resource.setrlimit(resource.RLIMIT_AS, (maxas, maxas))
        except (OSError, ValueError) as e:
            die("cannot set the memory cap: %s" % e)
    try:
        os.execvp(cmd[0], cmd)
    except OSError as e:
        sys.stderr.write("landlock_exec: cannot exec %s: %s\n" % (cmd[0], e))
        sys.exit(127)


if __name__ == "__main__":
    main(sys.argv[1:])
