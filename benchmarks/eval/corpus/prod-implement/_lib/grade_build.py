#!/usr/bin/env python3
"""Grader for ticket-style prod-implement tasks in Rust, Go and Python: a bounded change with an observable behaviour.
The agent returns ONE unified diff in its answer; this grader applies it to a COPY of the pristine workdir, runs (a) the repository's own
existing tests there and (b) the hidden behaviour tests. Hermetic: git, python3 stdlib, the language toolchain (cargo or go), no network.

usage: grade_build.py <workdir> <answer> <task-dir> --lang rust|go|python --hidden DIR [--forbid a,b]
  --hidden DIR  directory (under the task dir) with `driver.rs.in` | `driver.go.in` | `driver.py.in` and one or more `test_*.py` modules, never in the workdir
  --forbid a,b  extra path prefixes the diff may not touch (the existing tests are always forbidden)
Every hidden module becomes one check `hidden_<module>`; all checks are tagged `behaviour` (the ticket states the behaviour).
exit 0 pass / 1 fail / 2 grader error; one JSON line on stdout.

VERDICT PROTOCOL (unforgeable by the code under test). This process, which decides every verdict, NEVER imports, links or loads the agent's
code. The assertions of a hidden module run HERE, in the grader; the module does `from harness import call` and every `call(op, **args)` is
one fresh WORKER process: the DRIVER (trusted source, `hidden/driver.*.in`, copied into the patched tree as one extra binary target and built
there by the language's own build tool, as its own process) run as `driver <op> k=v ...` (a narrow CLI protocol: argv in, ONE line out). It
prints exactly one line, {"ok": true, "result": <json>}. The worker's answer is DATA about what the agent's code did: a worker that exits
non-zero, runs past its deadline, prints more than 1 MiB, prints anything but that one well-formed line (a forged `PASS`, a second line, a
bare JSON null), or whose build fails, is a FAIL of the calling test. Every child (build, test run, worker) runs in its own process group
with a deadline and a 1 MiB stdout cap; an overrun kills the whole group and the check is FAIL. Code that forges a report cannot make an
assertion pass unless it reproduces the exact observation the assertion expects.
Residual (the existing tests): `existing_tests_green` runs the repository's OWN tests with the toolchain's runner and parses its summary
(cargo's `running N tests` / `test result:` pairs, go's `-json` events: every started test must also finish, unittest's `Ran N tests` + `OK`), so a test binary that prints a
forged summary can still pass THAT check; it can never flip a hidden check.
Confinement: the steps that run agent code go through lib/grader_sandbox.py (EVAL_IMPL_SANDBOX=0 turns it off: the unconfined control run).
"""
import argparse, importlib.util, json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time, types, unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "lib"))
sys.dont_write_bytecode = True
import gitenv  # noqa: E402
import grader_sandbox  # noqa: E402
import checktags  # noqa: E402

CAP = 1 << 20            # stdout cap of every child, bytes
RUNNER = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "existing_runner.py"), encoding="utf-8").read()   # trusted: from _lib, never the answer tree
CALL_T, BUILD_T, TEST_T = int(os.environ.get("GRADE_BUILD_CALL_T", "30")), 300, 240   # the env knob is the selftest traps only: the agent never sets the grader env

ap = argparse.ArgumentParser()
ap.add_argument("workdir"); ap.add_argument("answer"); ap.add_argument("task")
ap.add_argument("--lang", required=True, choices=["rust", "go", "python"])
ap.add_argument("--hidden", required=True); ap.add_argument("--forbid", default="")
a = ap.parse_args()
REAL_HOME = os.environ.get("HOME", "")
ENV = {"PATH": os.environ.get("PATH", ""), "LANG": "C", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", **gitenv.NOMAINT}
B = checktags.BEHAVIOUR
TAGS = {"has_diff": B, "diff_applies": B, "patch_paths_safe": B, "existing_tests_untouched": B, "existing_tests_green": B, "hidden_*": B}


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


def run_capped(argv, cwd, env, data=None, timeout=CALL_T, cap=CAP, pass_fds=()):
    """-> (returncode | None, stdout bytes, status) with status ok | timeout | overrun. The child is its own process group; the group is
    killed on a deadline, on an overrun, and ALWAYS at the end (a grandchild holding the pipe cannot outlive the call)."""
    p = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.PIPE if data is not None else subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True, pass_fds=pass_fds)
    buf, state = bytearray(), {"over": False}

    def kill():
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass

    def feed():
        try:
            p.stdin.write(data); p.stdin.close()
        except (BrokenPipeError, OSError, ValueError):
            pass

    def drain():
        while True:
            chunk = os.read(p.stdout.fileno(), 65536)
            if not chunk:
                return
            buf.extend(chunk)
            if len(buf) > cap:
                state["over"] = True; kill(); return

    threads = [threading.Thread(target=drain, daemon=True)]
    if data is not None:
        threads.append(threading.Thread(target=feed, daemon=True))
    for t in threads:
        t.start()
    status, rc = "ok", None
    try:
        rc = p.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        status = "timeout"
    kill()
    try:
        p.wait(timeout=10)
    except subprocess.TimeoutExpired:
        pass
    threads[0].join(timeout=10)
    if state["over"]:
        status = "overrun"
    try:
        p.stdout.close()
    except OSError:
        pass
    return rc, bytes(buf[:cap]), status


work = tempfile.mkdtemp(prefix="gb.")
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

    def toolchain_roots():
        roots = []
        if a.lang == "python":
            return roots   # grader_sandbox already allows the interpreter's own prefix
        if a.lang == "go":
            r = subprocess.run(["go", "env", "GOROOT"], env=ENV, capture_output=True, text=True)
            roots.append(r.stdout.strip())
        else:
            r = subprocess.run(["rustc", "--print", "sysroot"], env=ENV, capture_output=True, text=True)
            roots += [r.stdout.strip(), os.path.join(REAL_HOME, ".rustup"), os.path.join(REAL_HOME, ".cargo", "bin")]
        return [x for x in roots if x and os.path.exists(x)]

    def confined(tree):
        """-> (argv prefix, env) for a step that runs agent code, or None (fail closed)."""
        n[0] += 1
        e = dict(ENV)
        sb = grader_sandbox.sandbox_prefix(work, os.path.realpath(tree), "EVAL_IMPL_SANDBOX", ENV, allow_read=toolchain_roots(),
                                           deny_read=[os.path.realpath(a.task), os.path.realpath(a.workdir)],
                                           protect=[os.path.realpath(a.task), os.path.realpath(a.workdir)], tag="sbx%d-" % n[0])
        if sb == "fail":
            return None
        if sb:
            e.update(TMPDIR=sb[1], HOME=sb[2])
            if a.lang == "go":
                e.update(GOCACHE=os.path.join(sb[1], "gocache"), GOPATH=os.path.join(sb[2], "go"))
            elif a.lang == "rust":
                e.update(RUSTUP_HOME=os.path.join(REAL_HOME, ".rustup"), CARGO_HOME=os.path.join(sb[2], ".cargo"))
            prefix = sb[0]
        else:
            e["HOME"] = REAL_HOME; prefix = []
            if os.environ.get("TMPDIR"):
                e["TMPDIR"] = os.environ["TMPDIR"]
        if a.lang == "go":
            e.setdefault("GOCACHE", os.environ.get("GOCACHE") or os.path.join(REAL_HOME, ".cache", "go-build-eval"))
            e.update(GOFLAGS="-buildvcs=false", GOTOOLCHAIN="local", GOPROXY="off", CGO_ENABLED="0", GOSUMDB="off")
        elif a.lang == "rust":
            e.update(CARGO_TERM_COLOR="never", CARGO_NET_OFFLINE="true", RUST_BACKTRACE="0")
        else:
            e.update(PYTHONDONTWRITEBYTECODE="1", PYTHONHASHSEED="0")
        return prefix, e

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
    is_test = {"rust": lambda c: bool(re.search(r"(^|/)tests/", c)), "go": lambda c: c.endswith("_test.go"),
               "python": lambda c: bool(re.search(r"(^|/)tests?/", c)) or os.path.basename(c).startswith("test_")}[a.lang]
    checks["existing_tests_untouched"] = not any(c in base and is_test(c) for c in changed)

    def expected_tests():
        """the existing tests, named from the PRISTINE workdir (trusted): python unittest ids, rust fn names, go Test names."""
        import ast
        names = []
        for root, dirs, files in os.walk(a.workdir):
            dirs[:] = [d for d in dirs if d not in (".git", "target", "node_modules", "__pycache__")]
            for f in files:
                path = os.path.join(root, f); rel = os.path.relpath(path, a.workdir)
                src = open(path, encoding="utf-8", errors="replace").read() if f.endswith((".py", ".rs", ".go")) else ""
                if a.lang == "python" and f.endswith(".py") and rel.startswith("tests" + os.sep) and f.startswith("test"):
                    mod = rel[:-3].replace(os.sep, ".")
                    for c in [n for n in ast.parse(src).body if isinstance(n, ast.ClassDef)]:
                        names += ["%s.%s.%s" % (mod, c.name, m.name) for m in c.body if isinstance(m, ast.FunctionDef) and m.name.startswith("test")]
                elif a.lang == "rust" and f.endswith(".rs"):
                    names += re.findall(r"#\[test\]\s*(?:#\[[^\]]*\]\s*)*(?:async\s+)?fn\s+(\w+)", src)
                elif a.lang == "go" and f.endswith("_test.go"):
                    names += re.findall(r"(?m)^func (Test\w*)\(", src)
        return names

    def tests_green(tree_dir):
        """RESULT CHANNELS. python: a pipe fd the trusted runner (existing_runner.py) writes a nonce-carrying JSON verdict to; stdout is never read.
        go: `go test -json` events, matched against the fixture's own Test names. rust: `test <name> ... ok` lines matched against the
        fixture's #[test] names. RESIDUAL for go and rust (the toolchain gives no private channel on stable): an answer that KNOWS the
        fixture's test names can print the lines / events of a passing run, but it must also exit 0 with no failing test and with every known
        name reported, so it cannot also break the behaviour those tests pin without the real runner reporting that name as failed."""
        cf = confined(tree_dir)
        if cf is None:
            return False
        want = expected_tests()
        if not want:
            return False
        if a.lang == "python":
            nonce = os.urandom(16).hex()
            rfd, wfd = os.pipe()
            try:
                rc, so, status = run_capped(cf[0] + ["python3", "-B", "-c", RUNNER, str(wfd)], tree_dir, cf[1], data=(nonce + "\n").encode(),
                                            timeout=TEST_T, pass_fds=(wfd,))
            finally:
                os.close(wfd)
            os.set_blocking(rfd, False)
            try:
                raw = os.read(rfd, 1 << 20)
            except (BlockingIOError, OSError):
                raw = b""
            os.close(rfd)
            if rc != 0 or status != "ok":
                return False
            sums = []
            for line in raw.decode("utf-8", errors="replace").splitlines():
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                if isinstance(d, dict) and d.get("nonce") == nonce:
                    sums.append(d)
            if len(sums) != 1:
                return False   # no summary (os._exit / sys.exit before it) or a second one: fail closed
            d = sums[0]
            return (d.get("clean") is True and d.get("bad") == 0 and isinstance(d.get("ran"), int) and d["ran"] >= len(want)
                    and set(want) <= set(d.get("passed", [])))
        argv = cf[0] + {"rust": ["cargo", "test", "--offline", "--lib", "--tests"], "go": ["go", "test", "-count=1", "-json", "./..."]}[a.lang]
        rc, so, status = run_capped(argv, tree_dir, cf[1], timeout=TEST_T)
        if rc != 0 or status != "ok":
            return False
        txt = so.decode("utf-8", errors="replace")
        if a.lang == "rust":
            heads = re.findall(r"^running (\d+) tests?$", txt, re.M)
            res = re.findall(r"^test result: ok\. (\d+) passed; 0 failed;", txt, re.M)
            if not (len(heads) == len(res) and sum(map(int, res)) >= len(want) and not re.search(r"^test result: FAILED", txt, re.M)):
                return False
            oks = [m.split("::")[-1] for m in re.findall(r"^test (\S+) \.\.\. ok$", txt, re.M)]
            return len(oks) >= len(want) and all(oks.count(n) >= want.count(n) for n in set(want))
        started, passed, top = set(), set(), {}
        for line in txt.splitlines():
            try:
                ev = json.loads(line)
            except ValueError:
                return False
            if not isinstance(ev, dict):
                return False
            t = ev.get("Test")
            if ev.get("Action") == "fail":
                return False
            if t is not None:
                key = (ev.get("Package"), t)
                if ev.get("Action") == "run":
                    started.add(key)
                elif ev.get("Action") in ("pass", "skip"):
                    passed.add(key)
                    if ev.get("Action") == "pass" and "/" not in t:
                        top[t] = top.get(t, 0) + 1
        return bool(started) and started <= passed and all(top.get(n, 0) >= want.count(n) for n in set(want))

    gt, _ = fresh("g")
    checks["existing_tests_green"] = tests_green(gt)

    class WorkerFault(AssertionError):
        """the worker did not give one well-formed answer: the calling test fails."""

    def build_driver():
        ht, _ = fresh("h")
        hdir = os.path.join(a.task, a.hidden)
        if a.lang == "rust":
            src, dst = "driver.rs.in", os.path.join(ht, "src", "bin", "zz_hidden_driver.rs")
        elif a.lang == "python":
            src, dst = "driver.py.in", os.path.join(ht, "zzhidden", "main.py")   # own directory: sys.path[0] is zzhidden/, so the tree's root cannot shadow the stdlib
        else:
            src, dst = "driver.go.in", os.path.join(ht, "cmd", "zzhidden", "main.go")
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy(os.path.join(hdir, src), dst)
        cf = confined(ht)
        if cf is None:
            return None, None
        if a.lang == "python":
            return (cf[0], ["python3", "-B", dst], ht), cf[1]
        if a.lang == "rust":
            argv = cf[0] + ["cargo", "build", "--offline", "--bin", "zz_hidden_driver"]
            binp = os.path.join(ht, "target", "debug", "zz_hidden_driver")
        else:
            binp = os.path.join(ht, "zz_hidden_driver")
            argv = cf[0] + ["go", "build", "-o", binp, "./cmd/zzhidden"]
        rc, _, status = run_capped(argv, ht, cf[1], timeout=BUILD_T)
        if rc != 0 or status != "ok" or not os.path.isfile(binp):
            return None, None
        return (cf[0], [binp], ht), cf[1]

    def make_call(drv, env):
        prefix, binp, ht = drv

        def call(op, **kw):
            argv = prefix + binp + [op] + ["%s=%s" % (k, ",".join(map(str, v)) if isinstance(v, (list, tuple)) else v) for k, v in kw.items()]
            rc, so, status = run_capped(argv, ht, env, timeout=CALL_T)
            if status != "ok":
                raise WorkerFault("worker %s" % status)
            if rc != 0:
                raise WorkerFault("worker exit status %s" % rc)
            if so.count(b"\n") != 1 or not so.endswith(b"\n"):
                raise WorkerFault("worker stdout is not exactly one line")
            try:
                d = json.loads(so.decode("utf-8"), parse_constant=lambda c: (_ for _ in ()).throw(ValueError(c)))
            except ValueError:
                raise WorkerFault("worker answer is not JSON")
            if type(d) is dict and sorted(d) == ["ok", "result"] and d["ok"] is True:
                return d["result"]
            raise WorkerFault("worker raised or answered in a wrong shape")
        return call

    harness = types.ModuleType("harness")
    sys.modules["harness"] = harness

    def run_hidden(path, name, call, want):
        """the module's assertions run in THIS process; only `call` reaches the agent's code, one worker process per call."""
        harness.call = call
        spec = importlib.util.spec_from_file_location("hidden_mod_" + name, path)
        mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
        res = unittest.TextTestRunner(stream=open(os.devnull, "w"), verbosity=0).run(unittest.defaultTestLoader.loadTestsFromModule(mod))
        return res.wasSuccessful() and res.testsRun == want

    hdir = os.path.join(a.task, a.hidden)
    mods = sorted(f for f in os.listdir(hdir) if f.startswith("test_") and f.endswith(".py"))
    drv, env = build_driver()
    for mod in mods:
        src = open(os.path.join(hdir, mod), encoding="utf-8").read()
        want = len(re.findall(r"(?m)^\s+def test_", src))
        checks["hidden_" + mod[5:-3]] = False if drv is None or want == 0 else run_hidden(os.path.join(hdir, mod), mod[5:-3], make_call(drv, env), want)
    out(checks, {"changed": changed})
except subprocess.TimeoutExpired:
    print("grade: timeout", file=sys.stderr); sys.exit(2)
except Exception as e:
    print("grade: %r" % e, file=sys.stderr); sys.exit(2)
finally:
    shutil.rmtree(work, ignore_errors=True)
