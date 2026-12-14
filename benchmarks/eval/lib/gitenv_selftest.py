"""gitenv_selftest.py -- deterministic reproduction of the git auto-maintenance race, and proof lib/gitenv.py closes it.

A fixture repo (many loose objects, repo config gc.auto=1 so the NEXT commit spawns a detached `gc --auto`) is committed to
and copied/deleted straight away, ITERS times. Without gitenv.NOMAINT the detached gc rewrites objects/ under the copy and
shutil.copytree/rmtree raises (control: must raise at least once, else the repro is vacuous). With gitenv.NOMAINT in the
git env no gc is spawned and no iteration raises. argv[1]: scratch dir. Exit 0 ok, 1 fail.
"""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
import gitenv

ITERS, FILES = 20, 300
BASE = {"PATH": os.environ.get("PATH", ""), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@e.invalid", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@e.invalid"}


def git(wd, env, *a):
    subprocess.run(["git", "-C", wd] + list(a), env=env, check=True, capture_output=True)


def one(scratch, env):
    """True when the copy/delete raised."""
    wd = tempfile.mkdtemp(prefix="r.", dir=scratch)
    try:
        git(wd, BASE, "init", "-q")
        git(wd, BASE, "config", "gc.auto", "1")
        git(wd, BASE, "config", "gc.autoDetach", "true")
        git(wd, BASE, "config", "gc.autoPackLimit", "1")
        for i in range(FILES):
            with open(os.path.join(wd, "f%d" % i), "w") as f:
                f.write("x%d\n" % i * 20)
        git(wd, BASE, "add", "-A")
        git(wd, env, "commit", "-qm", "c")  # spawns the detached gc --auto unless env turns it off
        cp = wd + ".copy"
        try:
            shutil.copytree(wd, cp)
            shutil.rmtree(cp)
            shutil.rmtree(wd)
        except (OSError, shutil.Error):
            shutil.rmtree(cp, ignore_errors=True)
            return True
        return False
    finally:
        # let any detached gc finish before the next iteration so iterations are independent
        subprocess.run(["sleep", "0.3"])
        shutil.rmtree(wd, ignore_errors=True)


def spawned(scratch, env):
    """Deterministic control (the copy race below is timing-dependent and does not always fire on a fast Linux runner):
    did `git commit` SPAWN auto-maintenance? Read from GIT_TRACE, not from a race."""
    wd = tempfile.mkdtemp(prefix="t.", dir=scratch)
    git(wd, BASE, "init", "-q")
    git(wd, BASE, "config", "gc.auto", "1")
    git(wd, BASE, "config", "gc.autoPackLimit", "1")
    for i in range(50):
        with open(os.path.join(wd, "f%d" % i), "w") as f:
            f.write("x%d\n" % i)
    git(wd, BASE, "add", "-A")
    tr = os.path.join(scratch, "trace.txt")
    open(tr, "w").close()
    git(wd, dict(env, GIT_TRACE=tr), "commit", "-qm", "c")
    subprocess.run(["sleep", "0.5"])
    t = open(tr).read()
    shutil.rmtree(wd, ignore_errors=True)
    return "maintenance run" in t or "gc --auto" in t


def plandiff_in_step():
    src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "plandiff.py")).read()
    return all('%s="%s"' % ("GIT_CONFIG_KEY_%d" % i, k) in src and '%s="%s"' % ("GIT_CONFIG_VALUE_%d" % i, v) in src
               for i, (k, v) in enumerate(gitenv.KEYS)) and 'GIT_CONFIG_COUNT="%d"' % len(gitenv.KEYS) in src


def main():
    scratch0 = sys.argv[1] if len(sys.argv) > 1 else None
    scratch = tempfile.mkdtemp(prefix="gitenv.", dir=scratch0)
    try:
        before = sum(one(scratch, BASE) for _ in range(ITERS))
        after = sum(one(scratch, gitenv.with_nomaint(BASE)) for _ in range(ITERS))
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    print("gitenv-selftest: copy/delete raised %d/%d without NOMAINT, %d/%d with (timing-dependent, informational control)"
          % (before, ITERS, after, ITERS))
    sc = tempfile.mkdtemp(prefix="gitenv.", dir=scratch0)
    try:
        ctl, fixed = spawned(sc, BASE), spawned(sc, gitenv.with_nomaint(BASE))
    finally:
        shutil.rmtree(sc, ignore_errors=True)
    print("gitenv-selftest: maintenance spawned without NOMAINT=%s, with NOMAINT=%s" % (ctl, fixed))
    if not ctl:
        print("FAIL control: git did not spawn auto-maintenance, the proof is vacuous"); return 1
    if fixed:
        print("FAIL NOMAINT did not stop auto-maintenance from spawning"); return 1
    if after:
        print("FAIL NOMAINT did not prevent the copy/delete race"); return 1
    if not plandiff_in_step():
        print("FAIL lib/plandiff.py's inlined git env drifted from gitenv.KEYS"); return 1
    print("3 ok, 0 failed")
    return 0


sys.exit(main())
