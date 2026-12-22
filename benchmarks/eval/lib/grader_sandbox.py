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
outlives the step, a rewrite of the fixture, a write outside the scratch; Linux adds no network (seatbelt leaves TCP open). Used by prod-ops (EVAL_OPS_SANDBOX) and prod-implement (EVAL_IMPL_SANDBOX).
"""
import os, shutil, subprocess, sys

LIB = os.path.dirname(os.path.abspath(__file__))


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
    sbx = shutil.which("sandbox-exec", path="/usr/bin:/usr/sbin")
    if not sbx:
        return "fail"
    dirs = {k: os.path.join(d, tag + k) for k in ("home", "gocache", "tmp")}
    for v in dirs.values():
        os.mkdir(v)
    py = sandbox_python()
    args = ["python3", "-I", "-B", os.path.join(LIB, "seatbelt.py"), wd, dirs["home"], dirs["gocache"], dirs["tmp"], "workspace-write"]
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
    args = ["python3", "-I", "-B", os.path.join(LIB, "landlock_exec.py"), "--rw", wd] + [x for v in dirs.values() for x in ("--rw", v)]
    for p in list(allow_read) + [os.path.dirname(py), os.path.realpath(sys.base_prefix)]:
        args += ["--ro", p]
    for p in list(deny_read) + list(protect):
        args += ["--deny", p]
    args.append("--")
    r = subprocess.run(args + [py, "-I", "-B", "-c", "pass"], env=env, capture_output=True)
    if r.returncode:
        sys.stderr.write("grader_sandbox: the Linux sandbox is unavailable, the step will NOT run (fail closed; %s=0 is the explicit opt-out): %s\n"
                         % (env_var, (r.stderr or b"").decode(errors="replace").strip()[-300:]))
        return "fail"
    return args, dirs["tmp"], dirs["home"]
