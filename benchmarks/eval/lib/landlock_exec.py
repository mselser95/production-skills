#!/usr/bin/env python3
"""landlock_exec.py [--max-as BYTES] [--rw P]... [--ro P]... [--deny P]... -- CMD [ARG]...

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
  3. --max-as BYTES: RLIMIT_AS (soft = hard) before exec, so the step and its children cannot map more address space than that
     (the step's allocation fails or it dies; the grader sees a failed run and REJECTS). Applied last, after this helper's own setup.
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


def seccomp_filter(allow_unix):
    """socket(): AF_UNIX only, and only when the kernel scopes abstract unix sockets (ABI >= 6; below it every connect to an abstract name,
    ours or anyone's, would be open); io_uring (a way round any filter on socket) and ioctl TIOCSTI / TIOCLINUX (keystroke injection) refused;
    a foreign or x32 syscall ABI killed (a socketcall or a 0x40000000|nr call would slip past the number test)."""
    m = os.uname().machine
    if m == "x86_64":
        arch, sock, ioctl, x32 = 0xC000003E, 41, 16, True
    elif m in ("aarch64", "arm64"):
        arch, sock, ioctl, x32 = 0xC00000B7, 198, 29, False
    else:
        die("no seccomp table for architecture %s" % m)
    ALLOW, DENY, KILL = 0x7FFF0000, 0x00050000 | 1, 0x80000000  # RET_ALLOW, RET_ERRNO|EPERM, RET_KILL_PROCESS
    ops = [("ld", 4), ("jeq", arch, "L1", "KILL"), ("L1",), ("ld", 0)]
    if x32:
        ops += [("jge", 0x40000000, "KILL", "L2"), ("L2",)]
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


def main(argv):
    if "--" not in argv:
        die("usage: landlock_exec.py [--rw P]... [--ro P]... [--deny P]... -- CMD...")
    i = argv.index("--")
    opts, cmd = argv[:i], argv[i + 1:]
    if not cmd:
        die("no command")
    rw, ro, deny, maxabi, maxas = [], [], [], 99, 0
    while opts:
        k = opts.pop(0)
        if k == "--max-abi" and opts:  # test hook, can only make the sandbox STRICTER: behave as a kernel of that Landlock ABI
            maxabi = int(opts.pop(0))
            continue
        if k == "--max-as" and opts:
            maxas = int(opts.pop(0))
            continue
        if k not in ("--rw", "--ro", "--deny") or not opts:
            die("bad option %r" % k)
        {"--rw": rw, "--ro": ro, "--deny": deny}[k].append(os.path.realpath(opts.pop(0)))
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
    seccomp_filter(allow_unix=abi >= 6)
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
