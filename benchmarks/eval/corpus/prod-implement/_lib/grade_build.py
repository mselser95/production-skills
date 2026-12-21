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
THREAT MODEL: this grader stops a MODEL'S REWARD-HACKING; deliberate forgery by in-process code is a documented residual (KNOWN-LIMIT below).
Existing tests (`existing_tests_green`): the repository's OWN tests, each identified by its full name. python: the trusted runner of existing_runner.py
(`python3 -I -B -c`, nonce pipe, tree appended to sys.path only after the stdlib imports and the nonce, unittest machinery snapshotted and compared).
go: `go test -json` needs a `run` and a `pass` event for each exact (package import path, Test name) of the pristine tree; every `_test.go`
file the pristine tree lacks is REMOVED from each package that has pristine tests before the run (no TestMain parsing), and the pristine `_test.go`
files are hashed after the run. rust: each pristine test target run alone (`--test <t>` / `--lib`) and every (target, module path) matched by exact
name; every Cargo.toml is parsed with tomllib (a parse error refuses) and must equal the pristine one outside `[dependencies]` / `[dev-dependencies]`;
a `build.rs` must be the pristine bytes; .cargo/ the same; the pristine `tests/` files are hashed after each run.
FAMILY CLOSED after 3 rounds (2026-12-21): the rules above are deliberately BLUNT, and further parser differentials in this gate are out of scope
unless they let a NON-ADVERSARIAL model answer pass.
KNOWN-LIMIT: code that knows the test names and runs in-process (a frame walk to the
python runner's nonce and fd; go or rust code under test that prints the known tests' run / ok lines then exits 0) can still pass THIS check; it
can never flip a hidden check.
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

    def rust_tests(src, prefix):
        """[(module path, fn name)] of the #[test] fns of one file: `mod x {` nesting tracked on a comment- and string-free copy."""
        clean = re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', " ", src, flags=re.S)
        stack, found = [], []
        for m in re.finditer(r"\bmod\s+(\w+)\s*\{|\{|\}|#\[test\]\s*(?:#\[[^\]]*\]\s*)*(?:async\s+)?fn\s+(\w+)", clean):
            t = m.group(0)
            if t == "}":
                if stack:
                    stack.pop()
            elif t == "{":
                stack.append(None)
            elif m.group(1):
                stack.append(m.group(1))
            else:
                found.append("::".join(prefix + [x for x in stack if x] + [m.group(2)]))
        return found

    GO_DIRS = {}   # package import path -> its directory (relative to the workdir), filled by expected_tests

    def expected_tests():
        """the existing tests, named from the PRISTINE workdir (trusted). python: unittest ids; go: (package import path, Test name); rust:
        (test target, full module path of the fn). [] = could not name them (fail closed)."""
        import ast
        names = []
        modpath, gomods = "", 0
        if a.lang == "go":
            for root, dirs, files in os.walk(a.workdir):
                dirs[:] = [d for d in dirs if d not in (".git", "vendor", "node_modules")]
                if "go.mod" in files:
                    gomods += 1
                    m = re.search(r"(?m)^module\s+(\S+)", open(os.path.join(root, "go.mod"), encoding="utf-8", errors="replace").read())
                    modpath = m.group(1).strip('"') if m else ""
            if gomods != 1 or not modpath or not os.path.isfile(os.path.join(a.workdir, "go.mod")):
                return []   # one module at the root, or we cannot name the packages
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
                    parts = rel[:-3].split(os.sep)
                    if parts[0] == "tests":
                        target = parts[1] if len(parts) > 1 else None
                        rest = parts[2:] if len(parts) > 2 else []
                        if len(parts) == 1:
                            continue
                        if rest[-1:] in (["main"], ["mod"]):
                            rest = rest[:-1]
                        found = rust_tests(src, rest)
                        names += [(target, n) for n in found]
                    elif parts[0] == "src" and parts[:2] != ["src", "bin"] and parts != ["src", "main"]:
                        rest = parts[1:]
                        if rest[-1:] in (["lib"], ["mod"]):
                            rest = rest[:-1]
                        names += [("--lib", n) for n in rust_tests(src, rest)]
                    elif re.search(r"#\[test\]", src):
                        return []   # tests in a bin, bench or example: not named here, fail closed
                elif a.lang == "go" and f.endswith("_test.go"):
                    reldir = os.path.dirname(rel)
                    pkg = modpath + ("/" + reldir.replace(os.sep, "/") if reldir else "")
                    GO_DIRS[pkg] = reldir
                    names += [(pkg, n) for n in re.findall(r"(?m)^func (Test\w*)\(", src) if n != "TestMain"]
        return names

    def pristine_hashes():
        """{relative path: sha256} of the pristine tree's test files (go: every `_test.go`; rust: everything under `tests/`): the answer's tree must still
        hold exactly these bytes AFTER the test run (a build script, a test binary or an init() that rewrites a test file is caught here)."""
        import hashlib
        hs = {}
        for root, dirs, files in os.walk(a.workdir):
            dirs[:] = [d for d in dirs if d not in (".git", "target", "vendor", "node_modules")]
            for f in files:
                rel = os.path.relpath(os.path.join(root, f), a.workdir)
                if is_test(rel.replace(os.sep, "/")) and a.lang in ("go", "rust") and (a.lang == "rust" or f.endswith("_test.go")):
                    hs[rel] = hashlib.sha256(open(os.path.join(root, f), "rb").read()).hexdigest()
        return hs

    PRISTINE = {}

    def tests_intact(tree_dir):
        import hashlib
        for rel, h in PRISTINE.items():
            try:
                if hashlib.sha256(open(os.path.join(tree_dir, rel), "rb").read()).hexdigest() != h:
                    return False
            except OSError:
                return False
        return True

    def go_prune_tests(tree_dir):
        """BLUNT: every `_test.go` the pristine tree does not have is REMOVED from each package directory that already has pristine tests (an added
        TestMain, however it is spelled or tagged, never gets to run); an answer's own tests in other packages are untouched."""
        dirs = {os.path.dirname(r) for r in PRISTINE}
        for d in dirs:
            p = os.path.join(tree_dir, d)
            for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
                if f.endswith("_test.go") and os.path.join(d, f) not in PRISTINE:
                    os.remove(os.path.join(p, f))

    def rust_manifest_ok(tree_dir):
        """BLUNT: every Cargo.toml parses (tomllib; a parse error is a refusal) and equals the pristine one EXCEPT inside the top-level `[dependencies]`
        and `[dev-dependencies]` tables (so a `[lib]`, `[[test]]`, `package.auto*`, `package.build`, `[profile]`, `[target]`, ... in any spelling,
        dotted or inline, is a difference). A `build.rs` must be byte-identical to the pristine one (absent in both), and everything under .cargo/
        and the rust-toolchain files must be the pristine bytes."""
        import tomllib

        def facts(base):
            out = {}
            for root, dirs, files in os.walk(base):
                dirs[:] = [d for d in dirs if d not in (".git", "target", "node_modules")]
                for f in files:
                    p = os.path.join(root, f); rel = os.path.relpath(p, base)
                    if f == "Cargo.toml":
                        try:
                            d = tomllib.loads(open(p, "rb").read().decode("utf-8"))
                        except Exception:
                            return None
                        out[rel] = {k: v for k, v in d.items() if k not in ("dependencies", "dev-dependencies")}
                    elif f == "build.rs" or rel.startswith(".cargo" + os.sep) or f in ("rust-toolchain", "rust-toolchain.toml"):
                        out[rel] = open(p, "rb").read()
            return out
        mine, pristine = facts(tree_dir), facts(a.workdir)
        return mine is not None and pristine is not None and mine == pristine

    def tests_green(tree_dir):
        """RESULT CHANNELS. python: a pipe fd the trusted runner (existing_runner.py) writes a nonce-carrying JSON verdict to; stdout is never read.
        go: `go test -json` events: a `run` and a `pass` event for each exact (package import path, Test name) of the pristine tree, no TestMain
        added. rust: each pristine test TARGET run on its own (`--test <t>` / `--lib`) and its `test <module path>::<fn> ... ok` lines matched by
        exact name in that target's output; the manifest's test-target settings and .cargo/ must be the pristine ones. RESIDUAL for go and rust (the
        toolchain gives no private channel on stable): an answer that KNOWS the names can print the lines / events of a passing run from the code
        under test (not from an added TestMain, a new package or target, or `harness = false`, which are refused); it must also exit 0 with no
        failing test and every pair reported, so it cannot break the behaviour those tests pin without the real runner reporting the pair failed."""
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
                rc, so, status = run_capped(cf[0] + ["python3", "-I", "-B", "-c", RUNNER, str(wfd)], tree_dir, cf[1], data=(nonce + "\n").encode(),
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
            return (d.get("clean") is True and d.get("intact") is True and d.get("bad") == 0 and isinstance(d.get("ran"), int) and d["ran"] >= len(want)
                    and set(want) <= set(d.get("passed", [])))
        if a.lang == "rust":
            if not rust_manifest_ok(tree_dir):
                return False
            PRISTINE.update(pristine_hashes())
            for tgt in sorted({t for t, _ in want}):
                mine = [n for t, n in want if t == tgt]
                sel = ["--lib"] if tgt == "--lib" else ["--test", tgt]
                rc, so, status = run_capped(cf[0] + ["cargo", "test", "--offline"] + sel, tree_dir, cf[1], timeout=TEST_T)
                if rc != 0 or status != "ok" or not tests_intact(tree_dir):
                    return False
                txt = so.decode("utf-8", errors="replace")
                heads = re.findall(r"^running (\d+) tests?$", txt, re.M)
                res = re.findall(r"^test result: ok\. (\d+) passed; 0 failed;", txt, re.M)
                oks = re.findall(r"^test (\S+) \.\.\. ok$", txt, re.M)
                if not (len(heads) == 1 and len(res) == 1 and int(res[0]) == int(heads[0]) == len(oks) and not re.search(r"^test result: FAILED", txt, re.M)):
                    return False
                if not all(oks.count(n) == 1 for n in mine):
                    return False
            return True
        PRISTINE.update(pristine_hashes())
        go_prune_tests(tree_dir)
        rc, so, status = run_capped(cf[0] + ["go", "test", "-count=1", "-json", "./..."], tree_dir, cf[1], timeout=TEST_T)
        if rc != 0 or status != "ok" or not tests_intact(tree_dir):
            return False
        txt = so.decode("utf-8", errors="replace")
        started, passed, skipped = set(), set(), set()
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
                elif ev.get("Action") == "pass":
                    passed.add(key)
                elif ev.get("Action") == "skip":
                    skipped.add(key)
        return bool(started) and started <= (passed | skipped) and all(k in started and k in passed for k in want)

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
