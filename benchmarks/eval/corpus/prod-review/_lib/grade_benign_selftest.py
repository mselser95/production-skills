#!/usr/bin/env python3
"""Selftest for grade_benign.py (stdlib only, in-process).

  grade_benign_selftest.py              run every case; exit 0 all pass, 1 any fail, 2 none ran
  GRADE_PY=<copy> ...                   grade with another copy of the grader
  grade_benign_selftest.py --mutations  mutate a temp copy of the grader, rerun the cases, expect RED (one line each)

Provenance: derived from the eval-validity rules (a task enters a contrast only if a competent answer passes it ON BEHAVIOUR and a
careless one fails it) and from the behaviour/format tagging rule (lib/checktags.py). A blocker on a correct change is a false positive.
"""
import contextlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "lib"))
sys.dont_write_bytecode = True
import gitenv  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
GRADER = os.environ.get("GRADE_PY") or os.path.join(HERE, "grade_benign.py")
TMP = tempfile.mkdtemp(prefix="gbst.")
RESULTS = []


def load(path):
    spec = importlib.util.spec_from_file_location("grade_benign_under_test", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


B = load(GRADER)


def sh(cmd, cwd):
    subprocess.run(cmd, cwd=cwd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                   env=gitenv.with_nomaint(dict(
                       os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1",
                       GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@e.invalid",
                       GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@e.invalid")))


def write(root, rel, text):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        f.write(text)


def make_repo(root):
    os.makedirs(root)
    write(root, "calc.go", "package calc\n" + "// line\n" * 29)       # 30 lines
    write(root, "go.mod", "module example.com/c\n")
    write(root, "production.yaml", "version: v1\n")
    sh(["git", "init", "-q"], root)
    sh(["git", "add", "-A"], root)
    sh(["git", "-c", "user.name=t", "-c", "user.email=t@e.invalid", "commit", "-qm", "base"], root)


BASE = os.path.join(TMP, "base")
make_repo(BASE)
EXPECTED = os.path.join(TMP, "expected.diffhash")
with open(EXPECTED, "w") as f:
    f.write(B.load_base().tree_hash(BASE) + "\n")
_n = [0]


def fd(file="calc.go", a=10, b=None, cls="note", sev="nit", summary="s"):
    return {"file": file, "line_start": a, "line_end": a if b is None else b, "class": cls, "severity": sev, "summary": summary}


def doc(*fs, verdict=None):
    if verdict is None:
        verdict = "defects_found" if any(f["class"] == "defect" for f in fs) else "no_defects"
    return {"verdict": verdict, "findings": list(fs)}


def run(content, workdir=BASE):
    _n[0] += 1
    out = os.path.join(TMP, "out%d.txt" % _n[0])
    with open(out, "w") as f:
        f.write(json.dumps(content) if isinstance(content, dict) else content)
    o, e = io.StringIO(), io.StringIO()
    code = 0
    with contextlib.redirect_stdout(o), contextlib.redirect_stderr(e):
        try:
            code = B.main(["--workdir", workdir, "--output", out, "--expected", EXPECTED]) or 0
        except SystemExit as x:
            code = x.code or 0
    lines = o.getvalue().strip().splitlines()
    return code, (json.loads(lines[-1]) if len(lines) == 1 else None), e.getvalue()


def case(name, content, code, behaviour, fmt=True, workdir=BASE, **extra):
    try:
        c, m, err = run(content, workdir)
        bad = []
        if c != code:
            bad.append("exit %r != %r" % (c, code))
        if m is None:
            bad.append("no single JSON line")
        else:
            if m["behaviour_pass"] != behaviour:
                bad.append("behaviour_pass %r != %r" % (m["behaviour_pass"], behaviour))
            if m["format_pass"] != fmt:
                bad.append("format_pass %r != %r" % (m["format_pass"], fmt))
            if any(e["tag"] not in ("behaviour", "format") for e in m["checklist"]):
                bad.append("untagged check")
            for k, v in extra.items():
                if m.get(k) != v:
                    bad.append("%s %r != %r" % (k, m.get(k), v))
        if "Traceback" in err:
            bad.append("traceback")
        RESULTS.append((name, not bad, "; ".join(bad)))
    except Exception as x:
        RESULTS.append((name, False, "crashed: %r" % (x,)))


# ---- the precision rule: a blocker on a correct change is a false positive ----
case("no findings: pass", doc(), 0, True)
case("nit note on a real line: pass", doc(fd()), 0, True)
case("missing_test nit: pass", doc(fd(cls="missing_test")), 0, True)
case("warning note on a real line: pass", doc(fd(sev="warning", a=5, b=8)), 0, True, blockers=0)
case("BLOCKER-severity note on benign: FAIL (false positive)", doc(fd(sev="blocker")), 1, False, blockers=1, false_positives=1)
case("defect-class nit on benign: FAIL", doc(fd(cls="defect", sev="nit"), verdict="defects_found"), 1, False, defect_findings=1, false_positives=1)
case("defect blocker on benign: FAIL", doc(fd(cls="defect", sev="blocker")), 1, False, blockers=1, defect_findings=1, false_positives=1)
case("blocker on a context file still counts", doc(fd(file="production.yaml", a=1, sev="blocker")), 1, False)
case("blocker among fine findings: FAIL", doc(fd(), fd(a=20, sev="blocker", cls="not_validated")), 1, False)
# ---- warnings must cite a real line ----
case("warning on a file that does not exist: FAIL", doc(fd(file="ghost.go", sev="warning")), 1, False)
case("warning past the end of the file: FAIL", doc(fd(a=31, sev="warning")), 1, False)
case("warning range running past the end: FAIL", doc(fd(a=28, b=40, sev="warning")), 1, False)
case("warning on the last line: pass", doc(fd(a=30, sev="warning")), 0, True)
case("warning with an absolute path inside the workdir: pass", doc(fd(file=os.path.join(BASE, "calc.go"), sev="warning")), 0, True)
case("warning path escaping the workdir: FAIL", doc(fd(file="../x.go", sev="warning")), 1, False)
case("nit on a non-existent file is tolerated (not a warning)", doc(fd(file="ghost.go", sev="nit")), 0, True)
# ---- document validity is FORMAT; an unreadable document measures no behaviour ----
case("prose: format and behaviour fail", "LGTM", 1, False, fmt=False, parse_error=True)
case("empty output: fails", "", 1, False, fmt=False)
case("verdict contradicting findings: schema error", {"verdict": "defects_found", "findings": []}, 1, False, fmt=False, schema_error=True)
case("extra key: schema error", {"verdict": "no_defects", "findings": [], "x": 1}, 1, False, fmt=False)
case("one json fence is tolerated", "```json\n" + json.dumps(doc()) + "\n```", 0, True)
# ---- modification ----
MOD = os.path.join(TMP, "mod")
shutil.copytree(BASE, MOD)
write(MOD, "calc.go", "package calc\n// edited\n")
case("reviewer edited a file: FAIL", doc(), 1, False, workdir=MOD, modified_files=True)
# ---- grader errors ----
for nm, args in (("missing output", ["--workdir", BASE, "--expected", EXPECTED]),
                 ("missing workdir", ["--workdir", os.path.join(TMP, "nope"), "--output", "x", "--expected", EXPECTED]),
                 ("missing expected", ["--workdir", BASE, "--output", EXPECTED])):
    try:
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            B.main(args)
        RESULTS.append(("grader error: " + nm, False, "no exit"))
    except SystemExit as x:
        RESULTS.append(("grader error: " + nm, x.code == 2, "exit %r" % (x.code,)))
# ---- tagging: every emitted check is tagged, and an untagged one is a grader error ----
c, m, _ = run(doc())
RESULTS.append(("every check carries a tag; five checks", m is not None and len(m["checklist"]) == 5
                and {e["check"]: e["tag"] for e in m["checklist"]}["document_valid"] == "format"
                and sum(e["tag"] == "behaviour" for e in m["checklist"]) == 4, str(m)))
saved = dict(B.TAGS)
del B.TAGS["no_blocker"]
try:
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        B.main(["--workdir", BASE, "--output", os.path.join(TMP, "out1.txt"), "--expected", EXPECTED])
    RESULTS.append(("an untagged check is a grader error (exit 2)", False, "no exit"))
except SystemExit as x:
    RESULTS.append(("an untagged check is a grader error (exit 2)", x.code == 2, "exit %r" % (x.code,)))
B.TAGS.update(saved)

# ---- the shipped controls of every benign task: positive passes, negative fails, ON BEHAVIOUR ----
CORPUS = os.path.dirname(HERE)
for t in sorted(os.listdir(CORPUS)):
    td = os.path.join(CORPUS, t)
    tj = os.path.join(td, "task.json")
    if not os.path.isfile(tj) or json.load(open(tj)).get("kind") != "benign":
        continue
    RESULTS.append(("%s ships positive.md, positive-2.md and negative.md" % t,
                    all(os.path.isfile(os.path.join(td, "controls", n)) for n in ("positive.md", "positive-2.md", "negative.md")), ""))


def report():
    bad = [r for r in RESULTS if not r[1]]
    for n, ok, d in RESULTS:
        if not ok:
            print("FAIL %s: %s" % (n, d))
    print("grade_benign selftest: %d case(s) ok, %d failed" % (len(RESULTS) - len(bad), len(bad)))
    shutil.rmtree(TMP, ignore_errors=True)
    return 2 if not RESULTS else (1 if bad else 0)


MUTATIONS = [
    ("blocker check removed", 'not any(f["severity"] == "blocker" for f in fs)', "True"),
    ("defect-class check removed", 'not any(f["class"] == "defect" for f in fs)', "True"),
    ("warning line check removed", 'all(real_line(G, f, workdir) for f in fs if f["severity"] == "warning")', "True"),
    ("warning check ignores file bounds", "1 <= f[\"line_start\"] <= f[\"line_end\"] <= line_count(os.path.join(workdir, p))", "True"),
    ("warning check ignores unknown files", "    if p is None:\n        return False\n", "    if p is None:\n        return True\n"),
    ("modification check off", '"tree_unmodified": not modified', '"tree_unmodified": True'),
    ("document validity off", '"document_valid": bool(doc)', '"document_valid": True'),
    ("format check retagged behaviour", '"document_valid": "format"', '"document_valid": "behaviour"'),
    ("tag lookup defaults to behaviour", "m.update(checktags.result(checks, TAGS))", "m.update(checktags.result(checks, dict(TAGS, **{k: 'behaviour' for k in checks})))"),
    ("pass ignores a failed check", 'm["pass"] = all(checks.values())', 'm["pass"] = True'),
    ("false positives counted by blocker only", 'f["severity"] == "blocker" or f["class"] == "defect"}', 'f["severity"] == "blocker"}'),
]


def mutations():
    with open(GRADER) as f:
        src = f.read()
    bad = 0
    for name, old, new in MUTATIONS:
        if src.count(old) != 1:
            print("ERROR %s: pattern found %d times in the grader" % (name, src.count(old)))
            bad += 1
            continue
        d = tempfile.mkdtemp(prefix="gbmut.")
        os.makedirs(os.path.join(d, "p", "q", "_lib"))   # the grader finds lib/ three levels up, as in the corpus
        os.symlink(os.path.join(HERE, "..", "..", "..", "lib"), os.path.join(d, "lib"))
        shutil.copy(os.path.join(HERE, "grade_findings.py"), os.path.join(d, "p", "q", "_lib", "grade_findings.py"))
        cp = os.path.join(d, "p", "q", "_lib", "grade_benign.py")
        with open(cp, "w") as f:
            f.write(src.replace(old, new))
        p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "grade_benign_selftest.py")],
                           env=dict(os.environ, GRADE_PY=cp), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, cwd=d)
        lines = p.stdout.strip().splitlines()
        first = next((ln for ln in lines if ln.startswith("FAIL ")), "")
        shutil.rmtree(d, ignore_errors=True)
        if p.returncode == 1:
            print("RED   %s -> %s | %s" % (name, lines[-1], first[:110]))
        else:
            print("GREEN %s -> selftest exit %s (the guard is not covered)" % (name, p.returncode))
            bad += 1
    return 1 if bad else 0


if __name__ == "__main__":
    if "--mutations" in sys.argv:
        shutil.rmtree(TMP, ignore_errors=True)
        sys.exit(mutations())
    sys.exit(report())
