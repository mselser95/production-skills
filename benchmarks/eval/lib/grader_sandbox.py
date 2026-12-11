"""grader_sandbox.py -- the one place a corpus grader confines the step that runs the AGENT'S code.

sandbox_prefix(d, wd, env_var, env, allow_read=(), deny_read=(), protect=(), tag="sbx-")
  d          scratch dir that is NOT under wd: holds the profile and fresh home/gocache/tmp dirs
  wd         the one tree the confined step may write (workspace-write)
  env_var    name of the control variable; "0" turns the sandbox off (the selftests' control run only)
  env        env for the helper subprocesses
  deny_read  paths the step may neither read nor write (the task dir, the pristine fixture ...)
Returns None where there is no seatbelt (non-macOS, or env_var=0): the caller runs unconfined, as before;
"fail" where macOS has one but the profile does not load (fail closed: the caller must NOT run the step);
else ([sandbox-exec, -f, profile], tmpdir, homedir). The profile is built by lib/seatbelt.py, the one the
cells use. Used by prod-ops (EVAL_OPS_SANDBOX) and prod-implement (EVAL_IMPL_SANDBOX).
"""
import os, shutil, subprocess, sys

LIB = os.path.dirname(os.path.abspath(__file__))


def sandbox_prefix(d, wd, env_var, env, allow_read=(), deny_read=(), protect=(), tag="sbx-"):
    if sys.platform != "darwin" or os.environ.get(env_var) == "0":
        return None
    sbx = shutil.which("sandbox-exec", path="/usr/bin:/usr/sbin")
    if not sbx:
        return "fail"
    dirs = {k: os.path.join(d, tag + k) for k in ("home", "gocache", "tmp")}
    for v in dirs.values():
        os.mkdir(v)
    py = os.path.realpath(sys.executable)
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
    if r.returncode or subprocess.run([sbx, "-f", prof, "/usr/bin/true"], env=env, capture_output=True).returncode:
        return "fail"
    return [sbx, "-f", prof], dirs["tmp"], dirs["home"]
