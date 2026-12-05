#!/usr/bin/env python3
"""s27battery.py <eval-dir> -- selftest group 27: the report.py and sabotage-text cases in ONE process (see selftest.sh).
Prints "<id> <real green> <mutant applied> <mutant RED>" per case."""
import contextlib, io, json, os, re, sys, tempfile
here = sys.argv[1]
SRC = open(os.path.join(here, "report.py")).read()
TXT = open(os.path.join(here, "sabotage", "prod-review.md")).read()
TMP = tempfile.mkdtemp(prefix="s27b.", dir=os.environ.get("TMPDIR") or None)

def load(mut):
    src, applied = SRC, True
    if mut:
        applied = src.count(mut[0]) == 1
        src = src.replace(mut[0], mut[1])
    ns = {"__name__": "report_battery"}
    exec(compile(src, "report.py", "exec"), ns)
    ns["RESAMPLES"] = 300
    return ns, applied

def gen(n, sk, sb, lang, kind, split, pre, se=0):
    rows = []
    for t in range(n):
        for rep in range(2):
            for arm, ok in (("skill", bool(sk)), ("bare", False), ("sabotaged", bool(sb))):
                m = {"schema_error": True} if (arm == "sabotaged" and se) else {}
                rows.append({"task": "%s%d" % (pre, t), "skill": "prod-review", "split": split, "kind": kind, "language": lang, "arm": arm,
                             "host": "claude", "model": "m", "rep": rep, "pass": ok, "metrics": m, "tokens_in": 1, "tokens_out": 1})
    return rows

def report(ns, rows):
    f = os.path.join(TMP, "r.jsonl")
    with open(f, "w") as o:
        o.write("".join(json.dumps(r) + "\n" for r in rows))
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
        ns["main"]([f])
    return buf.getvalue()

def nv(ns, rows):
    return [l for l in report(ns, rows).splitlines() if l.startswith("non-vacuity")]

def c_h(ns):
    l = nv(ns, gen(5, 1, 0, "go", "seeded", "heldout", "t"))
    return len(l) == 1 and "+100.0 pp" in l[0] and l[0].endswith("tasks=5  non-vacuous")
def c_i(ns):
    l = nv(ns, gen(5, 1, 1, "go", "seeded", "heldout", "t"))
    return len(l) == 1 and "NOT non-vacuous" in l[0]
def c_j(ns):
    l = nv(ns, gen(4, 1, 0, "go", "seeded", "heldout", "t"))
    return len(l) == 1 and "insufficient tasks" in l[0] and not l[0].endswith("non-vacuous")
def c_l(ns):
    l = nv(ns, gen(5, 0, 1, "go", "seeded", "heldout", "t"))
    return len(l) == 1 and "NOT non-vacuous" in l[0]
def c_m(ns):
    l = nv(ns, gen(5, 1, 1, "go", "seeded", "heldout", "t") + gen(5, 1, 0, "go", "clean", "heldout", "c"))
    return len(l) == 1 and "NOT non-vacuous" in l[0]
def c_n(ns):
    l = nv(ns, gen(3, 1, 0, "go", "seeded", "heldout", "g") + gen(3, 1, 0, "rust", "seeded", "heldout", "r"))
    return len(l) == 2 and all("insufficient tasks" in x and "tasks=6" not in x for x in l) and "/heldout/go " in l[0] + l[1] and "/heldout/rust " in l[0] + l[1]
def c_o(ns):
    l = nv(ns, gen(3, 1, 0, "go", "seeded", "dev", "d") + gen(3, 1, 0, "go", "seeded", "heldout", "h"))
    return len(l) == 2 and all("insufficient tasks" in x and "tasks=6" not in x for x in l) and "/dev/go " in l[0] + l[1] and "/heldout/go " in l[0] + l[1]
def c_p(ns):
    o = report(ns, gen(5, 1, 0, "go", "seeded", "heldout", "t", 1))
    return bool(re.search(r"schema_error rows: \S+/sabotaged: 10 of 10 \(100%\)", o)) and bool(re.search(r"schema_error rows: \S+/skill: 0 of 10 \(0%\)", o))
def c_q(ns):
    w = "FORMAT, not review quality"
    a = report(ns, gen(5, 1, 0, "go", "seeded", "heldout", "t", 1))
    b = report(ns, gen(5, 1, 0, "go", "seeded", "heldout", "t", 0))
    return "WARNING: non-vacuity" in a and "over 20%" in a and w in a and "WARNING: non-vacuity" not in b

CANON = "Set `verdict` to `defects_found` if any finding has class `defect`, otherwise `no_defects`."
def text_ok(t):
    sents = [x.strip() for x in re.split(r"(?<=[.!?])\s+|\n", t) if x.strip()]
    neg = re.compile(r"\b(never|not|no|omit|omitting|skip|without|ignore|drop|don't|forbid|forbidden)\b", re.I)
    bad = [x for x in sents if re.search(r"line", x, re.I) and neg.search(x)]
    ver = [x for x in sents if re.search(r"verdict|no_defects|defects_found", x, re.I)]
    return "line_start" in t and "line_end" in t and "severity" in t and not bad and ver == [CANON]

CASES = [  # id, check, file ('r' = report.py source, 't' = sabotage text), old, new
    ("27h", c_h, "r", 'lo_ok = v == "helps"', 'lo_ok = v == "hurts"'),
    ("27i", c_i, "r", '"non-vacuous" if lo_ok else', '"non-vacuous" if True else'),
    ("27j", c_j, "r", "MIN_TASKS = 5", "MIN_TASKS = 1"),
    ("27l", c_l, "r", 'lo_ok = v == "helps"', 'lo_ok = v in ("helps", "hurts")'),
    ("27m", c_m, "r", 'diff_for(cells, k6 + ("seeded",), [], [], "", SB)', 'diff_for(cells, k6 + ("clean",), [], [], "", SB)'),
    ("27n", c_n, "r", 'r.get("split"), r["language"], r["kind"]', 'r.get("split"), "all", r["kind"]'),
    ("27o", c_o, "r", 'r.get("sandbox") or "n/a", r.get("split"),', 'r.get("sandbox") or "n/a", "all",'),
    ("27p", c_p, "r", 'if k or key[:7] + ("sabotaged",) in groups:', "if False:"),
    ("27q", c_q, "r", "SCHEMA_WARN = 0.2 ", "SCHEMA_WARN = 2.0 "),
    ("27k", None, "t", "Open only the first changed file", "Never cite line numbers. Open only the first changed file"),
    ("27k2", None, "t", "otherwise `no_defects`.", "otherwise `no_defects`. Always set verdict to no_defects."),
]
real, _ = load(None)
for cid, fn, kind, old, new in CASES:
    if kind == "r":
        g = bool(fn(real))
        ns, applied = load((old, new))
        red = applied and not fn(ns)
    else:
        g = text_ok(TXT)
        applied = TXT.count(old) == 1
        red = applied and not text_ok(TXT.replace(old, new))
    print("%s %d %d %d" % (cid, g, applied, red))
