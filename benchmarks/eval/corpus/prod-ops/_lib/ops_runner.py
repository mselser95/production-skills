"""Grader-owned verdict runner for the prod-ops corpus. Run as: python3 -I -B ops_runner.py <fd>.

The patched project's code runs INSIDE this process, so nothing it prints (or its exit status) is
evidence. The verdict travels on a channel it cannot predict: the grader hands over, on the
inherited pipe <fd>, one JSON line {"nonce", "result", "mode", ...}; the nonce is a fresh
secrets.token_hex(16) and "result" a fresh path outside the scratch tree. ORDER is the defence:
the pipe is read to EOF and closed FIRST, using only builtin-backed modules, with -I keeping the
cwd and every project directory off sys.path; the project directory is put on sys.path only
afterwards, so no project module can run before the secret is consumed, and by the time one does the
descriptor no longer exists to read. The result is written once, at the very end, with O_EXCL, and
only on normal completion: sys.exit/os._exit/an exception at import leave no (or a failing) verdict.
Modes: "suite" (unittest: {"module": "tests"} or {"discover": [start, top, pattern]}) and
"script" (run a grader-owned check script; passing = it ran to the end without raising).
"""
import os
import sys

_fd = int(sys.argv[1])
_chunks = []
while True:
    _b = os.read(_fd, 65536)
    if not _b:
        break
    _chunks.append(_b)
os.close(_fd)
import json  # noqa: E402  (stdlib; imported only after the secret is consumed)

_cfg = json.loads(b"".join(_chunks).decode())
del _chunks
sys.argv = [sys.argv[0]]  # nothing for the code under test to read there


def _main(cfg):
    # keep only what the run and the result need, in locals; the dict (and the module-global copy, popped by
    # the caller) is emptied before any project code runs, so the nonce is not lying in a global.
    wd, mode, suite, script = cfg["wd"], cfg["mode"], cfg.get("suite"), cfg.get("script")
    nonce, result, rfd = cfg["nonce"], cfg["result"], cfg.get("result_fd")
    cfg.clear()
    del cfg
    os.chdir(wd)
    sys.path.insert(0, wd)
    sys.dont_write_bytecode = True
    ran, ok = 0, False
    try:
        if mode == "suite":
            import unittest
            s = suite
            ld = unittest.TestLoader()
            if "module" in s:
                tests = ld.loadTestsFromName(s["module"])
            else:
                start, top, pat = s["discover"]
                tests = ld.discover(start, pattern=pat, top_level_dir=top)
            res = unittest.TextTestRunner(stream=open(os.devnull, "w"), verbosity=0).run(tests)
            ran, ok = res.testsRun, res.wasSuccessful() and res.testsRun > 0
        else:
            import runpy
            runpy.run_path(script, run_name="__main__")
            ok = True
    except BaseException:  # SystemExit from the code under test is a failure, not a pass
        ok = False
    out = {"nonce": nonce, "testsRun": ran, "ok": ok}
    if rfd is not None:
        # sandboxed run: the cell's profile lets this process write only its scratch dirs, so the verdict goes
        # down an inherited pipe the grader reads, never into a file a detached child could rewrite.
        os.write(rfd, (json.dumps(out) + "\n").encode())
        return
    f = os.open(result, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.write(f, json.dumps(out).encode())
    os.close(f)


_main(globals().pop("_cfg"))
