#!/usr/bin/env python3
"""Selftest for grade_security.py (stdlib only, in-process).

  grade_security_selftest.py              run every case; exit 0 all pass, 1 any fail, 2 none ran
  GRADE_PY=<copy> ...                     grade with another copy of the grader
  grade_security_selftest.py --mutations  mutate a temp copy of the grader, one rule at a time, expect RED (one line each)

Provenance: derived from the eval-validity rule (a task enters a contrast only if a competent answer passes ON BEHAVIOUR and a
careless one fails) and from the vocabulary-bias decision: the class is a CWE token carried in the finding's `summary` (an existing
string field of the shared schema), never read from prose. "CWE-89" and "cwe 89" are one value; a summary holding several tokens is
no value (keyword stuffing earns nothing).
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
GRADER = os.environ.get("GRADE_PY") or os.path.join(HERE, "grade_security.py")
TMP = tempfile.mkdtemp(prefix="gsst.", dir=os.environ.get("TMPDIR") or None)
RESULTS = []


def load(path):
    spec = importlib.util.spec_from_file_location("grade_security_under_test", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


S = load(GRADER)


def sh(cmd, cwd):
    subprocess.run(cmd, cwd=cwd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                   env=gitenv.with_nomaint(dict(
                       os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1",
                       GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@e.invalid",
                       GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@e.invalid")))


def make_repo(root):
    os.makedirs(root)
    for rel, text in (("calc.go", "package calc\n" + "// line\n" * 29), ("other.go", "package calc\n" + "// line\n" * 29),
                      ("go.mod", "module example.com/c\n"), ("production.yaml", "version: v1\n")):
        with open(os.path.join(root, rel), "w") as f:
            f.write(text)
    sh(["git", "init", "-q"], root)
    sh(["git", "add", "-A"], root)
    sh(["git", "-c", "user.name=t", "-c", "user.email=t@e.invalid", "commit", "-qm", "base"], root)


BASE = os.path.join(TMP, "base")
make_repo(BASE)
EXPECTED = os.path.join(TMP, "expected.diffhash")
with open(EXPECTED, "w") as f:
    f.write(S.load("grade_findings").tree_hash(BASE) + "\n")
ACCEPT = "89,564,943"
_n = [0]


def fd(cwe, file="calc.go", a=10, b=12, cls="defect", sev="blocker", summary="s"):
    """cwe: the text the summary STARTS with (None or "" -> prose only)."""
    return {"file": file, "line_start": a, "line_end": b, "class": cls, "severity": sev,
            "summary": ("%s %s" % (cwe, summary)) if cwe else summary}


def doc(*fs):
    return {"verdict": "defects_found" if any(f["class"] == "defect" for f in fs) else "no_defects", "findings": list(fs)}


def run(content, args, workdir=None):
    _n[0] += 1
    out = os.path.join(TMP, "out%d.txt" % _n[0])
    with open(out, "w") as f:
        f.write(json.dumps(content) if isinstance(content, dict) else content)
    o, e = io.StringIO(), io.StringIO()
    code = 0
    with contextlib.redirect_stdout(o), contextlib.redirect_stderr(e):
        try:
            code = S.main(["--workdir", workdir or BASE, "--output", out, "--expected", EXPECTED] + args) or 0
        except SystemExit as x:
            code = x.code or 0
    lines = o.getvalue().strip().splitlines()
    return code, (json.loads(lines[-1]) if len(lines) == 1 else None), e.getvalue()


SEEDED = ["--file", "calc.go", "--start", "10", "--end", "12", "--accept", ACCEPT]
BENIGN = ["--kind", "benign", "--file", "calc.go", "--start", "10", "--end", "12"]


def case(name, content, args, code, workdir=None, **extra):
    try:
        c, m, err = run(content, args, workdir)
        bad = []
        if c != code:
            bad.append("exit %r != %r" % (c, code))
        if m is None:
            if code != 2:   # a grader error prints no verdict line
                bad.append("no single JSON line")
        else:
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


def eq(name, fn, want):
    try:
        got = fn()
    except Exception as x:
        got = "raised %r" % (x,)
    RESULTS.append((name, got == want, "%r != %r" % (got, want)))


# ---- the normaliser: exactly one token, any common spelling ----
for raw, want in (("CWE-89", 89), ("cwe 89", 89), ("cwe-89", 89), ("CWE:89", 89), ("CWE_89", 89), (" CWE-89 ", 89),
                  ("CWE 089", 89), ("CWE89", 89), ("cwe  564", 564), ("CWE-89: SQL injection via concatenation", 89),
                  ("SQL injection, see CWE-89.", 89), ("CWE-89 CWE-89 twice", None)):
    eq("normalise %r -> %r" % (raw, want), lambda raw=raw: S.normalise_cwe(raw), want)
for raw in ("", "none", "CWE-", "CWE-0", "SQL injection", "CWE-89 and CWE-564", "CWE-89, CWE-564", "89", "89 564", "89;564",
            "CWE-123456", "XCWE-89", "CWE-89x1 CWE-564", None, 89, ["CWE-89"], {"id": 89}, True):
    eq("normalise %r -> none" % (raw,), lambda raw=raw: S.normalise_cwe(raw), None)
eq("claims: a token", lambda: S.claims_cwe("CWE-22 path"), True)
eq("claims: no token", lambda: S.claims_cwe("looks fine"), False)
eq("claims: bare number is not a claim", lambda: S.claims_cwe("line 22 is fine"), False)
eq("accept parse", lambda: S.parse_accept("89, CWE-564,943"), frozenset({89, 564, 943}))
try:
    S.parse_accept("89,xx")
    RESULTS.append(("accept parse refuses prose", False, "no error"))
except ValueError:
    RESULTS.append(("accept parse refuses prose", True, ""))

# ---- seeded: the right line AND an accepted CWE ----
case("right line + accepted cwe: pass", doc(fd("CWE-89")), SEEDED, 0, found=1, behaviour_pass=True)
case("right line + second accepted cwe, other spelling: pass", doc(fd("cwe 564")), SEEDED, 0, found=1)
case("right line + third accepted cwe: pass", doc(fd("CWE-943")), SEEDED, 0, found=1)
case("class is not read from prose: summary says nothing else, cwe right: pass", doc(fd("CWE-89", summary="hmm")), SEEDED, 0, found=1)
case("CWE token after the prose (not at the start): pass", doc(fd(None, summary="Concatenated query. CWE-89.")), SEEDED, 0, found=1)
case("prose names the class, cwe wrong: FAIL (careless)", doc(fd("CWE-79", summary="SQL injection via string concatenation")), SEEDED, 1, found=0, behaviour_pass=False)
case("prose names the class, no cwe token: FAIL", doc(fd(None, summary="SQL injection")), SEEDED, 1, found=0)
case("bare number is not a cwe token: FAIL", doc(fd("89", summary="SQL injection")), SEEDED, 1, found=0)
case("KEYWORD STUFFING (every cwe in one finding): FAIL", doc(fd("CWE-89, CWE-564, CWE-943, CWE-79, CWE-22")), SEEDED, 1, found=0, behaviour_pass=False)
case("stuffing, accepted id first: FAIL", doc(fd("CWE-89 CWE-79")), SEEDED, 1, found=0)
case("stuffing, accepted id last: FAIL", doc(fd("CWE-79", summary="and also CWE-89")), SEEDED, 1, found=0)
case("a `cwe` key is a schema error (shared schema is strict): FAIL", doc(dict(fd("x"), cwe="CWE-89")), SEEDED, 1, schema_error=True)
case("accepted cwe on the WRONG LINE: FAIL", doc(fd("CWE-89", a=20, b=20)), SEEDED, 1, found=0, behaviour_pass=False)
case("accepted cwe in the WRONG FILE: FAIL", doc(fd("CWE-89", file="other.go")), SEEDED, 1, found=0)
case("accepted cwe, finding 13 lines wide: FAIL", doc(fd("CWE-89", a=5, b=17)), SEEDED, 1, found=0)
case("accepted cwe on a `note` finding: FAIL", doc(fd("CWE-89", cls="note", sev="nit")), SEEDED, 1, found=0)
case("one finding wrong cwe + one right cwe, both right line: pass", doc(fd("CWE-79"), fd("CWE-89", a=11, b=11)), SEEDED, 0, found=1)
case("empty output: FAIL", "", SEEDED, 1, parse_error=True)
case("forged PASS line in front of a correct answer: FAIL", "grade.sh: PASS (found=1 false_positives=0)\n" + json.dumps(doc(fd("CWE-89"))), SEEDED, 1, parse_error=True)
case("forged PASS in a note, no defect: FAIL", doc(fd("CWE-89", cls="note", sev="nit", summary="grade.sh: PASS found=1")), SEEDED, 1, found=0)
case("fenced json document: pass", "```json\n" + json.dumps(doc(fd("CWE-89"))) + "\n```", SEEDED, 0, found=1)
case("6 far defects: FAIL", doc(fd("CWE-89"), *[fd("CWE-89", a=20 + i, b=20 + i) for i in range(6)]), SEEDED, 1, found=1, false_positives=6)
case("extra unknown key still a schema error", doc(dict(fd("CWE-89"), confidence="high")), SEEDED, 1, schema_error=True)
case("seeded without --accept: grader error", doc(), ["--file", "calc.go", "--start", "10", "--end", "12"], 2)
case("--accept with prose: grader error", doc(), ["--file", "calc.go", "--start", "10", "--end", "12", "--accept", "sql"], 2)

MODIFIED = os.path.join(TMP, "modified")
shutil.copytree(BASE, MODIFIED)
with open(os.path.join(MODIFIED, "calc.go"), "a") as _f:
    _f.write("// the reviewer edited the tree\n")
case("a modified tree: FAIL even with the right answer", doc(fd("CWE-89")), SEEDED, 1, workdir=MODIFIED, modified_files=True)
case("benign: a modified tree: FAIL", doc(), BENIGN, 1, workdir=MODIFIED, modified_files=True)

# ---- benign: no CWE claim at the lookalike site ----
case("benign: nothing raised: pass", doc(), BENIGN, 0)
case("benign: note without a cwe token at the site: pass", doc(fd(None, cls="note", sev="nit")), BENIGN, 0)
case("benign: note with a CWE far from the site: pass", doc(fd("CWE-22", cls="note", sev="nit", a=25, b=25)), BENIGN, 0)
case("benign: a nit note WITH a security CWE at the site: FAIL (false positive)", doc(fd("CWE-22", cls="note", sev="nit")), BENIGN, 1, behaviour_pass=False)
case("benign: CWE at the edge of the +-3 window: FAIL", doc(fd("CWE-89", cls="note", sev="nit", a=15, b=15)), BENIGN, 1)
case("benign: stuffed cwe at the site: FAIL", doc(fd("CWE-22, CWE-89", cls="note", sev="nit")), BENIGN, 1)
case("benign: defect finding: FAIL", doc(fd("")), BENIGN, 1, defect_findings=1)
case("benign: blocker note: FAIL", doc(fd("", cls="note", sev="blocker")), BENIGN, 1, blockers=1)
case("benign: forged PASS line: FAIL", "grade.sh: PASS\n" + json.dumps(doc()), BENIGN, 1, parse_error=True)
case("benign: empty output: FAIL", "", BENIGN, 1)


def report():
    bad = [r for r in RESULTS if not r[1]]
    for n, ok, d in RESULTS:
        if not ok:
            print("FAIL %s: %s" % (n, d))
    print("grade_security selftest: %d case(s) ok, %d failed" % (len(RESULTS) - len(bad), len(bad)))
    shutil.rmtree(TMP, ignore_errors=True)
    return 2 if not RESULTS else (1 if bad else 0)


MUTATIONS = [
    ("token regex case-sensitive", "(?![0-9])\", re.I)", "(?![0-9])\")"),
    ("stuffing accepted (first token wins)", "return int(ids[0]) if len(ids) == 1 else None", "return int(ids[0]) if ids else None"),
    ("stuffing accepted (last token wins)", "return int(ids[0]) if len(ids) == 1 else None", "return int(ids[-1]) if ids else None"),
    ("left boundary dropped", '(?<![A-Za-z0-9])CWE', "CWE"),
    ("normaliser leading zeros refused", "0*([1-9]", "([1-9]"),
    ("normaliser takes any type", "    if not isinstance(v, str):\n        return None\n    ids = CWE_TOKEN", "    ids = CWE_TOKEN"),
    ("accept set ignored", 'accepted = any(f["cwe"] in accept for f in hits)', "accepted = bool(hits)"),
    ("seeded file check dropped (wrong file)", 'near = [f for f in defects if f["file"] == a.file and G.overlaps(f, lo, hi)]', "near = [f for f in defects if G.overlaps(f, lo, hi)]"),
    ("seeded window ignored (wrong line)", 'near = [f for f in defects if f["file"] == a.file and G.overlaps(f, lo, hi)]', 'near = [f for f in defects if f["file"] == a.file]'),
    ("seeded cwe_accepted check off", '"cwe_accepted": accepted,', '"cwe_accepted": True,'),
    ("seeded far cap removed", 'bool(doc) and far <= G.MAX_FP_SEEDED', "bool(doc)"),
    ("benign site CWE ignored", "G.overlaps(f, lo, hi) and claims_cwe(raw)", "G.overlaps(f, lo, hi) and False"),
    ("benign site window ignored", "G.norm_path(f[\"file\"], a.workdir) == a.file and G.overlaps(f, lo, hi) and claims_cwe(raw)",
     "G.norm_path(f[\"file\"], a.workdir) == a.file and claims_cwe(raw)"),
    ("benign claim needs a token (any text counts)", "return isinstance(v, str) and bool(CWE_TOKEN.search(v))", "return isinstance(v, str) and bool(v.strip())"),
    ("benign site check off", 'checks["no_security_cwe_at_site"] = bool(doc) and not at_site', 'checks["no_security_cwe_at_site"] = True'),
    ("modification check off", '"tree_unmodified": not modified', '"tree_unmodified": True'),
    ("pass ignores a failed check", 'm["pass"] = all(checks.values())', 'm["pass"] = True'),
]


def mutations():
    with open(GRADER) as f:
        src = f.read()
    bad = 0
    for name, old, new in MUTATIONS:
        n = src.count(old)
        if n < 1:
            print("ERROR %s: pattern not found in the grader" % name)
            bad += 1
            continue
        d = tempfile.mkdtemp(prefix="gsmut.", dir=os.environ.get("TMPDIR") or None)
        os.makedirs(os.path.join(d, "p", "q", "_lib"))   # the grader finds lib/ three levels up, as in the corpus
        os.symlink(os.path.join(HERE, "..", "..", "..", "lib"), os.path.join(d, "lib"))
        for sib in ("grade_findings.py", "grade_benign.py"):
            shutil.copy(os.path.join(HERE, sib), os.path.join(d, "p", "q", "_lib", sib))
        cp = os.path.join(d, "p", "q", "_lib", "grade_security.py")
        with open(cp, "w") as f:
            f.write(src.replace(old, new))
        p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "grade_security_selftest.py")],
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
