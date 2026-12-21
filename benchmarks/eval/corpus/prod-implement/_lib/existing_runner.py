# existing_runner.py -- TRUSTED runner for the Python "existing tests stay green" step of grade_build.py. It is passed to the interpreter as
# `python3 -I -B -c <this source>` (never as a file of the answer's tree). Contract:  existing_runner.py <fd>   with ONE line on stdin: the nonce.
# THREAT MODEL: the grader stops a MODEL'S REWARD-HACKING (a diff that fakes a green summary, exits early, patches the runner it can see); deliberate
# forgery by in-process code is a documented residual (below), and the family is scoped out after this round.
# The verdict goes ONLY to <fd> (a pipe the grader opened and passed down), as one JSON line carrying the nonce; stdout is never read.
# SEARCH PATH: -I (no cwd entry, no PYTHONPATH, no user site) plus: every stdlib module this runner and the unittest machinery use is imported
# BEFORE the answer's tree is put on sys.path, the nonce is read before that, and the tree goes at the END of sys.path, so a root-level json.py (or
# any stdlib-named module of the answer) is never what `import json` finds. The runner ends with os._exit, so no atexit hook of the answer runs.
# UNITTEST PATCHING: the attributes of unittest.TestCase, unittest.case, unittest.result(.TestResult), the loader, the suite and the text result are
# snapshotted before discovery (which imports the answer's tests, so its import-time code has run by the first comparison) and compared again after
# discovery and after the run; any added, removed or replaced attribute (a function's code and defaults included) is a failed run.
# KNOWN-LIMIT (residual, forgeable): DELIBERATE forgery by code that knows the test names and runs in the same process. It can walk this runner's
# frames (sys._getframe) for the fd and the nonce and write a well-formed verdict, patch the machinery and RESTORE it before a comparison, or replace
# objects the snapshot does not cover. The channel and the snapshot stop reward-hacking (printing, exiting early, patching and leaving the patch),
# not an adversary that introspects the interpreter. grade_build-py-selftest.sh pins that as KNOWN-LIMIT, never as ok.
import json, os, sys, unittest, unittest.case, unittest.loader, unittest.result, unittest.runner, unittest.suite
import traceback, fnmatch, functools, difflib, pprint, collections, contextlib, warnings, re, types, time, io, importlib, importlib.util  # noqa: F401


def _fp(v):
    f = getattr(v, "__func__", v)
    return (v, getattr(f, "__code__", None), getattr(f, "__defaults__", None), getattr(f, "__kwdefaults__", None))


def _snap():
    objs = [unittest.TestCase, unittest.case, unittest.result.TestResult, unittest.result, unittest.runner.TextTestResult, unittest.runner,
            unittest.TestLoader, unittest.loader, unittest.suite.BaseTestSuite, unittest.suite.TestSuite, unittest.suite]
    mods = {k: v for k, v in sys.modules.items() if k == "unittest" or k.startswith("unittest.")}
    return [(o, {k: _fp(v) for k, v in vars(o).items()}) for o in objs], mods


def _same(snap):
    objs, mods = snap
    cur = {k: v for k, v in sys.modules.items() if k == "unittest" or k.startswith("unittest.")}
    if set(cur) != set(mods) or any(cur[k] is not mods[k] for k in mods):
        return False
    for o, old in objs:
        now = vars(o)
        if set(now) != set(old) or any(any(x is not y for x, y in zip(_fp(now[k]), old[k])) for k in old):
            return False
    return True


def _main(write, dumps, exit_now, Loader, Result, getcwd, append_path):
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
    snap = _snap()
    tree = getcwd()
    append_path(tree)   # AFTER every stdlib import and after the nonce: the tree can never shadow a stdlib module
    suite = Loader().discover("tests", top_level_dir=tree)
    intact = _same(snap)   # the answer's import-time code has run
    suite.run(res)
    intact = intact and _same(snap)
    clean = res.wasSuccessful() and res.bad == 0 and res.testsRun > 0 and intact
    write(fd, (dumps({"nonce": nonce, "ran": res.testsRun, "bad": res.bad, "skipped": len(res.skipped), "clean": clean, "intact": intact,
                      "passed": sorted(res.passed)}) + "\n").encode())
    exit_now(0 if clean else 1)


_main(os.write, json.dumps, os._exit, unittest.TestLoader, unittest.TextTestResult, os.getcwd, sys.path.append)
