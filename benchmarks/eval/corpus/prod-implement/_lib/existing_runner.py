# existing_runner.py -- TRUSTED runner for the Python "existing tests stay green" step of grade_build.py. It is passed to the interpreter as
# `-c <this source>` (never as a file of the answer's tree). Contract:  existing_runner.py <fd>   with ONE line on stdin: the grader's nonce.
# The verdict goes ONLY to <fd> (a pipe the grader opened and passed down), as one JSON line carrying the nonce; stdout is never read.
# Everything the runner needs (the fd, the nonce, the os/json primitives) is bound BEFORE the answer's code is first imported; the nonce is
# then gone from stdin and argv. The runner ends with os._exit, so no atexit hook of the answer runs after the summary.
# Residual: code that walks the runner's own frames (sys._getframe) at import time can read the nonce. The channel stops every PRINT-based
# forgery (fake "Ran N tests ... OK", atexit, os._exit before the summary), not an adversary that introspects the interpreter.
import json, os, sys, unittest


def _main(write, dumps, exit_now, Loader, Result):
    fd = int(sys.argv[1])
    nonce = sys.stdin.readline().strip()
    nul = os.open(os.devnull, os.O_RDONLY)
    os.dup2(nul, 0); os.close(nul)
    sys.argv[:] = ["tests"]

    class R(Result):
        def __init__(self, *a, **k):
            super().__init__(*a, **k)
            self.passed, self.bad = [], 0

        def addSuccess(self, t):
            super().addSuccess(t); self.passed.append(t.id())

        def addFailure(self, t, e):
            super().addFailure(t, e); self.bad += 1

        def addError(self, t, e):
            super().addError(t, e); self.bad += 1

        def addUnexpectedSuccess(self, t):
            super().addUnexpectedSuccess(t); self.bad += 1

    res = R(stream=open(os.devnull, "w"), descriptions=False, verbosity=0)
    Loader().discover("tests", top_level_dir=".").run(res)
    clean = res.wasSuccessful() and res.bad == 0 and res.testsRun > 0
    write(fd, (dumps({"nonce": nonce, "ran": res.testsRun, "bad": res.bad, "skipped": len(res.skipped), "clean": clean,
                      "passed": sorted(res.passed)}) + "\n").encode())
    exit_now(0 if clean else 1)


_main(os.write, json.dumps, os._exit, unittest.TestLoader, unittest.TextTestResult)
