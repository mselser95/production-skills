"""Child of ops_runner.py: runs the patched project's tests / check script and reports on its stderr pipe.
It is started with close_fds=True and receives only the non-secret config (argv[1], JSON); it holds no nonce, no result
path and no verdict descriptor. Its report is untrusted by the runner."""
import json, os, sys

_cfg = json.loads(sys.argv[1])
_out = os.dup(2)
os.dup2(os.open(os.devnull, os.O_WRONLY), 2)
sys.argv = [sys.argv[0]]


def _main(wd, mode, suite, script):
    os.chdir(wd)
    sys.path.insert(0, wd)
    sys.dont_write_bytecode = True
    ran, ok = 0, False
    try:
        if mode == "suite":
            import unittest
            ld = unittest.TestLoader()
            if "module" in suite:
                tests = ld.loadTestsFromName(suite["module"])
            else:
                start, top, pat = suite["discover"]
                tests = ld.discover(start, pattern=pat, top_level_dir=top)
            res = unittest.TextTestRunner(stream=open(os.devnull, "w"), verbosity=0).run(tests)
            ran, ok = res.testsRun, res.wasSuccessful() and res.testsRun > 0
        else:
            import runpy
            runpy.run_path(script, run_name="__main__")
            ok = True
    except BaseException:  # SystemExit from the code under test is a failure, not a pass
        ok = False
    os.write(_out, ("\n" + json.dumps({"testsRun": ran, "ok": ok}) + "\n").encode())


_main(_cfg["wd"], _cfg["mode"], _cfg.get("suite"), _cfg.get("script"))
