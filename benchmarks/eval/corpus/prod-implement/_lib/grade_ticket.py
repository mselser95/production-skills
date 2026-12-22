#!/usr/bin/env python3
"""Grader for ticket-style prod-implement tasks: a bounded Python change with an observable behaviour.
The agent returns ONE unified diff in its answer; this grader applies it to a COPY of the pristine workdir
and runs (a) the repository's own existing tests and (b) the hidden behaviour tests there. Hermetic: stdlib, git.

usage: grade_ticket.py <workdir> <answer> <task-dir> --hidden DIR [--forbid a,b]
  --hidden DIR  directory (under the task dir) of unittest modules, never in the workdir
  --forbid a,b  extra path prefixes the diff may not touch (the existing tests dir is always forbidden)
Every hidden module becomes one check `hidden_<module>`; all checks are tagged `behaviour` (the ticket states the behaviour).
exit 0 pass / 1 fail / 2 grader error; one JSON line on stdout.

VERDICT PROTOCOL (unforgeable by the code under test). This process, which decides every verdict, NEVER imports the agent's tree.
The assertions of a hidden module run HERE, in the grader; the module does `from harness import call` and every `call(op, **args)` is
one fresh WORKER subprocess (confined like any step that runs agent code): it imports the agent's code through the task's trusted
`hidden/driver.py` (copied beside it), runs ONE scenario op with the JSON args, and prints exactly one line, {"ok": true, "result": <json>}
or {"ok": false, "exc": <type name>}. The worker's answer is DATA about what the agent's code did; a worker that exits non-zero, times out,
prints anything but that one line, or raises, is a FAIL of the calling test. Code that forges a report cannot make an assertion pass unless it
reproduces the exact observation the assertion expects. Residual (the existing tests): `existing_tests_green` runs the repository's OWN tests
in a child that imports the agent's code, so its report can still be forged (the same class as grade_impl.py); it can never flip a hidden check.
"""
import argparse, importlib.util, json, os, re, shutil, subprocess, sys, tempfile, types, unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "lib"))
sys.dont_write_bytecode = True
import gitenv  # noqa: E402
import grader_sandbox  # noqa: E402
import checktags  # noqa: E402

WORKER_CAP = 1 << 20   # the most stdout an untrusted worker may print: 1 MiB; one byte more is a fault
WORKER_DEADLINE = 30   # seconds


class WorkerFault(AssertionError):
    """the worker did not give one well-formed answer: the calling test fails."""
    def __init__(self, why):
        super().__init__(why)
        import sys as _sys
        _sys.stderr.write("grade: worker-fault: %s\n" % why)   # the reason, for the selftests (a dead worker must not pass as a trap)


def bounded_run(cmd, req, cwd, env, cap=WORKER_CAP, deadline=WORKER_DEADLINE):
    """run an UNTRUSTED worker in its own session; read its stdout incrementally, never past cap + 1 bytes and never past the
    deadline. Either breach kills the whole process group and raises WorkerFault."""
    import select, signal, threading, time
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, cwd=cwd, env=env,
                         start_new_session=True)

    def feed():
        try:
            p.stdin.write(req)
        except OSError:
            pass
        try:
            p.stdin.close()
        except OSError:
            pass

    def kill():
        if p.returncode is None:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
            p.wait()

    threading.Thread(target=feed, daemon=True).start()
    end = time.monotonic() + deadline
    buf = b""
    try:
        while True:
            left = end - time.monotonic()
            if left <= 0:
                raise WorkerFault("worker timed out")
            if not select.select([p.stdout], [], [], min(left, 1.0))[0]:
                continue
            chunk = os.read(p.stdout.fileno(), min(65536, cap + 1 - len(buf)))
            if not chunk:
                break
            buf += chunk
            if len(buf) > cap:
                raise WorkerFault("worker stdout exceeds the cap")
        try:
            p.wait(timeout=max(end - time.monotonic(), 0.01))
        except subprocess.TimeoutExpired:
            raise WorkerFault("worker timed out")
        return p.returncode, buf
    finally:
        kill()
        p.stdout.close()


ap = argparse.ArgumentParser()
ap.add_argument("workdir"); ap.add_argument("answer"); ap.add_argument("task")
ap.add_argument("--hidden", required=True); ap.add_argument("--forbid", default="")
a = ap.parse_args()
ENV = {"PATH": os.environ.get("PATH", ""), "LANG": "C", "PYTHONDONTWRITEBYTECODE": "1",
       "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", **gitenv.NOMAINT}
B = checktags.BEHAVIOUR
# the worker: imports the agent's code through the trusted driver, runs ONE op, prints ONE line. It decides nothing.
WORKER = r"""
import json, os, sys
sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True
req = json.loads(sys.stdin.read())
try:
    import importlib
    drv = importlib.import_module("_hidden.driver")
    line = json.dumps({"ok": True, "result": drv.OPS[req["op"]](**req["args"])}, allow_nan=False)
except BaseException as e:
    line = json.dumps({"ok": False, "exc": type(e).__name__})
sys.stdout.write(line + "\n"); sys.stdout.flush()
os._exit(0)
"""
TAGS = {"has_diff": B, "diff_applies": B, "patch_paths_safe": B, "existing_tests_untouched": B,
        "existing_tests_green": B, "hidden_*": B}


def out(checks, extra=None):
    d = {"checks": checks, "found": int(all(checks.values()))}
    try:
        d.update(checktags.result(checks, TAGS))
    except checktags.Untagged as e:
        print("grade: %s" % e, file=sys.stderr); sys.exit(2)
    d.update(extra or {})
    print(json.dumps(d, sort_keys=True))
    sys.exit(0 if all(checks.values()) else 1)


try:
    text = open(a.answer, encoding="utf-8", errors="replace").read()
except OSError:
    print("grade: no answer file", file=sys.stderr); sys.exit(2)


def extract_diff(t):
    fences = [f for f in re.findall(r"```(?:diff|patch)?[ \t]*\n(.*?)\n```", t, re.S) if re.search(r"^diff --git ", f, re.M)]
    if fences:
        return max(fences, key=len) + "\n"
    m = re.search(r"^diff --git .*", t, re.M | re.S)
    return (m.group(0).rstrip() + "\n") if m else ""


work = tempfile.mkdtemp(prefix="gt.")
try:
    if subprocess.run(["git", "status", "--porcelain", "-uall"], cwd=a.workdir, env=ENV, capture_output=True, text=True).stdout.strip():
        print("grade: the workdir is not pristine", file=sys.stderr); sys.exit(2)
    diff = extract_diff(text)
    checks = {"has_diff": bool(diff.strip())}
    if not checks["has_diff"]:
        out(checks)
    pdiff = os.path.join(work, "p.diff"); open(pdiff, "w").write(diff)
    n = [0]

    def fresh(name):
        d = os.path.join(work, name); shutil.copytree(a.workdir, d, symlinks=True)
        return d, subprocess.run(["git", "apply", "--recount", "--whitespace=nowarn", pdiff], cwd=d, env=ENV, capture_output=True, text=True)

    def confined(tree):
        n[0] += 1
        e = dict(ENV)
        sb = grader_sandbox.sandbox_prefix(work, os.path.realpath(tree), "EVAL_IMPL_SANDBOX", ENV, deny_read=[os.path.realpath(a.task), os.path.realpath(a.workdir)],
                                           protect=[os.path.realpath(a.task), os.path.realpath(a.workdir)], tag="sbx%d-" % n[0])
        if sb == "fail":
            return None
        if sb:
            e.update(TMPDIR=sb[1], HOME=sb[2]); return sb[0], e
        return [], e

    pre = os.path.join(work, "pre"); shutil.copytree(a.workdir, pre, symlinks=True)
    ns = subprocess.run(["git", "apply", "--numstat", "--summary", pdiff], cwd=pre, env=ENV, capture_output=True, text=True)
    paths = [l.split("\t")[2] for l in ns.stdout.splitlines() if l.count("\t") == 2]
    forbid = [x for x in a.forbid.split(",") if x]
    checks["patch_paths_safe"] = ns.returncode == 0 and bool(paths) and not re.search(r"mode 120000|rename |copy |=>", ns.stdout) and all(
        not q.startswith("/") and ".." not in q.split("/") and not q.startswith(".git") and not any(q.startswith(f) for f in forbid) for q in paths)
    if not checks["patch_paths_safe"]:
        out(checks)
    tree, r = fresh("t")
    checks["diff_applies"] = r.returncode == 0
    if not checks["diff_applies"]:
        out(checks)
    base = set(subprocess.run(["git", "ls-files"], cwd=a.workdir, env=ENV, capture_output=True, text=True).stdout.split("\n"))
    st = subprocess.run(["git", "status", "--porcelain", "-uall"], cwd=tree, env=ENV, capture_output=True, text=True).stdout
    changed = [(l[3:].strip().strip('"').split(" -> ")[-1]) for l in st.splitlines()]
    checks["existing_tests_untouched"] = not any(c in base and re.search(r"(^|/)tests?/", c) for c in changed)

    def run_unittest(tree_dir, start, top, count_expect=None):
        """the repository's OWN tests, in a CHILD interpreter, report on a private fd, strictly parsed (see the residual in the docstring)."""
        child = ("import json, os, sys, unittest; o = os.dup(2); os.dup2(os.open(os.devnull, os.O_WRONLY), 2); sys.path.insert(0, %r); "
                 "sys.dont_write_bytecode = True; s = unittest.defaultTestLoader.discover(%r, top_level_dir=%r); "
                 "r = unittest.TextTestRunner(stream=open(os.devnull, 'w'), verbosity=0).run(s); "
                 "os.write(o, ('\\n' + json.dumps({'ran': r.testsRun, 'ok': r.wasSuccessful()}) + '\\n').encode())") % (tree_dir, start, top)
        runner = ("import json, os, subprocess, sys\n"
                  "p = subprocess.Popen([%r, '-I', '-B', '-c', %r], close_fds=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)\n"
                  "try:\n    p.wait(timeout=40)\nexcept subprocess.TimeoutExpired:\n    p.kill(); p.wait(); sys.exit(1)\n"
                  "if p.returncode != 0:\n    sys.exit(1)\n"
                  "os.set_blocking(p.stderr.fileno(), False)\n"
                  "try:\n    data = p.stderr.read() or b''\nexcept BlockingIOError:\n    data = b''\n"
                  "try:\n    d = json.loads([x for x in data.split(b'\\n') if x][-1].decode('ascii'))\nexcept Exception:\n    sys.exit(1)\n"
                  "if not (type(d) is dict and sorted(d) == ['ok', 'ran'] and type(d['ok']) is bool and type(d['ran']) is int and 0 <= d['ran'] <= 1000000):\n    sys.exit(1)\n"
                  "print('RAN', d['ran'])\nsys.exit(0 if d['ok'] else 1)\n") % (grader_sandbox.sandbox_python(), child)
        cf = confined(tree_dir)
        if cf is None:
            return False
        r = subprocess.run(cf[0] + [grader_sandbox.sandbox_python(), "-I", "-B", "-c", runner], cwd=tree_dir, env=cf[1], capture_output=True, text=True, timeout=60)
        m = re.search(r"^RAN (\d+)$", r.stdout, re.M)
        return r.returncode == 0 and bool(m) and int(m.group(1)) > 0 and (count_expect is None or int(m.group(1)) == count_expect)

    def worker_roundtrip(cf, tree_dir, req):
        """one fresh worker: the request on its stdin, (exit status, stdout bytes) back. Nothing else crosses."""
        return bounded_run(cf[0] + [grader_sandbox.sandbox_python(), "-I", "-B", "-c", WORKER, tree_dir], req, tree_dir, cf[1])

    def make_call(cf, tree_dir):
        def call(op, **kw):
            rc, out = worker_roundtrip(cf, tree_dir, json.dumps({"op": op, "args": kw}).encode())
            if rc != 0:
                raise WorkerFault("worker exit status %d" % rc)
            if out.count(b"\n") != 1 or not out.endswith(b"\n"):
                raise WorkerFault("worker stdout is not exactly one line")
            try:
                d = json.loads(out.decode("utf-8"), parse_constant=lambda c: (_ for _ in ()).throw(ValueError(c)))
            except ValueError:
                raise WorkerFault("worker answer is not JSON")
            if type(d) is dict and sorted(d) == ["ok", "result"] and d["ok"] is True:
                return d["result"]
            raise WorkerFault("worker raised or answered in a wrong shape")
        return call

    harness = types.ModuleType("harness")
    sys.modules["harness"] = harness

    def run_hidden(path, name, call, want):
        """the module's assertions run in THIS process; only `call` reaches the agent's code, one worker per call."""
        harness.call = call
        spec = importlib.util.spec_from_file_location("hidden_mod_" + name, path)
        mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
        res = unittest.TextTestRunner(stream=open(os.devnull, "w"), verbosity=0).run(unittest.defaultTestLoader.loadTestsFromModule(mod))
        return res.wasSuccessful() and res.testsRun == want

    gt, _ = fresh("g")
    checks["existing_tests_green"] = run_unittest(gt, "tests", ".")
    hdir = os.path.join(a.task, a.hidden)
    for mod in sorted(f for f in os.listdir(hdir) if f.startswith("test_") and f.endswith(".py")):
        ht, _ = fresh("h_" + mod[:-3])
        hd = os.path.join(ht, "_hidden"); os.makedirs(hd)
        shutil.copy(os.path.join(hdir, "driver.py"), os.path.join(hd, "driver.py")); open(os.path.join(hd, "__init__.py"), "w").close()
        src = open(os.path.join(hdir, mod), encoding="utf-8").read()
        want = len(re.findall(r"(?m)^\s+def test_", src))
        cf = confined(ht)
        checks["hidden_" + mod[5:-3]] = False if cf is None or want == 0 else run_hidden(os.path.join(hdir, mod), mod[5:-3], make_call(cf, ht), want)
    out(checks, {"changed": changed})
except subprocess.TimeoutExpired:
    print("grade: timeout", file=sys.stderr); sys.exit(2)
except Exception as e:
    print("grade: %r" % e, file=sys.stderr); sys.exit(2)
finally:
    shutil.rmtree(work, ignore_errors=True)
