#!/usr/bin/env python3
"""verdict-digest.py <hook.py> <fixture-dir> [--rows] -- freeze the guard's DECISIONS over the three corpora.

For every command of commands.tsv, heldout-commands.tsv and recall-heldout.tsv it runs decide() and hashes
the sequence of (verdict, reason string). Prints one line per corpus: name, commands, asks, sha256.
`--rows` prints every command's verdict and reason instead (the full verdict diff). The golden digests are
verdict-digests.tsv: a change of wording or logging leaves them alone; ANY change of an allow / ask, or of
the reason decide() returns, changes a digest. Regenerate them only for a change that is meant to move a
decision, from the old guard. The sealed corpus is not read.
"""
import hashlib
import importlib.util
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

# The reason strings name the home directory (`rm -rf ~` resolves to it): pin it so a digest computed on one host
# (a laptop, a CI runner) is the digest of every host.
os.environ["HOME"] = "/home/digest"
hook_path = sys.argv[1]  # argv[2], the caller's fixture dir, is accepted and IGNORED (see below)
rows_mode = "--rows" in sys.argv[3:]
here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("destructive_guard", hook_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
# The digest must not depend on where the caller stands or where it points the fixture: a relative fixture dir
# made the repos (and so the paths the guard judges) relative, and a fixture one level under a user's home made
# `rm -rf <fixture>/x` a top-level entry of home. So the repos live in a fresh directory of our own under /tmp and
# the process works from there, whatever cwd and fixture argument the caller passes.
# Removed on EVERY exit path: a crash (git missing -> FileNotFoundError), SIGTERM, SIGHUP or SIGINT must not leak
# /tmp/vd.*. Those signals are turned into SystemExit so the finally below runs. SIGINT is installed explicitly: a
# background job of a non-interactive shell starts with SIGINT ignored, and Python then installs no handler of its own.
# Handlers go in and the dir is created inside the try, with the signals blocked across mkdtemp, so a signal can
# neither arrive before the finally exists nor between the mkdir and the name being recorded.
# SIGKILL cannot be caught: a kill -9 (or a power cut) may leave a vd.* directory behind. Nothing here can prevent that.
# VD_TMPDIR is a test seam only; the default is /tmp.
_SIGS = (signal.SIGTERM, signal.SIGHUP, signal.SIGINT)
fx = None


def _rm_retry(func, path, _exc):
    # a read-only subdir blocks the unlink of its entries: restore the mode on the parent and the entry, then retry
    try:
        os.chmod(os.path.dirname(path), 0o700)
        os.chmod(path, 0o700)
        func(path)
    except OSError:
        pass


def _on_signal(n, *_):
    # First signal wins: ignore all three BEFORE raising. Python runs every tripped handler in turn; a second signal that
    # arrived with the first would otherwise raise a second SystemExit inside the finally, before its sigmask block,
    # and strand the scratch dir (rc 143, dir left). An ignored signal's tripped handler is skipped.
    for _t in _SIGS:
        signal.signal(_t, signal.SIG_IGN)
    sys.exit(128 + n)


try:
    signal.pthread_sigmask(signal.SIG_BLOCK, _SIGS)
    for _s in _SIGS:
        signal.signal(_s, _on_signal)
    fx = os.path.realpath(tempfile.mkdtemp(prefix="vd.", dir=os.environ.get("VD_TMPDIR", os.environ.get("TMPDIR", "/tmp"))))
    signal.pthread_sigmask(signal.SIG_UNBLOCK, _SIGS)
    os.chdir(fx)
    repos = {}
    for br in ("main", "feature"):
        d = os.path.join(fx, br)
        os.makedirs(d)
        for a in (["init", "-q", "-b", br], ["commit", "-q", "--allow-empty", "-m", "x"]):
            subprocess.run(["git", "-C", d] + a, check=True, env=env, capture_output=True)
        repos[br] = d


    def commands(name):
        for line in open(os.path.join(here, name)):
            if not line.strip() or line.startswith("#"):
                continue
            p = line.rstrip("\n").split("\t")
            if name == "commands.tsv":
                yield p[3].replace("\\n", "\n").replace("@MAIN@", repos["main"]).replace("@FEAT@", repos["feature"]), repos[p[2]]
            else:
                yield p[-1].replace("\\n", "\n"), repos["feature"]


    for name in ("commands.tsv", "heldout-commands.tsv", "recall-heldout.tsv"):
        h = hashlib.sha256()
        n = asks = 0
        for cmd, cwd in commands(name):
            why = mod.decide(cmd, cwd)
            n += 1
            asks += bool(why)
            row = "%s\t%s" % ("ask" if why else "allow", (why or "").replace("\n", " "))
            h.update((row + "\n").encode())
            if rows_mode:
                print("%s\t%d\t%s\t%s" % (name, n, row, cmd.replace("\n", "\\n")[:100]))
        if not rows_mode:
            print("%s\t%d\t%d\t%s" % (name, n, asks, h.hexdigest()))

finally:
    # test seam (honoured only with VD_UNDER_TEST set): announce that cleanup has started, then linger so a test can send a
    # second signal at exactly this point, before the block below. The first-signal-wins handler must absorb it.
    if os.environ.get("VD_TEST_CLEANUP_MARK") and os.environ.get("VD_UNDER_TEST"):
        open(os.environ["VD_TEST_CLEANUP_MARK"], "w").close()
        time.sleep(2)
    signal.pthread_sigmask(signal.SIG_BLOCK, _SIGS)
    os.chdir("/")
    if fx:
        for _dp, _dn, _ in os.walk(fx):
            for _d in _dn:
                try:
                    os.chmod(os.path.join(_dp, _d), 0o700)
                except OSError:
                    pass
        # test seam: simulate a removal that fails for good (honoured only when VD_UNDER_TEST is set)
        if not (os.environ.get("VD_TEST_FAIL_RMTREE") and os.environ.get("VD_UNDER_TEST")):
            shutil.rmtree(fx, onerror=_rm_retry)
        if os.path.exists(fx):
            print("verdict-digest: WARNING could not remove scratch dir %s" % fx, file=sys.stderr)
