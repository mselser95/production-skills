"""resilience_patterns_check.py -- static check of the resilience-patterns module's own files.

THREAT MODEL: a guard against honest drift (a retry site that stopped asking whether the call is idempotent, a loop with no bound, an
outbound call with no deadline, a property tested in one language only, an alert on a metric nobody emits). It reads files only and does
not run the references: their behaviour is proven by the Go and Python suites, and the suites by the mutations in the selftest. It does
not defend against a contributor who edits this check.

Rules (each failure prints `FAIL <RULE>: <message>`):
  PROPS      properties.tsv ids == the Python test names == the Go test names (Test<CamelCase>); each row has a known pattern and a claim
  DOCS       one doc per pattern with the five sections; every id a doc cites under "Proven by" exists; every id is cited by some doc
  RETRYSITE  every `resilience:retry-site` marker is followed within 8 lines by the idempotency gate (mayRetry / may_retry); a file that
             sleeps on a clock has a marker; retry.* and hedge.* carry at least one marker or gate
  UNBOUNDED  no loop without a bound in reference code (`for {`, `for ;;`, `while True`, `while 1`)
  OUTBOUND   every call of the downstream (`call(` outside comments) carries `resilience:outbound deadline=<name>` and <name> is an
             argument of that very call; retry, breaker, bulkhead and hedge each have at least one
  TIME       no sleep, wall clock, random source or network import in reference or test code outside env.go / env.py
  HERMETIC   go.mod has no require; Python imports only the standard library or the package itself
  SHADOW     no module under py/resilience has the name of a standard-library module
  METRICS    go/metrics.go and py/resilience/metrics.py define the same names; alerts.yml and its tests use only those
  TIMER      every timer a reference file starts (`NewTimer(` / `.after(`) is stopped in that same file (`stop` / `.cancel()`): an unstopped
             timer is a leak that grows with traffic
  VECTORS    vectors/timeout_header.json exists with enough cases and BOTH test suites read it (one accepted set for the header parser)
  LOCK       the shared retry budget takes its lock in withdraw and deposit, in both languages
  ALERTS     the three alerts exist and each has a firing and a silent promtool case
usage: resilience_patterns_check.py [--root DIR] [--only RULE]      Final line: `resilience-patterns-check: FAIL <N>`. Exit 0 clean, 1 a rule failed, 2 usage.
"""
import ast
import os
import re
import sys

sys.dont_write_bytecode = True
RULES = ("PROPS", "DOCS", "RETRYSITE", "UNBOUNDED", "OUTBOUND", "TIME", "HERMETIC", "SHADOW", "METRICS", "TIMER", "LOCK", "VECTORS", "ALERTS")
PATTERNS = ("deadline", "retry", "breaker", "bulkhead", "shed", "idempotency", "hedge")
PROP_PATTERNS = PATTERNS + ("metrics",)
SECTIONS = ("## When to use", "## When NOT to use", "## The parameter that matters", "## What it does not cover", "## Source")
ALERTS = ("ResilienceBreakerOpenRate", "ResilienceRetryRatio", "ResilienceShedRate")
OUTBOUND_FILES = ("retry", "breaker", "bulkhead", "hedge")
GATE = re.compile(r"\b(mayRetry|may_retry)\(")


def rd(root, rel):
    try:
        with open(os.path.join(root, rel), encoding="utf-8") as f:
            return f.read()
    except OSError:
        return None


def listdir(root, rel):
    try:
        return sorted(os.listdir(os.path.join(root, rel)))
    except OSError:
        return []


def ref_files(root):
    """(relpath, text) of the reference sources, tests excluded."""
    out = []
    for n in listdir(root, "resilience/go"):
        if n.endswith(".go") and not n.endswith("_test.go"):
            out.append(("resilience/go/" + n, rd(root, "resilience/go/" + n)))
    for n in listdir(root, "resilience/py/resilience"):
        if n.endswith(".py"):
            out.append(("resilience/py/resilience/" + n, rd(root, "resilience/py/resilience/" + n)))
    return out


def test_files(root):
    out = []
    for n in listdir(root, "resilience/go"):
        if n.endswith("_test.go"):
            out.append(("resilience/go/" + n, rd(root, "resilience/go/" + n)))
    for n in listdir(root, "resilience/py/tests"):
        if n.endswith(".py"):
            out.append(("resilience/py/tests/" + n, rd(root, "resilience/py/tests/" + n)))
    return out


def is_comment(line):
    s = line.strip()
    return s.startswith("//") or s.startswith("#")


def code_part(line):
    """The line without a trailing comment."""
    return re.split(r"\s(//|#)\s", line, maxsplit=1)[0]


def camel_to_snake(s):
    return re.sub(r"(?<!^)(?=[A-Z])", "_", s).lower()


def props(root, fail):
    t = rd(root, "resilience/properties.tsv")
    if t is None:
        fail("PROPS", "resilience/properties.tsv is missing")
        return set()
    ids, seen = set(), set()
    for ln in t.splitlines():
        if not ln.strip() or ln.startswith("#"):
            continue
        f = ln.split("\t")
        if len(f) != 3 or not f[0] or not f[2].strip():
            fail("PROPS", "malformed row (id, pattern, claim): %r" % ln[:60])
            continue
        if f[1] not in PROP_PATTERNS:
            fail("PROPS", "%s: unknown pattern %r" % (f[0], f[1]))
        if f[0] in seen:
            fail("PROPS", "%s: listed twice" % f[0])
        seen.add(f[0])
        ids.add(f[0])
    py = set()
    for _, txt in test_files(root):
        py |= {m[5:] for m in re.findall(r"def (test_[a-z0-9_]+)\(", txt)}
    go = set()
    for _, txt in test_files(root):
        go |= {camel_to_snake(m) for m in re.findall(r"^func Test([A-Za-z0-9]+)\(", txt, re.M)}
    for name, got in (("Python", py), ("Go", go)):
        for i in sorted(ids - got):
            fail("PROPS", "%s has no %s test" % (i, name))
        for i in sorted(got - ids):
            fail("PROPS", "%s test %s is not in properties.tsv" % (name, i))
    return ids


def docs(root, ids, fail):
    cited = set()
    for p in PATTERNS:
        t = rd(root, "resilience/docs/%s.md" % p)
        if t is None:
            fail("DOCS", "docs/%s.md is missing" % p)
            continue
        for s in SECTIONS:
            if not re.search(r"^%s\s*$" % re.escape(s), t, re.M):
                fail("DOCS", "docs/%s.md lacks the section %r" % (p, s))
        m = re.search(r"Proven by: (.+)", t)
        if not m:
            fail("DOCS", "docs/%s.md has no 'Proven by:' line" % p)
            continue
        got = set(re.findall(r"`([a-z0-9_]+)`", m.group(1)))
        for i in sorted(got - ids):
            fail("DOCS", "docs/%s.md cites %s, which is not a property" % (p, i))
        cited |= got
    for i in sorted(ids - cited):
        fail("DOCS", "property %s is cited by no doc" % i)
    if rd(root, "resilience/README.md") is None:
        fail("DOCS", "resilience/README.md is missing")


def retry_sites(files, fail):
    for rel, t in files:
        lines = t.splitlines()
        if os.path.basename(rel) in ("env.go", "env.py"):
            continue
        markers = [i for i, ln in enumerate(lines) if "resilience:retry-site" in ln]
        for i in markers:
            if not any(GATE.search(x) for x in lines[i + 1:i + 9]):
                fail("RETRYSITE", "%s:%d retry site does not consult the idempotency gate within 8 lines" % (rel, i + 1))
        sleeps = [i for i, ln in enumerate(lines) if not is_comment(ln) and re.search(r"\.(Sleep|sleep)\(", ln)]
        if sleeps and not markers:
            fail("RETRYSITE", "%s:%d sleeps on a clock but has no `resilience:retry-site` marker" % (rel, sleeps[0] + 1))
        base = os.path.basename(rel).split(".")[0]
        if base == "retry" and not markers:
            fail("RETRYSITE", "%s has no retry-site marker" % rel)
        if base == "hedge" and not any(re.search(r"\breq\.(Idempotent|idempotent)\b", x) for x in lines if not is_comment(x)):
            fail("RETRYSITE", "%s does not consult the idempotent flag" % rel)


def unbounded(files, fail):
    pat = re.compile(r"^\s*(for\s*\{|for\s*;\s*;|while\s+True\b|while\s+1\b)")
    for rel, t in files:
        for i, ln in enumerate(t.splitlines()):
            if pat.search(ln):
                fail("UNBOUNDED", "%s:%d loop with no bound" % (rel, i + 1))


def outbound(files, fail):
    seen = {}
    for rel, t in files:
        base = os.path.basename(rel).split(".")[0]
        for i, ln in enumerate(t.splitlines()):
            if is_comment(ln) or re.match(r"\s*(def|func|type)\b", ln):
                continue
            code = code_part(ln)
            if not re.search(r"(?<![\w.])call\(", code):
                continue
            m = re.search(r"resilience:outbound deadline=(\w+)", ln)
            if not m:
                fail("OUTBOUND", "%s:%d call of the downstream without a `resilience:outbound deadline=<arg>` marker" % (rel, i + 1))
                continue
            args = re.search(r"(?<![\w.])call\(([^)]*(?:\([^)]*\))?[^)]*)\)", code)
            if not args or not re.search(r"\b%s\b" % re.escape(m.group(1)), args.group(1)):
                fail("OUTBOUND", "%s:%d the call does not pass %s, the deadline it declares" % (rel, i + 1, m.group(1)))
            seen[(rel.split("/")[1], base)] = True
    for lang in ("go", "py"):
        for b in OUTBOUND_FILES:
            if (lang, b) not in seen:
                fail("OUTBOUND", "%s %s has no marked outbound call" % (lang, b))


def clock_free(root, files, fail):
    bad_go = re.compile(r"time\.(Sleep|Now|After|Tick|NewTimer|AfterFunc)\(|\"math/rand|\"crypto/rand|\"net\"|\"net/http\"|\"os/exec\"")
    bad_py = re.compile(r"^\s*(import|from)\s+(time|random|socket|urllib|http|requests|subprocess|asyncio|secrets)\b|\btime\.sleep\(")
    for rel, t in files + test_files(root):
        if os.path.basename(rel) in ("env.go", "env.py"):
            continue
        bad = bad_go if rel.endswith(".go") else bad_py
        for i, ln in enumerate(t.splitlines()):
            if not is_comment(ln) and bad.search(ln):
                fail("TIME", "%s:%d uses a real clock, random source or network" % (rel, i + 1))


def hermetic(root, fail):
    gm = rd(root, "resilience/go/go.mod") or ""
    if re.search(r"^\s*require\b", gm, re.M):
        fail("HERMETIC", "go.mod has a require: the reference is standard library only")
    std = set(sys.stdlib_module_names)
    for rel, t in ref_files(root) + test_files(root):
        if not rel.endswith(".py"):
            continue
        try:
            tree = ast.parse(t)
        except SyntaxError as e:
            fail("HERMETIC", "%s does not parse: %s" % (rel, e))
            continue
        for n in ast.walk(tree):
            mods = [a.name for a in n.names] if isinstance(n, ast.Import) else [n.module or ""] if isinstance(n, ast.ImportFrom) and n.level == 0 else []
            for m in mods:
                if m.split(".")[0] not in std and m.split(".")[0] != "resilience":
                    fail("HERMETIC", "%s imports %s, which is not the standard library" % (rel, m))


def shadow(root, fail):
    std = set(sys.stdlib_module_names)
    for n in listdir(root, "resilience/py/resilience") + listdir(root, "resilience/py/tests"):
        if n.endswith(".py") and n[:-3] in std:
            fail("SHADOW", "%s has the name of a standard-library module" % n)


def metrics(root, fail):
    go = rd(root, "resilience/go/metrics.go") or ""
    py = rd(root, "resilience/py/resilience/metrics.py") or ""
    gn = set(re.findall(r'"(resilience_[a-z_]+)"', go))
    pn = set(re.findall(r'"(resilience_[a-z_]+)"', py))
    for n in sorted(gn ^ pn):
        fail("METRICS", "%s is defined in only one of metrics.go / metrics.py" % n)
    for rel in ("resilience/observability/alerts.yml", "resilience/observability/alerts.test.yml"):
        t = rd(root, rel)
        if t is None:
            fail("METRICS", "%s is missing" % rel)
            continue
        for n in sorted(set(re.findall(r"\b(resilience_[a-z_]+)", t)) - (gn & pn)):
            fail("METRICS", "%s uses %s, which neither language emits" % (rel, n))


def timers(files, fail):
    for rel, t in files:
        if os.path.basename(rel) in ("env.go", "env.py"):
            continue
        code = "\n".join(ln for ln in t.splitlines() if not is_comment(ln))
        if rel.endswith(".go") and re.search(r"\.NewTimer\(", code):
            if not re.search(r"defer\s+(stop\w*)\(\)", code):
                fail("TIMER", "%s starts a timer and never `defer stop()`s it" % rel)
        if rel.endswith(".py") and re.search(r"\.after\(", code):
            if not re.search(r"\.cancel\(\)", code):
                fail("TIMER", "%s starts a timer and never cancels it" % rel)


def locks(root, fail):
    go = rd(root, "resilience/go/retry.go") or ""
    py = rd(root, "resilience/py/resilience/retry.py") or ""
    for fn in ("Deposit", "Withdraw"):
        m = re.search(r"func \(b \*RetryBudget\) %s\(\)[^{]*\{(.*?)\n\}" % fn, go, re.S)
        if not m or "b.mu.Lock()" not in m.group(1):
            fail("LOCK", "retry.go RetryBudget.%s does not take its mutex" % fn)
    for fn in ("deposit", "withdraw"):
        m = re.search(r"def %s\(self\):(.*?)(?=\n    def |\n\n\n)" % fn, py, re.S)
        if not m or "with self._lock" not in m.group(1):
            fail("LOCK", "retry.py RetryBudget.%s does not take its lock" % fn)


def vectors(root, fail):
    import json
    raw = rd(root, "resilience/vectors/timeout_header.json")
    try:
        n = len(json.loads(raw)["cases"])
    except Exception:
        n = 0
    if n < 20:
        fail("VECTORS", "vectors/timeout_header.json is missing, malformed or has fewer than 20 cases")
    for rel in ("resilience/go/resilience_test.go", "resilience/py/tests/test_resilience.py"):
        if "timeout_header.json" not in (rd(root, rel) or ""):
            fail("VECTORS", "%s does not read vectors/timeout_header.json" % rel)


def alerts(root, fail):
    a = rd(root, "resilience/observability/alerts.yml") or ""
    t = rd(root, "resilience/observability/alerts.test.yml") or ""
    for name in ALERTS:
        if not re.search(r"alert:\s*%s\b" % name, a):
            fail("ALERTS", "alerts.yml has no alert %s" % name)
        blocks = re.split(r"(?=- eval_time)", t)
        mine = [b for b in blocks if re.search(r"alertname:\s*%s\s*$" % name, b, re.M)]
        if not any(re.search(r"exp_alerts:\s*\[\]", b) for b in mine):
            fail("ALERTS", "alerts.test.yml has no silent case for %s" % name)
        if not any("exp_labels" in b for b in mine):
            fail("ALERTS", "alerts.test.yml has no firing case for %s" % name)


def check(root, only=None):
    out = []

    def fail(rule, msg):
        out.append((rule, msg))
    files = ref_files(root)
    ids = props(root, fail)
    docs(root, ids, fail)
    retry_sites(files, fail)
    unbounded(files, fail)
    outbound(files, fail)
    clock_free(root, files, fail)
    hermetic(root, fail)
    shadow(root, fail)
    metrics(root, fail)
    timers(files, fail)
    locks(root, fail)
    vectors(root, fail)
    alerts(root, fail)
    return [(r, m) for r, m in out if only is None or r == only]


def main(argv):
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    only = None
    a = list(argv)
    while a:
        x = a.pop(0)
        if x == "--root" and a:
            root = a.pop(0)
        elif x == "--only" and a and a[0] in RULES:
            only = a.pop(0)
        else:
            print(__doc__.split("usage:")[1].strip().splitlines()[0], file=sys.stderr)
            return 2
    res = check(root, only)
    for r, m in res:
        print("FAIL %s: %s" % (r, m))
    print("resilience-patterns-check: FAIL %d" % len(res))
    return 1 if res else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
