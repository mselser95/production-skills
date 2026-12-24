#!/usr/bin/env python3
"""landlock_exec.py [--max-as BYTES] [--max-nproc LIMIT] [--cgroup-parent DIR --cg-mem BYTES --cg-pids N] [--rw P]... [--ro P]... [--deny P]... -- CMD [ARG]...

The Linux counterpart of lib/seatbelt.py: confine THIS process (then exec CMD, which inherits it) with two unprivileged
kernel mechanisms, no root, no user namespace (a default container seccomp profile refuses those; Landlock it allows):

  1. Landlock (kernel >= 6.2, ABI >= 3): every filesystem access is denied except what is granted here. READ+EXEC on the
     system roots (SYSTEM_RO) and on each --ro P; everything on each --rw P (the workspace, home, gocache, tmp); write on
     /dev/null. Nothing else is granted, so user data, the repo, the task dir, the pristine fixture, /tmp, /var/tmp and
     /run (docker.sock) are neither readable nor writable, and a setsid child that outlives the step is just as confined.
     Where the kernel has them (ABI >= 4 / 6 / 9): TCP connect+bind denied, abstract unix sockets and signals outside the
     sandbox scoped out.
  2. seccomp: socket() of EVERY family is refused, AF_UNIX included, on every kernel and ABI (socketpair stays available for SOCK_STREAM and
     SOCK_SEQPACKET only, type & 0xf: a DGRAM end is unconnected and could sendto()/connect() a pathname or abstract name). So UDP, raw and netlink sockets are gone, and so is any connect() to a unix socket by
     PATHNAME (a systemd user manager's, dbus's, docker's: a service that would start a process OUTSIDE the step's cgroup) or by abstract
     name; an inherited socket fd from the caller is the only unix socket a step could hold. Landlock ABI 9 (LANDLOCK_ACCESS_FS_RESOLVE_UNIX)
     is also handled where the kernel has it, as a second layer (unverified on any host this was written on: no ABI 9 kernel). Below ABI 9
     seccomp is the ONLY barrier to a pathname unix socket, and ABI 6's abstract-socket scope the only one to the abstract kind besides it.
     io_uring and ioctl TIOCSTI/TIOCLINUX are refused.
     Together: no network. The step gets a
     /dev/null as stdin when stdin was a terminal (it keeps its caller's session and process group; TIOCSTI and /dev/tty are refused).
  3. resource limits, set last in this process before exec (every process the step forks inherits them):
     --max-as BYTES: RLIMIT_AS (soft = hard): PER PROCESS. One process cannot map more address space than that; each forked child gets its own BYTES.
     --max-nproc LIMIT: RLIMIT_NPROC = LIMIT, an ABSOLUTE count the caller computed once (lib/grader_sandbox.py: this uid's tasks at the grader's start + a
     headroom). It is PER UID, not per step: it counts, and can make fail, any other process of the same user, and it is not enforced for root or
     CAP_SYS_RESOURCE.
     --cgroup-parent DIR --cg-mem BYTES --cg-pids N (Linux, only where the caller found a DELEGATED cgroup v2 dir DIR it may write, with memory+pids enabled for its children;
     lib/grader_sandbox.py decides and probes it): BEFORE any confinement this process makes DIR/s<pid>, sets memory.max = BYTES, memory.swap.max = 0, memory.oom.group = 1,
     pids.max = N, and moves itself into it, so the step and EVERY descendant are in it from exec (a process cannot leave: after Landlock /sys/fs/cgroup is not writable).
     The caller ends it with cgroup.kill (kernel 5.14) or SIGKILL of cgroup.procs, then rmdir (grader_sandbox.kill_step / run_step / atexit). Any failure here exits 2 (the caller
     then runs WITHOUT the cgroup and says so). The cgroup limits are the AGGREGATE bound; the two rlimits below stay in force regardless.
     WHAT IS BOUNDED: one process's address space, and the number of new processes and threads, so the worst case is about headroom x BYTES of ADDRESS
     SPACE (virtual, not resident). WITH --cgroup-parent the step's TOTAL memory (resident, page cache and kernel memory it causes, swap excluded and refused) and task count are
     bounded too. WHAT IS NOT, WITHOUT it (a default container, macOS never gets here, a host with no delegation): AGGREGATE memory. Forked children that each stay under --max-as can
     together use more RAM than BYTES, up to the host's; nothing here sums them (a userspace supervisor was tried and removed: it cannot be made sound). The caller logs ONE line
     saying so. memfd_create, memfd_secret and shmget are refused (anonymous memory with no file behind it). File data
     written to a tmpfs the step may write (its --rw dirs) is counted by the cgroup (shmem) where there is one, and not otherwise.
     The step is NOT moved to a session of its own: it stays in the process group its caller started, and setsid / setpgid are refused (seccomp), so the
     caller's killpg on a timeout (lib/grader_sandbox.py kill_step) reaches the step and EVERY descendant. A process that was already in another group
     before it was forked into the step is not covered; none of the graders' toolchains (python, bash non-interactive, git with auto-maintenance off, go:
     cmd/go never calls Setpgid/Setsid, read in the 1.26 source, NOT run on Linux here) needs either call.
     SIGNALS to the caller: with Landlock ABI 6 (kernel 6.12) they are scoped by the kernel; below it (ubuntu-24.04 is 6.8, ABI 4) seccomp refuses kill/tkill/
     tgkill/rt_sigqueueinfo/rt_tgsigqueueinfo/pidfd_send_signal aimed at the caller's pid or process group, and kill(-1). NOT enforced: ptrace and
     process_vm_*, prlimit64/setpriority/ioprio on the caller's pid, fcntl(F_SETOWN) signals, tkill of the caller's non-main threads.
     So below ABI 6 signal isolation is a BEST-EFFORT seccomp denylist: it covers the caller's pid, its process group and kill(-1), and NOT the
     TIDs of the caller's non-main threads, nor any other process of the same uid (the caller's parent included). Robust options, not done (follow-up):
     run the step in its own PID namespace or under a separate uid, or require Landlock ABI >= 6 once the CI kernels have it.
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


def seccomp_filter(grader=None):
    """socket(): refused for every family including AF_UNIX (a pathname connect could ask the systemd user manager to start a process outside the
    step's cgroup; socketpair is a different syscall and stays); io_uring (a way round any filter on socket) and ioctl TIOCSTI / TIOCLINUX (keystroke injection) refused;
    a foreign or x32 syscall ABI killed (a socketcall or a 0x40000000|nr call would slip past the number test)."""
    m = os.uname().machine
    if m == "x86_64":
        arch, sock, ioctl, x32, spair = 0xC000003E, 41, 16, True, 53
        nr = dict(memfd_create=319, shmget=29, setsid=112, setpgid=109, kill=62, tkill=200, tgkill=234, rt_sigqueueinfo=129, rt_tgsigqueueinfo=297)
    elif m in ("aarch64", "arm64"):
        arch, sock, ioctl, x32, spair = 0xC00000B7, 198, 29, False, 199
        nr = dict(memfd_create=279, shmget=194, setsid=157, setpgid=154, kill=129, tkill=130, tgkill=131, rt_sigqueueinfo=138, rt_tgsigqueueinfo=240)
    else:
        die("no seccomp table for architecture %s" % m)
    ALLOW, DENY, KILL = 0x7FFF0000, 0x00050000 | 1, 0x80000000  # RET_ALLOW, RET_ERRNO|EPERM, RET_KILL_PROCESS
    ops = [("ld", 4), ("jeq", arch, "L1", "KILL"), ("L1",), ("ld", 0)]
    if x32:
        ops += [("jge", 0x40000000, "KILL", "L2"), ("L2",)]
    # refused outright: memfd_create, memfd_secret (447 on both), SysV shmget (anonymous memory with no file behind it); setsid and setpgid (a child that left
    # the step's process group would not be reached by the caller's killpg); pidfd_send_signal (424 on both: a signal through a pidfd)
    for n2 in (nr["memfd_create"], 447, nr["shmget"], nr["setsid"], nr["setpgid"], 424):
        ops += [("jeq", n2, "DENY", "U%d" % n2), ("U%d" % n2,)]
    if grader:
        # Landlock scopes signals only from ABI 6 (kernel 6.12); below it the step could signal its caller. Fixed argument compares on the pid argument:
        # kill() of the grader's pid, of -1 (everything) and of the grader's process group (-pgid); tkill (the grader's MAIN thread id only), tgkill,
        # rt_sigqueueinfo and rt_tgsigqueueinfo of the grader's pid. The step may still signal its own children and any other pid.
        gpid, gpgid = grader
        for nm in ("kill", "tkill", "tgkill", "rt_sigqueueinfo", "rt_tgsigqueueinfo"):
            tg = [gpid, 0xFFFFFFFF, (-gpgid) & 0xFFFFFFFF] if nm == "kill" else [gpid]
            ops += [("jeq", nr[nm], "K%s" % nm, "S%s" % nm), ("K%s" % nm,), ("ld", 16)]
            for i, v in enumerate(tg):
                ops += [("jeq", v, "DENY", "T%s%d" % (nm, i)), ("T%s%d" % (nm, i),)]
            ops += [("jmp", "ALLOW"), ("S%s" % nm,)]
    ops += [("jeq", sock, "SOCK", "N1"), ("N1",), ("jeq", spair, "SPAIR", "N2"), ("N2",)]
    for nr in (425, 426, 427):  # io_uring_setup, io_uring_enter, io_uring_register (same numbers on both archs)
        lab = "N%d" % nr
        ops += [("jeq", nr, "DENY", lab), (lab,)]
    ops += [("jeq", ioctl, "IOCTL", "ALLOW"),
            ("SPAIR",), ("ld", 24), ("and", 0xF), ("jeq", 1, "ALLOW", "SP2"), ("SP2",), ("jeq", 5, "ALLOW", "DENY"),   # socketpair: SOCK_STREAM / SOCK_SEQPACKET only (a DGRAM end could sendto a pathname)
            ("SOCK",)]
    ops += [("jmp", "DENY")]   # every socket() family, AF_UNIX too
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
        elif o[0] == "and":
            ins.append((0x54, 0, 0, o[1]))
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


def enter_cgroup(parent, mem, pids):
    """make parent/s<pid> with the aggregate limits and move THIS process into it (before Landlock: afterwards cgroupfs is not writable). Exit 2 on any failure."""
    if mem <= 0 or pids <= 0:
        die("--cgroup-parent needs --cg-mem and --cg-pids")
    cg = os.path.join(parent, "s%d" % os.getpid())

    def w(name, val, must=True):
        try:
            with open(os.path.join(cg, name), "w") as f:
                f.write(val)
        except OSError as e:
            if must or e.errno not in (2, 22):   # a knob this kernel lacks (ENOENT) is fine only where it is optional
                die("cgroup %s: %s=%s: %s" % (cg, name, val, e))
    try:
        os.mkdir(cg)
    except OSError as e:
        die("cannot create the step's cgroup %s: %s" % (cg, e))
    w("memory.max", str(mem))
    w("memory.swap.max", "0", must=False)   # absent where swap accounting is off: then there is no swap to bound
    w("memory.oom.group", "1")
    w("pids.max", str(pids))
    w("cgroup.procs", str(os.getpid()))


def main(argv):
    if "--" not in argv:
        die("usage: landlock_exec.py [--rw P]... [--ro P]... [--deny P]... -- CMD...")
    i = argv.index("--")
    opts, cmd = argv[:i], argv[i + 1:]
    if not cmd:
        die("no command")
    rw, ro, deny, maxabi, maxas, maxprocs = [], [], [], 99, 0, 0
    cgparent, cgmem, cgpids = None, 0, 0
    while opts:
        k = opts.pop(0)
        if k == "--max-abi" and opts:  # test hook, can only make the sandbox STRICTER: behave as a kernel of that Landlock ABI
            maxabi = int(opts.pop(0))
            continue
        if k == "--max-nproc" and opts:
            maxprocs = int(opts.pop(0))
            continue
        if k == "--cgroup-parent" and opts:
            cgparent = opts.pop(0)
            continue
        if k == "--cg-mem" and opts:
            cgmem = int(opts.pop(0))
            continue
        if k == "--cg-pids" and opts:
            cgpids = int(opts.pop(0))
            continue
        if k == "--max-as" and opts:
            maxas = int(opts.pop(0))
            continue
        if k not in ("--rw", "--ro", "--deny") or not opts:
            die("bad option %r" % k)
        {"--rw": rw, "--ro": ro, "--deny": deny}[k].append(os.path.realpath(opts.pop(0)))
    if cgparent:
        enter_cgroup(cgparent, cgmem, cgpids)
    abi = sc(444, None, 0, 1)  # landlock_create_ruleset(NULL, 0, VERSION)
    if abi < 3:
        die("Landlock ABI >= 3 (kernel 6.2) is required, this kernel reports %d (errno %d): the sandbox is unavailable" % (abi, -abi if abi < 0 else 0))
    abi = min(abi, maxabi)
    handled = (1 << 17) - 1 if abi >= 9 else ABI_MASK.get(abi, ABI_MASK[5])  # ABI 9 adds bit 16, RESOLVE_UNIX (a connect to a pathname unix socket)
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
    seccomp_filter(grader=(os.getppid(), os.getpgid(os.getppid())))
    if os.isatty(0):
        nul = os.open("/dev/null", os.O_RDONLY)
        os.dup2(nul, 0)
        os.close(nul)
    r = sc(446, rfd, 0)
    if r < 0:
        die("landlock_restrict_self failed, errno %d" % -r)
    os.close(rfd)
    if maxprocs:
        import resource
        try:
            resource.setrlimit(resource.RLIMIT_NPROC, (maxprocs, maxprocs))
        except (OSError, ValueError) as e:
            die("cannot set the process-count bound: %s" % e)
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
