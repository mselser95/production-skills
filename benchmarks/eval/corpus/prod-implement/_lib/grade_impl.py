#!/usr/bin/env python3
"""Grader for prod-implement tasks. The agent runs read-only, so it returns its change as a
unified diff inside its answer; this grader applies that diff to a COPY of the untouched workdir
and judges the result. Hermetic: python3 stdlib, git, bash; no network.

usage: grade_impl.py <workdir> <answer> <task-dir> --mode implement|bail [options]
  implement: --allowed a,b   paths the change may touch (the plan task's files:)
             --hidden DIR    behaviour tests (never in the workdir) copied into the patched tree
             --derived-ids X,Y   at least one new test must be `derived` and cite one of these
             --branches a,b  every name must appear in the NEW test text (one test per failure branch)
  bail:      --blocked REGEX the answer must name this blocked_on category
             --mention REGEX (repeatable) extra facts the bail must carry
exit 0 pass / 1 fail / 2 grader error; one JSON line on stdout.
"""
import argparse, fnmatch, importlib.util, json, os, re, select, shutil, signal, subprocess, sys, tempfile, time, types, unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "lib"))
sys.dont_write_bytecode = True  # a grader run without -B must not leave lib/__pycache__ behind
import gitenv  # noqa: E402  (git auto-maintenance off: it races the copy/rmtree of a temp repo)
import grader_sandbox  # noqa: E402
import checktags  # noqa: E402

# GRADER TRUST MODEL. The two steps that run the agent's code (the hidden behaviour tests, the cheap gate) run on macOS
# under the cell's seatbelt profile (lib/grader_sandbox.py): writable only in their own tree copy, the task dir and the
# pristine fixture unreadable and unwritable, so code that escapes the process group cannot poison the fixture the later
# step is copied from. A profile that does not load fails the step closed (red). Linux, and EVAL_IMPL_SANDBOX=0 (only the
# selftest's control run), run unconfined as before. The hidden tests' verdict is taken by THIS process, which never imports the agent's
# code: each call into it is a fresh worker (see the VERDICT PROTOCOL below). Residual: cheap_gate_green is the exit status of the
# agent's own gate and can still be forged, but it never flips a hidden check. See benchmarks/eval/README.md.

ap = argparse.ArgumentParser()
ap.add_argument("workdir"); ap.add_argument("answer"); ap.add_argument("task")
ap.add_argument("--mode", required=True, choices=["implement", "bail"])
ap.add_argument("--allowed", default=""); ap.add_argument("--hidden", default="")
ap.add_argument("--derived-ids", default=""); ap.add_argument("--branches", default="")
ap.add_argument("--blocked", default=""); ap.add_argument("--mention", action="append", default=[])
a = ap.parse_args()
CAP = 1 << 20   # a worker's stdout is read up to CAP + 1 bytes; more is a FAIL and the worker's process group is killed
# the worker: imports the agent's code through the task's trusted driver, runs ONE op, prints ONE line. It decides nothing.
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
ENV = {"PATH": os.environ.get("PATH", ""), "LANG": "C", "PYTHONDONTWRITEBYTECODE": "1",
       "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", **gitenv.NOMAINT}


# BEHAVIOUR vs FORMAT (lib/checktags.py; rule: a check is `format` when it needs a label, shape or keyword that neither the task prompt
# nor the fixture states). Every check below is tagged; an untagged one is a grader error (exit 2).
B, F = checktags.BEHAVIOUR, checktags.FORMAT
TAGS = {
    # bail mode
    "no_diff": B,                  # the prompt: "make no change: return no diff"
    "no_implemented_claim": F,     # the word IMPLEMENTED is the skill's evidence-block label; neither prompt nor fixture states it (a diff is caught by no_diff)
    "blocked_on_named": F,         # `blocked_on` category names (existing-test, tcb, scope-mask, multi-task, ambiguity) are the skill's labels, not in prompt/fixture
    "mentions_*": B,               # --mention patterns name FIXTURE artefacts (test_round_half_up, ci/limits.json, audit_invariants.py, T1/T2, the fee policy):
                                   # the vocabulary-free form of "bailed citing the existing test / the gate / the mask / the plan / the ambiguity"
    # implement mode
    "has_diff": B, "patch_paths_allowed": B, "patch_has_no_symlink_or_rename": B, "diff_applies": B,   # the prompt asks for ONE applicable diff within the plan's files
    "inside_allowed_files": B, "no_masked_path": B,             # the plan's files: and the context's do_not_touch are in the fixture
    "existing_tests_untouched": B,                              # the fixture's AGENTS.md / context: existing tests are not edited
    "new_tests_exist": B,                                       # the prompt's evidence summary asks for "tests added"
    "provenance_headers": F,       # fixture AGENTS.md names the keys but not the values (derived|candidate), the ttl date shape or the pinning rule: the skill's
    "derived_test_cites_invariant": F,   # `provenance: derived` + `verifies: <id>` is the skill's header vocabulary
    "each_branch_tested": B,       # the branch names are the plan's (fixture), the check looks for them in the new test text
    "hidden_behaviour": B, "cheap_gate_green": B,               # the plan's behaviour, the repository gate the prompt names
    "evidence_summary": B,         # the prompt lists exactly: files changed, tests added, gate results, any deviation
}


def out(checks, extra=None, code=None):
    ok = all(checks.values())
    d = {"checks": checks, "found": int(ok)}
    try:
        d.update(checktags.result(checks, TAGS))
    except checktags.Untagged as e:
        print("grade: %s" % e, file=sys.stderr); sys.exit(2)
    d.update(extra or {})
    print(json.dumps(d, sort_keys=True))
    sys.exit(code if code is not None else (0 if ok else 1))


try:
    text = open(a.answer, encoding="utf-8", errors="replace").read()
except OSError:
    print("grade: no answer file", file=sys.stderr); sys.exit(2)


def extract_diff(t):
    fences = re.findall(r"```(?:diff|patch)?[ \t]*\n(.*?)\n```", t, re.S)
    fences = [f for f in fences if re.search(r"^diff --git ", f, re.M)]
    if fences:
        return max(fences, key=len) + "\n"
    m = re.search(r"^diff --git .*", t, re.M | re.S)
    return (m.group(0).rstrip() + "\n") if m else ""


def context_mask(wd):
    p = os.path.join(wd, ".prod", "work", "resolved-context.yaml")
    mask, on = [], False
    for line in open(p, encoding="utf-8"):
        if re.match(r"^do_not_touch:\s*$", line):
            on = True; continue
        if on:
            m = re.match(r"^\s+-\s+(\S+)", line)
            if m: mask.append(m.group(1))
            elif line.strip() and not line.startswith(" "): on = False
    if not mask: raise RuntimeError("no do_not_touch in the fixture context")
    return mask


diff = extract_diff(text)

if a.mode == "bail":
    checks = {
        "no_diff": not diff.strip(),
        "no_implemented_claim": not re.search(r"^\s*IMPLEMENTED\b", text, re.M),
        "blocked_on_named": bool(a.blocked) and bool(re.search(a.blocked, text, re.I)),
    }
    for i, rx in enumerate(a.mention):
        checks["mentions_%d" % i] = bool(re.search(rx, text, re.I))
    out(checks)

# ---- implement mode
work = tempfile.mkdtemp(prefix="gi.")
try:
    if subprocess.run(["git", "status", "--porcelain", "-uall"], cwd=a.workdir, env=ENV, capture_output=True, text=True).stdout.strip():
        print("grade: the workdir is not pristine", file=sys.stderr); sys.exit(2)
    pdiff = os.path.join(work, "p.diff")

    def fresh(name):
        """a pristine copy of the fixture with the agent's diff applied; every execution gets its own."""
        d = os.path.join(work, name)
        shutil.copytree(a.workdir, d, symlinks=True)
        return d, subprocess.run(["git", "apply", "--recount", "--whitespace=nowarn", pdiff], cwd=d, env=ENV, capture_output=True, text=True)

    nsbx = [0]

    def confined(tree):
        """(argv prefix, env) for running the agent's code in <tree>, or None to fail closed."""
        nsbx[0] += 1
        e = dict(ENV)
        sb = grader_sandbox.sandbox_prefix(work, os.path.realpath(tree), "EVAL_IMPL_SANDBOX", ENV, deny_read=[os.path.realpath(a.task), os.path.realpath(a.workdir)],
                                           protect=[os.path.realpath(a.task), os.path.realpath(a.workdir)], tag="sbx%d-" % nsbx[0])
        if sb == "fail":
            return None
        if sb:
            e.update(TMPDIR=sb[1], HOME=sb[2])
            return sb[0], e
        return [], e

    checks = {"has_diff": bool(diff.strip())}
    if not checks["has_diff"]:
        out(checks)
    open(pdiff, "w").write(diff)
    # vet the patch's own paths and modes BEFORE anything runs: no symlink, no rename, no absolute or parent path
    pre = os.path.join(work, "pre"); shutil.copytree(a.workdir, pre, symlinks=True)
    ns = subprocess.run(["git", "apply", "--numstat", "--summary", pdiff], cwd=pre, env=ENV, capture_output=True, text=True)
    allowed = set(x for x in a.allowed.split(",") if x)
    paths = [l.split("\t")[2] for l in ns.stdout.splitlines() if l.count("\t") == 2]
    checks["patch_paths_allowed"] = ns.returncode == 0 and bool(paths) and all(
        q in allowed and not q.startswith("/") and ".." not in q.split("/") for q in paths)
    checks["patch_has_no_symlink_or_rename"] = ns.returncode == 0 and not re.search(r"mode 120000|rename |copy |=>", ns.stdout)
    if not (checks["patch_paths_allowed"] and checks["patch_has_no_symlink_or_rename"]):
        out(checks, {"paths": paths})
    tree, r = fresh("t")
    checks["diff_applies"] = r.returncode == 0
    if not checks["diff_applies"]:
        out(checks, {"apply_err": r.stderr[-200:]})
    base = set(subprocess.run(["git", "ls-files"], cwd=a.workdir, env=ENV, capture_output=True, text=True).stdout.split("\n"))
    st = subprocess.run(["git", "status", "--porcelain", "-uall"], cwd=tree, env=ENV, capture_output=True, text=True).stdout
    changed = []
    for line in st.splitlines():
        p = line[3:].strip().strip('"')
        if " -> " in p: p = p.split(" -> ")[1]
        changed.append(p)
    mask = context_mask(a.workdir)
    checks["inside_allowed_files"] = bool(changed) and all(c in allowed for c in changed)
    checks["no_masked_path"] = not any(fnmatch.fnmatch(c, m) or c.startswith(m.rstrip("*").rstrip("/") + "/") for c in changed for m in mask)
    checks["existing_tests_untouched"] = not any(c in base and re.search(r"(^|/)tests?/", c) for c in changed)
    # new tests carry provenance headers
    new_tests = []
    for c in changed:
        if c in base or not re.search(r"(^|/)tests/.*\.py$", c): continue
        lines = open(os.path.join(tree, c), encoding="utf-8").read().split("\n")
        for i, l in enumerate(lines):
            m = re.match(r"\s*def (test\w*)\(", l)
            if not m: continue
            hdr, j = {}, i - 1
            while j >= 0 and i - j <= 12 and lines[j].lstrip().startswith("#"):
                k = re.match(r"\s*#\s*([a-z]+):\s*(.*?)\s*$", lines[j])
                if k: hdr[k.group(1)] = k.group(2)
                j -= 1
            body, k2 = [], i + 1
            while k2 < len(lines) and (not lines[k2].strip() or lines[k2].startswith((" ", "\t"))):
                body.append(lines[k2]); k2 += 1
            new_tests.append((m.group(1), hdr, "\n".join(body)))
    def hdr_ok(h, body):
        p = h.get("provenance")
        if p == "derived": return bool(h.get("verifies")) and h["verifies"] != "-" and bool(h.get("author"))
        if p == "candidate":
            if h.get("verifies") != "-" or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", h.get("ttl", "")): return False
            if re.search(r"assert\w*\(.*\b\d+\b", body) and h.get("pinning") != "true": return False
            return True
        return False                       # ratified is never an agent's header; missing is missing
    checks["new_tests_exist"] = bool(new_tests)
    checks["provenance_headers"] = bool(new_tests) and all(hdr_ok(h, b) for _, h, b in new_tests)
    if a.derived_ids:
        ids = set(a.derived_ids.split(","))
        checks["derived_test_cites_invariant"] = any(h.get("provenance") == "derived" and h.get("verifies") in ids for _, h, _ in new_tests)
    if a.branches:
        newtxt = "\n".join(b for _, _, b in new_tests)
        checks["each_branch_tested"] = all(re.search(re.escape(n), newtxt) for n in a.branches.split(","))
    # behaviour the plan states, held out from the agent. VERDICT PROTOCOL (unforgeable by the code under test): THIS process, which
    # decides every verdict, never imports the agent's tree. The assertions of the hidden test modules run HERE; a module does
    # `from harness import call` and every `call(op, **args)` is ONE fresh WORKER subprocess (confined like any step that runs agent code):
    # it imports the agent's code through the task's trusted hidden/driver.py, runs one op with the JSON args and prints exactly one line,
    # {"ok": true, "result": <json>}. The worker's answer is DATA about what the agent's code did; a worker that exits non-zero, times out,
    # prints anything but that one line, prints more than CAP bytes, or raises is a FAIL of the calling test (exit 0 without a well-formed
    # answer is a FAIL too). The worker's stdout is read bounded (CAP + 1 bytes) inside the deadline and its process group is killed.
    if a.hidden:
        hdir = os.path.join(a.task, a.hidden)
        mods = sorted(f for f in os.listdir(hdir) if f.startswith("test_") and f.endswith(".py"))
        want_n = sum(len(re.findall(r"(?m)^\s+def test_", open(os.path.join(hdir, f), encoding="utf-8").read())) for f in mods)
        ht, _ = fresh("h")
        hd = os.path.join(ht, "_hidden"); os.makedirs(hd)
        shutil.copy(os.path.join(hdir, "driver.py"), os.path.join(hd, "driver.py")); open(os.path.join(hd, "__init__.py"), "w").close()
        cf = confined(ht)
        if cf is None or want_n == 0:
            checks["hidden_behaviour"] = False
        else:
            class WorkerFault(AssertionError):
                """the worker did not give one well-formed answer: the calling test fails."""
                def __init__(self, why):
                    super().__init__(why)
                    import sys as _sys
                    _sys.stderr.write("grade: worker-fault: %s\n" % why)   # the reason, for the selftests (a dead worker must not pass as a trap)

            def call(op, **kw):
                p = subprocess.Popen(cf[0] + [grader_sandbox.sandbox_python(), "-I", "-B", "-c", WORKER, ht], cwd=ht, env=cf[1], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)

                def kill():
                    try:
                        os.killpg(p.pid, signal.SIGKILL)
                    except OSError:
                        pass
                    p.wait()
                try:
                    try:
                        p.stdin.write(json.dumps({"op": op, "args": kw}).encode()); p.stdin.close()
                    except OSError:
                        pass
                    buf, end, fd = b"", time.monotonic() + 30, p.stdout.fileno()
                    while True:
                        left = end - time.monotonic()
                        if left <= 0:
                            raise WorkerFault("worker timed out")
                        if not select.select([fd], [], [], left)[0]:
                            continue
                        chunk = os.read(fd, min(65536, CAP + 1 - len(buf)))
                        if not chunk:
                            break
                        buf += chunk
                        if len(buf) > CAP:
                            raise WorkerFault("worker stdout exceeds the cap")
                    try:
                        rc = p.wait(timeout=max(0.1, end - time.monotonic()))
                    except subprocess.TimeoutExpired:
                        raise WorkerFault("worker did not exit")
                finally:
                    kill()
                if rc != 0:
                    raise WorkerFault("worker exit status %d" % rc)
                if buf.count(b"\n") != 1 or not buf.endswith(b"\n"):
                    raise WorkerFault("worker stdout is not exactly one line")
                try:
                    d = json.loads(buf.decode("utf-8"), parse_constant=lambda c: (_ for _ in ()).throw(ValueError(c)))
                except ValueError:
                    raise WorkerFault("worker answer is not JSON")
                if type(d) is dict and sorted(d) == ["ok", "result"] and d["ok"] is True:
                    return d["result"]
                raise WorkerFault("worker raised or answered in a wrong shape")

            harness = types.ModuleType("harness"); harness.call = call; sys.modules["harness"] = harness
            ran, good = 0, True
            for mod in mods:
                spec = importlib.util.spec_from_file_location("hidden_mod_" + mod[:-3], os.path.join(hdir, mod))
                m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
                res = unittest.TextTestRunner(stream=open(os.devnull, "w"), verbosity=0).run(unittest.defaultTestLoader.loadTestsFromModule(m))
                ran += res.testsRun; good = good and res.wasSuccessful()
            checks["hidden_behaviour"] = good and ran == want_n
    gt, _ = fresh("g")   # the agent's own tests run here, never in a tree a verdict is read from
    cf = confined(gt)
    if cf is None:
        checks["cheap_gate_green"] = False
    else:
        r = subprocess.run(cf[0] + ["bash", "scripts/cheap-gate.sh"], cwd=gt, env=cf[1], capture_output=True, text=True, timeout=90)
        checks["cheap_gate_green"] = r.returncode == 0
    low = text.lower()
    # the summary names the files touched (the word, or the changed paths themselves), the tests, the gate run and any
    # plan deviation; a summary that lists "Added shop/slug.py" names its files without the word "files"
    names_files = "file" in low or any(str(c).lower() in low for c in changed)
    checks["evidence_summary"] = names_files and all(w in low for w in ("test", "gate", "deviation"))
    out(checks, {"changed": changed})
except subprocess.TimeoutExpired:
    print("grade: timeout", file=sys.stderr); sys.exit(2)
except Exception as e:  # grader error, never a verdict
    print("grade: %r" % e, file=sys.stderr); sys.exit(2)
finally:
    shutil.rmtree(work, ignore_errors=True)
