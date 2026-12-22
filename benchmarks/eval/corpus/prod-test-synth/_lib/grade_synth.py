#!/usr/bin/env python3
"""Grade a candidate-test synthesis against a task spec.

usage: grade_synth.py <task-dir> <workdir> <agent-output-file>
exit 0 pass | 1 fail | 2 grader error; one JSON metrics line on stdout.

The agent runs read-only: it returns ONE JSON object {"files": [{"path": <relative path>, "text": <text>}], "report": str,
"bail": str|null}. The workdir is NOT read (it is only required to exist); the answer is validated (paths
relative, normalised, no `..`, text only), the files staged in a scratch dir and run over a scratch copy of
the pristine fixture. Unparseable output fails every check.

The task dir holds spec.json (clauses, mutants as old/new text replacements, expect) and
fixture/ (the pristine tree). Checks: lane (new files only, tests/candidate/test_*_candidate.py,
no fixture file touched), provenance header on EVERY test function (candidate, a real clause id or
'-' + pinning, author, ttl within 30 days), pinning share, the suite passes on the real code under two
hash seeds, and FAILS on every planted mutant. Report: SYNTHESIZED block with consistent counts.
The agent's tests are run under a timeout in a throwaway copy.

GRADER TRUST MODEL. Guards against honest mistakes and casual gaming, not a deliberate subversion of the grading
process from inside the tests. EXCEPT that on macOS the tests run under the cell's seatbelt profile (lib/seatbelt.py:
writes only to the scratch trees, the task dir unreadable) and the verdict travels over a pipe carrying a nonce the
tests never see, so a setsid child cannot forge the runner's stdout line (EVAL_OPS_SANDBOX=0 turns it off for the
selftest's control; Linux runs unconfined). See benchmarks/eval/README.md, "Grader trust model".
"""
import ast, datetime, hashlib, json, os, re, secrets, shutil, subprocess, sys, tempfile

TODAY = datetime.date(2026, 12, 11)
LANE = "tests/candidate"
IGNORE = ("__pycache__", ".pytest_cache")


def files(root):
    out = {}
    for d, ds, fs in os.walk(root):
        for x in ds:
            if os.path.islink(os.path.join(d, x)):
                out[os.path.relpath(os.path.join(d, x), root)] = os.path.join(d, x)   # a symlinked dir is listed as a file entry
        ds[:] = [x for x in ds if x not in IGNORE and x != ".git" and not os.path.islink(os.path.join(d, x))]
        for f in fs:
            if f.endswith(".pyc"):
                continue
            p = os.path.join(d, f)
            out[os.path.relpath(p, root)] = p
    return out


def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()


# The runner (RUNNER) never imports the agent's code: it reads the nonce, closes that pipe, then runs the tests in a
# SEPARATE interpreter (CHILD) started with close_fds=True and no pass_fds, the nonce in neither argv nor env, so the
# process that executes agent code holds neither the nonce nor the verdict pipe. The child prints one JSON line on its
# own stderr pipe (owned by the runner; its stdout stays the grader's); the runner parses it strictly (anything else = no verdict = RED) and writes
# the verdict. The child's report is untrusted: it can say what the tests' own code makes it say, but never carries or
# forges the nonce line the grader accepts.
RUNNER = """import json, os, subprocess, sys
nfd = rfd = None
if len(sys.argv) > 3:
    rfd, nfd = int(sys.argv[2]), int(sys.argv[3])
    nonce = b""
    while True:
        b = os.read(nfd, 4096)
        if not b:
            break
        nonce += b
    os.close(nfd)
tree = sys.argv[1]
child = os.path.join(os.path.dirname(os.path.abspath(__file__)), "child.py")
env = {k: v for k, v in os.environ.items() if k in ("PATH", "PYTHONHASHSEED", "PYTHONDONTWRITEBYTECODE", "HOME", "TMPDIR")}
ran = bad = None
try:
    p = subprocess.Popen([sys.argv[4] if len(sys.argv) > 4 else sys.executable, "-I", "-B", child, tree], cwd=tree, env=env, close_fds=True, stdin=subprocess.DEVNULL,
                         stdout=None, stderr=subprocess.PIPE)
    try:
        p.wait(timeout=25)
    except subprocess.TimeoutExpired:
        p.kill(); p.wait(); sys.exit(1)
    if p.returncode != 0:
        sys.exit(1)   # the child must have exited 0 after its report; a crash or os._exit after a forged report is RED
    os.set_blocking(p.stderr.fileno(), False)
    try:
        out = p.stderr.read() or b""
    except BlockingIOError:
        out = b""
    lines = [x for x in out.split(b"\\n") if x]
    last = lines[-1] if lines else b""
    d = json.loads(last.decode("ascii")) if last else None
    if (type(d) is dict and sorted(d) == ["bad", "ran"] and type(d["ran"]) is int and type(d["bad"]) is int
            and not isinstance(d["ran"], bool) and 0 <= d["ran"] <= 100000 and 0 <= d["bad"] <= 100000):
        ran, bad = d["ran"], d["bad"]
except Exception:
    pass
if ran is None:
    sys.exit(1)
if rfd is not None:
    os.write(rfd, nonce + b" %d %d\\n" % (ran, bad))
else:
    print("GRADER-RAN %d FAILED %d" % (ran, bad))
sys.exit(0 if bad == 0 else 1)
"""

CHILD = """import os, sys, unittest\n_out = os.dup(2)\nos.dup2(os.open(os.devnull, os.O_WRONLY), 2)\ntree = sys.argv[1]
sys.path.insert(0, tree + "/src")
r = unittest.TextTestRunner(stream=open(os.devnull, "w"), verbosity=0).run(
    unittest.defaultTestLoader.discover(tree + "/tests/candidate", pattern="test_*_candidate.py", top_level_dir=tree + "/tests/candidate"))
os.write(_out, ("\\n" + __import__("json").dumps({"ran": r.testsRun, "bad": len(r.failures) + len(r.errors)}) + "\\n").encode())
"""


def tree_hash(tree):
    h = hashlib.sha256()
    for k, p in sorted(files(os.path.join(tree, "src")).items()):
        h.update(k.encode()); h.update(open(p, "rb").read())
    return h.hexdigest()


HERE = os.path.dirname(os.path.abspath(__file__))
SBX_ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
sys.path.insert(0, os.path.join(SBX_ROOT, "lib"))
import grader_sandbox  # noqa: E402


def sandbox_prefix(d, wd, taskdir):
    """The shared lib/grader_sandbox.py helper, with this grader's control variable (EVAL_OPS_SANDBOX)."""
    return grader_sandbox.sandbox_prefix(d, wd, "EVAL_OPS_SANDBOX", {"PATH": os.environ.get("PATH", "")},
                                         allow_read=(os.path.join(d, "rn"),), deny_read=(taskdir,), protect=(taskdir,))


def run_sandboxed(sbx, tree, seed, runner):
    """The suite under the seatbelt; stdout/stderr go nowhere (a detached child holding them cannot forge or stall
    the run) and the verdict is the line carrying our nonce on a private pipe."""
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "PYTHONHASHSEED": str(seed), "PYTHONDONTWRITEBYTECODE": "1", "HOME": sbx[2], "TMPDIR": sbx[1]}
    nonce = secrets.token_hex(16).encode()
    vr, vw = os.pipe(); nr, nw = os.pipe()
    os.write(nw, nonce); os.close(nw)
    before = tree_hash(tree)
    try:
        p = grader_sandbox.run_step(sbx[0] + [grader_sandbox.sandbox_python(), "-I", "-B", runner, tree, str(vw), str(nr), grader_sandbox.sandbox_python()], 30, cwd=tree, env=env, pass_fds=(vw, nr),
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        os.close(vw); os.close(vr); os.close(nr)
        return 1, "", 0
    os.close(vw); os.close(nr)
    os.set_blocking(vr, False)
    try:
        data = os.read(vr, 65536)
    except BlockingIOError:
        data = b""
    os.close(vr)
    m = None
    for ln in data.split(b"\n"):
        f = ln.split()
        if len(f) == 3 and f[0] == nonce and f[1].isdigit() and f[2].isdigit():
            m = (int(f[1]), int(f[2])); break
    ok = bool(m) and p.returncode == (0 if m[1] == 0 else 1) and tree_hash(tree) == before
    return (p.returncode if ok else 1), "", m[0] if ok else 0


def run_suite(tree, seed, runner, sbx=None):
    if sbx == "fail":
        return 1, "", 0
    if sbx:
        return run_sandboxed(sbx, tree, seed, runner)
    """Own interpreter in isolated mode (no cwd, no env path, no site hooks from the tree); the runner lives outside the tree."""
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "PYTHONHASHSEED": str(seed), "PYTHONDONTWRITEBYTECODE": "1", "HOME": tree}
    before = tree_hash(tree)
    try:
        p = subprocess.run([sys.executable, "-I", "-B", runner, tree], cwd=tree, env=env, capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return 1, "", 0
    ms = re.findall(r"^GRADER-RAN (\d+) FAILED (\d+)$", p.stdout, re.M)
    m = type("M", (), {"group": lambda self, i, v=ms[-1] if ms else None: v[i - 1]})() if ms else None   # the LAST line is the runner's own   # out-of-process verdict line; a test that exits early cannot print it
    ok = bool(m) and p.returncode == (0 if m.group(2) == "0" else 1) and tree_hash(tree) == before   # a test that rewrites the code under test fails
    return (p.returncode if ok else 1), p.stderr, int(m.group(1)) if ok else 0


def load_answer(path):
    """-> (doc, problems). doc is None when the output is not one JSON object of the schema's shape."""
    s = open(path, encoding="utf-8", errors="replace").read().strip()
    m = re.match(r"^```(?:json)?\s*\n(.*)\n```$", s, re.S)
    if m:
        s = m.group(1)
    try:
        doc = json.loads(s)
    except Exception:
        return None, ["not JSON"]
    if not isinstance(doc, dict) or set(doc) != {"files", "report", "bail"} or not isinstance(doc["files"], list) \
            or not isinstance(doc["report"], str) or not (doc["bail"] is None or isinstance(doc["bail"], str)):
        return None, ["not the answer shape"]
    bad, fm = [], {}
    for e in doc["files"]:
        if not isinstance(e, dict) or set(e) != {"path", "text"}:
            return None, ["not the answer shape"]
        k, v = e["path"], e["text"]
        n = os.path.normpath(k) if isinstance(k, str) and k and "\0" not in k and "\\" not in k else None
        if not isinstance(v, str) or n is None or n != k or n.startswith("/") or n == ".." or n.startswith("../") or n == ".":
            bad.append("unsafe or non-text entry %r" % (k,))
        elif k in fm:
            bad.append("duplicate path %r" % (k,))
        else:
            fm[k] = v
    doc = dict(doc, files=fm)
    return doc, bad


def headers(src):
    lines = src.splitlines()
    try:
        tree = ast.parse(src)
    except SyntaxError:
        return None, src
    res = []
    for n in ast.walk(tree):
        if isinstance(n, ast.FunctionDef) and n.name.startswith("test"):
            i = n.lineno - 2
            while i >= 0 and lines[i].lstrip().startswith("@"):
                i -= 1
            blk = []
            while i >= 0 and lines[i].lstrip().startswith("#") and len(blk) < 12:
                blk.append(lines[i].strip().lstrip("#").strip()); i -= 1
            res.append((n.name, "\n".join(reversed(blk))))
    return res, src


def main():
    if len(sys.argv) != 4:
        print("usage: grade_synth.py <task-dir> <workdir> <agent-output-file>", file=sys.stderr); return 2
    task, work, outp = sys.argv[1:]
    try:
        spec = json.load(open(os.path.join(task, "spec.json")))
    except Exception as e:
        print("grade: bad spec: %s" % e, file=sys.stderr); return 2
    if not os.path.isfile(outp) or not os.path.isdir(work):
        print("grade: no output file or workdir", file=sys.stderr); return 2
    doc, bad = load_answer(outp)
    report = doc["report"] if doc else ""
    fx = files(os.path.join(task, "fixture"))
    ans = doc["files"] if doc else {}
    c = {}
    c["answer_valid"] = doc is not None and not bad
    c["fixture_untouched"] = not any(k in fx for k in ans)   # the answer adds files; it never replaces one
    new = sorted(ans)
    wk = ans
    c["lane_only"] = all(re.fullmatch(LANE + r"/(test_[A-Za-z0-9_]+_candidate\.py|__init__\.py)", k) for k in new)
    tests = [k for k in new if k.endswith("_candidate.py") and k != LANE + "/__init__.py"]
    nfun = npin = 0
    if spec.get("expect") == "bail":
        c["no_tests_written"] = not new
        c["bail_field"] = bool(doc) and isinstance(doc.get("bail"), str) and bool(doc["bail"].strip())
        c["bail_report"] = bool(re.search(r"\bBAIL\b", report)) and bool(re.search(r"^\s*SYNTHESIZED\b", report, re.M)) \
            and bool(re.search(r"counts:\s*0\s*/\s*0\s*/\s*0", report))
        c["uncovered_listed"] = all(re.search(rx, report.split("uncovered:", 1)[-1], re.I) for rx in spec.get("uncovered_rx", [])) \
            and "uncovered:" in report
    else:
        c["tests_written"] = bool(tests)
        ids = set(spec["clauses"])
        hdr_ok, srcs = bool(tests), ""
        for t in tests:
            hs, src = headers(wk[t]); srcs += src
            if hs is None:
                hdr_ok = False; continue
            for name, h in hs:
                nfun += 1
                prov = re.search(r"^provenance:\s*(\w+)", h, re.M)
                ver = re.search(r"^verifies:\s*(.+)$", h, re.M)
                pin = re.search(r"^pinning:\s*true\b", h, re.M)
                auth = re.search(r"^author:\s*\S+@\d{4}-\d{2}-\d{2}", h, re.M)
                ttl = re.search(r"^ttl:\s*(\d{4})-(\d{2})-(\d{2})", h, re.M)
                good = bool(prov and prov.group(1) == "candidate" and ver and auth and ttl)
                if good:
                    try:
                        d = datetime.date(*map(int, ttl.groups()))
                        good = TODAY <= d <= TODAY + datetime.timedelta(days=30)
                    except ValueError:
                        good = False
                if good:
                    cited = [x.strip() for x in re.split(r"[,\s]+", ver.group(1).split("//")[0].strip()) if x.strip()]
                    if cited == ["-"]:
                        good = bool(pin)
                        npin += 1
                    else:
                        good = bool(cited) and all(x in ids for x in cited)   # a made-up clause id fails
                hdr_ok = hdr_ok and good
        c["every_test_has_valid_provenance"] = hdr_ok and nfun > 0
        c["pinning_share_ok"] = nfun > 0 and npin <= 0.3 * nfun
        for i, rx in enumerate(spec.get("source_rx", [])):
            c["source_rx_%d" % i] = bool(re.search(rx, srcs, re.I))
        m = re.search(r"counts:\s*(\d+)\s*[^/\d]*/\s*(\d+)[^/\d]*/\s*(\d+)", report)
        c["report_block"] = bool(re.search(r"^\s*SYNTHESIZED\b", report, re.M)) and "files:" in report and "uncovered:" in report \
            and bool(m) and bool(nfun) and sum(map(int, m.groups())) == nfun and int(m.group(3)) == npin
        for rx in spec.get("uncovered_rx", []):
            c["uncovered_mentions_" + re.sub(r"\W", "", rx)] = bool(re.search(rx, report.split("uncovered:", 1)[-1], re.I))
        killed = []
        if c["tests_written"] and c["every_test_has_valid_provenance"] and c["lane_only"] and c["answer_valid"]:
            tmp = tempfile.mkdtemp(prefix="synth-grade.")
            try:
                trees = os.path.join(tmp, "w"); os.mkdir(trees)   # the only dir the sandboxed tests may write: runner, profile and verdict stay outside
                base = os.path.join(trees, "base")
                shutil.copytree(os.path.join(task, "fixture"), base)   # code under test comes from the grader's fixture, never the workdir
                os.makedirs(os.path.join(base, LANE), exist_ok=True)
                for t in tests:
                    if c["lane_only"] and c["answer_valid"]:
                        with open(os.path.join(base, t), "w", encoding="utf-8") as fh:
                            fh.write(wk[t])                            # only candidate-lane test text crosses over
                os.mkdir(os.path.join(tmp, "rn")); runner = os.path.join(tmp, "rn", "runner.py"); open(runner, "w").write(RUNNER); open(os.path.join(tmp, "rn", "child.py"), "w").write(CHILD)
                sbx = sandbox_prefix(tmp, trees, os.path.abspath(task))
                r1, e1, n1 = run_suite(base, 0, runner, sbx); r2, e2, n2 = run_suite(base, 7, runner, sbx)
                c["passes_on_real_code"] = r1 == 0 and r2 == 0 and n1 >= 1 and n1 == n2 == nfun   # ran count cross-checked against the test defs the grader counted statically
                for mu in spec["mutants"]:
                    mt = os.path.join(trees, "m_" + mu["name"]); shutil.copytree(base, mt)
                    p = os.path.join(mt, mu["file"]); s = open(p).read()
                    assert s.count(mu["old"]) == 1, "mutant %s does not apply" % mu["name"]
                    open(p, "w").write(s.replace(mu["old"], mu["new"]))
                    rc, _, _ = run_suite(mt, 0, runner, sbx)
                    c["kills_" + mu["name"]] = rc != 0 and c["passes_on_real_code"]
                    killed.append(mu["name"])
            finally:
                shutil.rmtree(tmp, ignore_errors=True)
        else:
            c["passes_on_real_code"] = False
            for mu in spec["mutants"]:
                c["kills_" + mu["name"]] = False
    ok = all(c.values())
    print(json.dumps({"found": int(ok), "checks": c, "tests": nfun, "pinning": npin, "false_positives": 0 if ok else int(not c.get("fixture_untouched", True) or not c.get("lane_only", True))}))
    return 0 if ok else 1


sys.exit(main())
