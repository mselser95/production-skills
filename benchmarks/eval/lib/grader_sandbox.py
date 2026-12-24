"""grader_sandbox.py -- the one place a corpus grader confines the step that runs the AGENT'S code.

sandbox_prefix(d, wd, env_var, env, allow_read=(), deny_read=(), protect=(), tag="sbx-")
  d          scratch dir that is NOT under wd: holds the profile and fresh home/gocache/tmp dirs
  wd         the one tree the confined step may write (workspace-write)
  env_var    name of the control variable; "0" turns the sandbox off (the selftests' control run only)
  env        env for the helper subprocesses
  deny_read  paths the step may neither read nor write (the task dir, the pristine fixture ...)
Returns None where there is no sandbox for the platform (neither macOS nor Linux) or env_var=0: the caller runs unconfined,
as before; on Linux the env_var=0 opt-out is the ONE logged exception (a WARNING line on stderr, every time);
"fail" where the platform has a mechanism but it does not load (fail closed: the caller must NOT run the step);
else (argv prefix, tmpdir, homedir). macOS: [sandbox-exec, -f, profile], the profile built by lib/seatbelt.py, the one
the cells use. Linux: [python3, -I, -B, lib/landlock_exec.py, ...grants, --], Landlock + a seccomp no-network filter,
unprivileged (no root, no user namespace: a default container refuses those). Same traps on both: a setsid child that
outlives the step, a rewrite of the fixture, a write outside the scratch; both give the step no network of its own (macOS: `--no-network`: `(deny network*)`, default-deny mach-lookup, lsopen and open/osascript exec denied; Linux: seccomp + Landlock).
MEMORY AND PROCESS BOUNDS (Linux, lib/landlock_exec.py): RLIMIT_AS PER PROCESS (MAX_AS_MB, default 8192, env EVAL_GRADER_MAX_AS_MB; each forked child may map
that much) and RLIMIT_NPROC = this uid's task count at the grader's first sandbox_prefix call + MAX_PROCS (default 2048, env EVAL_GRADER_MAX_PROCS; PER UID, not per step). So the worst case is about
MAX_PROCS x MAX_AS_MB of address space. AGGREGATE memory (what the step's processes together hold) is enforced ONLY where this process has a writable, DELEGATED cgroup v2
subtree AT OR UNDER THE GRADER'S OWN cgroup (`systemd-run --user --scope -p Delegate=yes`, a delegated service, a root-delegated leaf; the grader moves itself into a leaf of it and
makes eval-grader-<pid> beside; a writable ANCESTOR is never used, it may carry memory.max/pids.max/cpu.max a step placed above it would escape; a cgroup shared with other processes
is the fallback; NOT a default container, whose /sys/fs/cgroup is read-only, and NOT macOS): there every step gets its own child cgroup, made by landlock_exec.py before it confines itself, with memory.max = CG_MEM_MB (default 4096, env
EVAL_GRADER_CG_MEM_MB; a cold `go test` of the largest corpus fixture peaks at 330 MiB RSS, so this is ~12x one tool), memory.swap.max = 0, memory.oom.group = 1 (an OOM kills
the WHOLE step, not one worker, so a grader sees a dead step, never a half-alive one) and pids.max = CG_PIDS (default 1024, env EVAL_GRADER_CG_PIDS; 13 concurrent go builds
measured ~410 tasks for the whole uid). kill_step / run_step write cgroup.kill (kernel 5.14; else SIGKILL every pid of cgroup.procs) and rmdir it; an atexit hook reaps what is
left. EVAL_GRADER_CGROUP=0 turns it off, EVAL_GRADER_CGROUP_ROOT (default /sys/fs/cgroup) is a test hook. WITHOUT a delegated cgroup nothing above applies and the existing limits
are unchanged: ONE stderr line per process says "aggregate memory is NOT enforced on this host" with the reason (never silent). No userspace supervisor, ever (tried, removed after
4 review rounds). The step stays in the process group the grader started; every grader stops a step through kill_step / run_step below (killpg on the group).
macOS CANNOT: setrlimit(RLIMIT_AS/RLIMIT_DATA) fails EINVAL there (measured on 27.3: 'current limit exceeds maximum limit', even soft=hard=1GiB,
and RLIMIT_RSS is not enforced), so macOS runs UNCAPPED and says so with a WARNING on stderr once per process. Used by prod-ops (EVAL_OPS_SANDBOX) and prod-implement (EVAL_IMPL_SANDBOX).
"""
import os, shutil, subprocess, sys

LIB = os.path.dirname(os.path.abspath(__file__))
# address-space cap of the step, MiB: the largest real grader step (go build/test, pytest) peaks far below; Go reserves virtual space, hence AS not RSS
MAX_AS_MB = 8192
_warned = []
CG_MEM_MB = 4096
CG_PIDS = 1024
CG_ROOT = "/sys/fs/cgroup"
_cg = {}   # "parent": the grader's own cgroup dir (or None), "why": the reason when None


def max_as_bytes():
    v = os.environ.get("EVAL_GRADER_MAX_AS_MB")
    return (int(v) if v and v.isdigit() and int(v) > 0 else MAX_AS_MB) << 20


# RLIMIT_NPROC counts every task of the UID, and the graders' own selftests run a dozen cold go builds at once under one uid: measured on Linux (go1.26, 2 cpus,
# 13 concurrent sandboxed `go test` of go-bounded-batch) the uid peaks at ~410 tasks over its base; a slack of 256 made go fail with EAGAIN (fork/exec: resource
# temporarily unavailable) on CI. 2048 is ~5x that peak and still a hard bound (a fork bomb stops there).
MAX_PROCS = 2048
_nproc_base = []


def max_procs():
    v = os.environ.get("EVAL_GRADER_MAX_PROCS")
    return int(v) if v and v.isdigit() and int(v) > 0 else MAX_PROCS


def uid_tasks():
    """tasks (threads included) this uid owns right now, from /proc"""
    uid, n = os.getuid(), 0
    for e in os.listdir("/proc"):
        if e.isdigit():
            try:
                if os.stat("/proc/" + e).st_uid == uid:
                    n += len(os.listdir("/proc/%s/task" % e))
            except OSError:
                pass
    return n


def nproc_limit():
    """the ABSOLUTE RLIMIT_NPROC: the uid's task count taken ONCE per grader process (the first call, before any untrusted step of this process has
    run, so a step's leftovers never inflate it) + MAX_PROCS"""
    if not _nproc_base:
        _nproc_base.append(uid_tasks())
    return _nproc_base[0] + max_procs()


def _intenv(name, default):
    v = os.environ.get(name)
    return int(v) if v and v.isdigit() and int(v) > 0 else default


def _cgw(path, val):
    with open(path, "w") as f:
        f.write(val)


def _cg_find(root, own=None):
    """(parent_dir, None) or (None, reason): a cgroup v2 dir for the steps' cgroups, ALWAYS at or under the grader's OWN cgroup, never above it (an ancestor can carry
    memory.max, pids.max or cpu.max: a step placed above it would escape them). Only when OUR cgroup is writable, has memory+pids delegated to it, and holds no process
    but this one: this process moves into a leaf of it (the no-internal-processes rule), memory+pids are enabled for its children, and `eval-grader-<pid>` is made under it.
    Anything else (a delegation point ABOVE us, a shared cgroup, a read-only one) is the fallback: no cgroup, said once on stderr. `own`: the cgroup path, for tests."""
    if own is None:
        try:
            own = [l.split("::", 1)[1].strip() for l in open("/proc/self/cgroup") if l.startswith("0::")][0]
        except (OSError, IndexError):
            return None, "no cgroup v2 (/proc/self/cgroup has no 0:: line)"
    if not os.path.exists(os.path.join(root, "cgroup.controllers")):
        return None, "no cgroup v2 mounted at %s" % root
    c = os.path.join(root, *[x for x in own.split("/") if x])
    if not (os.access(c, os.W_OK) and os.access(os.path.join(c, "cgroup.procs"), os.W_OK)):
        return None, "no delegated cgroup: our own cgroup %s is not writable by uid %d (a writable ancestor is never used: it may carry limits we would escape)" % (c, os.getuid())
    leaf = None
    try:
        have = open(os.path.join(c, "cgroup.controllers")).read().split()
        if not {"memory", "pids"} <= set(have):
            return None, "the memory/pids controllers are not delegated to %s (has: %s)" % (c, " ".join(have))
        for e in os.listdir(c):   # a grader that died leaves its dirs: reap the dead ones
            for pre in ("eval-grader-leaf-", "eval-grader-"):
                if e.startswith(pre) and e[len(pre):].isdigit() and not os.path.exists("/proc/" + e[len(pre):]):
                    _cg_reap(os.path.join(c, e), all_children=True)
                    break
        others = [x for x in open(os.path.join(c, "cgroup.procs")).read().split() if x != str(os.getpid())]
        if others:
            return None, "%s holds %d other process(es) (the no-internal-processes rule: it cannot hand controllers to children)" % (c, len(others))
        leaf = os.path.join(c, "eval-grader-leaf-%d" % os.getpid())
        os.mkdir(leaf)
        _cgw(os.path.join(leaf, "cgroup.procs"), str(os.getpid()))   # this process into a leaf: c is empty now
        sub = open(os.path.join(c, "cgroup.subtree_control")).read().split()
        if not {"memory", "pids"} <= set(sub):
            _cgw(os.path.join(c, "cgroup.subtree_control"), "+memory +pids")
        par = os.path.join(c, "eval-grader-%d" % os.getpid())
        os.mkdir(par)
        try:
            _cgw(os.path.join(par, "cgroup.subtree_control"), "+memory +pids")
        except OSError:
            os.rmdir(par)
            raise
        _cg["leaf"] = leaf
        return par, None
    except OSError as e:
        if leaf:   # best effort back out: into c again (only while c has no controllers enabled for children) and drop the leaf
            for fn in (lambda: _cgw(os.path.join(c, "cgroup.procs"), str(os.getpid())), lambda: os.rmdir(leaf)):
                try:
                    fn()
                except OSError:
                    pass
        return None, "%s: %s" % (c, e.strerror or e)

def _cg_reap(path, all_children=False, keep=False):
    """kill every process of the cgroup `path` (cgroup.kill, else SIGKILL of cgroup.procs), wait until it is empty, rmdir it; all_children: do it for each child dir first, then for path itself (keep: not for path itself)"""
    import signal, time
    if all_children:
        try:
            for e in os.listdir(path):
                if os.path.isdir(os.path.join(path, e)):
                    _cg_reap(os.path.join(path, e))
        except OSError:
            pass
        if keep:
            return
    for _ in range(100):
        try:
            _cgw(os.path.join(path, "cgroup.kill"), "1")
        except OSError:
            try:
                for pid in open(os.path.join(path, "cgroup.procs")).read().split():
                    try:
                        os.kill(int(pid), signal.SIGKILL)
                    except OSError:
                        pass
            except OSError:
                return
        try:
            os.rmdir(path)
            return
        except FileNotFoundError:
            return
        except OSError:
            time.sleep(0.02)


def _cg_atexit():
    p = _cg.get("parent")
    if p:
        _cg_reap(p, all_children=True)


def _cg_step(p):
    """reap the cgroup of the step Popen `p` (its argv carries --cgroup-parent; landlock_exec names the child s<pid>, and the step IS that pid)"""
    a = getattr(p, "args", None)
    if isinstance(a, (list, tuple)) and "--cgroup-parent" in a:
        _cg_reap(os.path.join(a[a.index("--cgroup-parent") + 1], "s%d" % p.pid))


def cgroup_parent():
    """the delegated cgroup dir this process creates its steps' cgroups in, or None. Decided ONCE per process; when None, ONE stderr line says aggregate memory is not enforced."""
    if "parent" not in _cg:
        root = os.environ.get("EVAL_GRADER_CGROUP_ROOT") or CG_ROOT
        if not sys.platform.startswith("linux"):
            par, why = None, "not Linux"
        elif os.environ.get("EVAL_GRADER_CGROUP") == "0":
            par, why = None, "EVAL_GRADER_CGROUP=0"
        else:
            par, why = _cg_find(root)
        _cg["parent"], _cg["why"] = par, why
        if par:
            import atexit
            atexit.register(_cg_atexit)
        else:
            sys.stderr.write("grader_sandbox: aggregate memory is NOT enforced on this host (%s): only the per-process RLIMIT_AS (%d MiB) and RLIMIT_NPROC bounds apply\n"
                             % (why, max_as_bytes() >> 20))
    return _cg["parent"]


def sandbox_python():
    """THE interpreter every in-sandbox exec uses: the resolved path the profile / Landlock grants read+exec on.
    An unresolved sys.executable (a venv symlink) or a PATH lookup of "python3" is not under that grant."""
    return os.path.realpath(sys.executable)


def sandbox_prefix(d, wd, env_var, env, allow_read=(), deny_read=(), protect=(), tag="sbx-"):
    if sys.platform.startswith("linux"):
        return _linux_prefix(d, wd, env_var, env, allow_read, deny_read, protect, tag)
    if sys.platform != "darwin":
        return None
    if os.environ.get(env_var) == "0":
        sys.stderr.write("grader_sandbox: WARNING %s=0: the grader step that runs untrusted code is UNSANDBOXED (explicit opt-out)\n" % env_var)
        return None
    if not _warned:
        _warned.append(1)
        sys.stderr.write("grader_sandbox: WARNING macOS cannot enforce a memory cap (RLIMIT_AS/RLIMIT_DATA are refused or ignored): the grader step is UNCAPPED here; Linux (CI) caps it at %d MiB\n" % (max_as_bytes() >> 20))
    sbx = shutil.which("sandbox-exec", path="/usr/bin:/usr/sbin")
    if not sbx:
        return "fail"
    dirs = {k: os.path.join(d, tag + k) for k in ("home", "gocache", "tmp")}
    for v in dirs.values():
        os.mkdir(v)
    py = sandbox_python()
    args = ["python3", "-I", "-B", os.path.join(LIB, "seatbelt.py"), wd, dirs["home"], dirs["gocache"], dirs["tmp"], "workspace-write", "--no-network"]
    for p in list(allow_read) + [os.path.dirname(py), os.path.realpath(sys.base_prefix)]:
        args += ["--allow-read", p]
    for p in deny_read:
        args += ["--deny-read", p]
    for p in protect:
        args += ["--protect", p]
    prof = os.path.join(d, tag + "p.sb")
    with open(prof, "w") as f:
        r = subprocess.run(args, stdout=f, env=env)
    # the probe execs the SAME resolved interpreter the steps use, as Linux does: a profile that cannot run Python fails closed
    if r.returncode or subprocess.run([sbx, "-f", prof, py, "-I", "-B", "-c", "pass"], env=env, capture_output=True).returncode:
        sys.stderr.write("grader_sandbox: the macOS sandbox cannot run the interpreter, the step will NOT run (fail closed; %s=0 is the explicit opt-out)\n" % env_var)
        return "fail"
    return [sbx, "-f", prof], dirs["tmp"], dirs["home"]


def _linux_prefix(d, wd, env_var, env, allow_read, deny_read, protect, tag):
    if os.environ.get(env_var) == "0":
        sys.stderr.write("grader_sandbox: WARNING %s=0: the grader step that runs untrusted code is UNSANDBOXED (explicit opt-out)\n" % env_var)
        return None
    dirs = {k: os.path.join(d, tag + k) for k in ("home", "gocache", "tmp")}
    for v in dirs.values():
        os.mkdir(v)
    py = sandbox_python()
    args = ["python3", "-I", "-B", os.path.join(LIB, "landlock_exec.py"), "--max-as", str(max_as_bytes()), "--max-nproc", str(nproc_limit()), "--rw", wd] + [x for v in dirs.values() for x in ("--rw", v)]
    for p in list(allow_read) + [os.path.dirname(py), os.path.realpath(sys.base_prefix)]:
        args += ["--ro", p]
    for p in list(deny_read) + list(protect):
        args += ["--deny", p]
    par = cgroup_parent()
    cg = ["--cgroup-parent", par, "--cg-mem", str(_intenv("EVAL_GRADER_CG_MEM_MB", CG_MEM_MB) << 20), "--cg-pids", str(_intenv("EVAL_GRADER_CG_PIDS", CG_PIDS))] if par else []
    if cg:
        r = subprocess.run(args + cg + ["--", py, "-I", "-B", "-c", "pass"], env=env, capture_output=True)
        _cg_reap(par, all_children=True, keep=True)
        if r.returncode:   # the cgroup is unusable after all (limits refused): the SAME existing limits, and the one line
            _cg["parent"] = None
            sys.stderr.write("grader_sandbox: aggregate memory is NOT enforced on this host (the step could not enter its cgroup: %s): only the per-process RLIMIT_AS (%d MiB) and RLIMIT_NPROC bounds apply\n"
                             % ((r.stderr or b"").decode(errors="replace").strip()[-200:], max_as_bytes() >> 20))
            cg = []
        else:
            args += cg
    args.append("--")
    r = subprocess.run(args + [py, "-I", "-B", "-c", "pass"], env=env, capture_output=True)
    if cg:
        _cg_reap(par, all_children=True, keep=True)
    if r.returncode:
        sys.stderr.write("grader_sandbox: the Linux sandbox is unavailable, the step will NOT run (fail closed; %s=0 is the explicit opt-out): %s\n"
                         % (env_var, (r.stderr or b"").decode(errors="replace").strip()[-300:]))
        return "fail"
    return args, dirs["tmp"], dirs["home"]


def kill_step(p, grace=2.0):
    """THE one way a grader stops a confined step on a timeout, a fault or the end of its run (p: a Popen started with start_new_session=True).
    SIGTERM to the step first, wait up to `grace` s, then SIGKILL the whole process group the grader started (the step and its non-setsid
    descendants are in it; a setsid child is confined but not reached) and reap."""
    import signal
    if p.poll() is None:
        try:
            os.kill(p.pid, signal.SIGTERM)
        except OSError:
            pass
        try:
            p.wait(timeout=grace)
        except subprocess.TimeoutExpired:
            pass
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except OSError:
        pass
    p.wait()
    _cg_step(p)


def run_step(cmd, timeout, **kw):
    """subprocess.run(cmd, capture_output, text, timeout) for a confined step, with the timeout going through kill_step: the step and its group are gone when TimeoutExpired is raised (subprocess.run would kill only the direct child). kw: cwd, env, text (default True)."""
    p = subprocess.Popen(cmd, stdout=kw.pop("stdout", subprocess.PIPE), stderr=kw.pop("stderr", subprocess.PIPE), start_new_session=True, text=kw.pop("text", True), **kw)
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        kill_step(p)
        raise
    except BaseException:
        kill_step(p)
        raise
    try:
        import signal
        os.killpg(p.pid, signal.SIGKILL)   # leftovers of a step that exited on its own
    except OSError:
        pass
    _cg_step(p)
    return subprocess.CompletedProcess(cmd, p.returncode, out, err)
