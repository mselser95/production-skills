"""patterns_selftest.py -- the cases behind patterns-selftest.sh. See that file's header."""
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
MOD = os.path.dirname(os.path.dirname(HERE))
spec = importlib.util.spec_from_file_location("patterns_check_under_test", os.path.join(MOD, "scripts", "patterns_check.py"))
chk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chk)

CASES = []  # (name, function returning None when the case holds else the reason it does not, precondition or None)
# A case with a precondition that is false is SKIPPED: counted as skipped, never as ok, in the summary and in the count-only hook.


def case(name):
    def deco(fn):
        CASES.append((name, fn, None))
        return fn
    return deco


def fresh():
    d = tempfile.mkdtemp(prefix="patterns-selftest-")
    dst = os.path.join(d, "mod")
    shutil.copytree(MOD, dst, ignore=shutil.ignore_patterns("__pycache__", ".git"))
    return dst


def rd(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        return f.read()


def wr(root, rel, text):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8") as f:
        f.write(text)


def edit(root, rel, old, new, count=1):
    s = rd(root, rel)
    if s.count(old) != count:
        raise AssertionError("anchor in %s occurs %d times, want %d: %r" % (rel, s.count(old), count, old[:70]))
    wr(root, rel, s.replace(old, new))


def sub_all(root, rel, old, new):
    s = rd(root, rel)
    if old not in s:
        raise AssertionError("anchor in %s does not occur: %r" % (rel, old))
    wr(root, rel, s.replace(old, new))


def jedit(root, rel, fn):
    j = json.loads(rd(root, rel))
    fn(j)
    wr(root, rel, json.dumps(j))


def red(name, rule, mutate):
    """The mutation applies, and the check prints FAIL <rule>: (restricted to that rule, so a neighbour cannot vouch for it)."""
    def fn():
        d = fresh()
        try:
            try:
                mutate(d)
            except AssertionError as e:
                return "the mutation did not apply: %s" % e
            found = chk.check(d, rule)
            if not any(f.startswith(rule + ":") for f in found):
                return "expected FAIL %s, got %r" % (rule, found[:3])
            return None
        finally:
            shutil.rmtree(os.path.dirname(d))
    CASES.append(("%s: %s" % (rule, name), fn, None))


def green(name, mutate):
    def fn():
        d = fresh()
        try:
            try:
                mutate(d)
            except AssertionError as e:
                return "the edit did not apply: %s" % e
            found = chk.check(d)
            return None if not found else "an honest edit failed the check: %r" % found[:3]
        finally:
            shutil.rmtree(os.path.dirname(d))
    CASES.append(("GREEN %s" % name, fn, None))


@case("control: the real module is clean, through the shell wrapper")
def _control():
    r = subprocess.run(["bash", os.path.join(MOD, "scripts", "patterns-check.sh"), "--root", MOD], capture_output=True, text=True)
    last = r.stdout.strip().splitlines()[-1:] or [""]
    return None if r.returncode == 0 and last[0] == "patterns-check: FAIL 0" else "rc=%d: %s" % (r.returncode, r.stdout[-300:])


@case("unit tests: every vector passes, every mutant is red, every honest variant is green")
def _unit():
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(MOD, "patterns", "tests", "test_patterns.py")], capture_output=True, text=True)
    tail = (r.stderr.strip().splitlines() or [""])[-1]
    m = re.search(r"Ran (\d+) tests", r.stderr)
    if r.returncode != 0 or tail != "OK" or not m or int(m.group(1)) < 100:
        return "rc=%d: %s" % (r.returncode, r.stderr[-400:])
    print("  (%s tests ran)" % m.group(1))
    return None


# ---- INDEX
red("a contract file is missing", "INDEX", lambda d: os.remove(os.path.join(d, "patterns/contracts/swr.md")))
red("a vectors file is missing", "INDEX", lambda d: os.remove(os.path.join(d, "patterns/vectors/negative.json")))
red("a vector file no row lists", "INDEX", lambda d: shutil.copy(os.path.join(d, "patterns/vectors/aside.json"), os.path.join(d, "patterns/vectors/extra.json")))
red("a contract no row lists", "INDEX", lambda d: shutil.copy(os.path.join(d, "patterns/contracts/aside.md"), os.path.join(d, "patterns/contracts/extra.md")))
red("a pattern's row is deleted", "INDEX", lambda d: edit(d, "patterns/patterns.tsv", "guards\tcontracts/guards.md\tvectors/guards.json\tguards\n", ""))
red("the header is wrong", "INDEX", lambda d: edit(d, "patterns/patterns.tsv", "pattern\tcontract\tvectors\tsubjects", "pattern\tcontract\tvectors"))
red("patterns.tsv is gone", "INDEX", lambda d: os.remove(os.path.join(d, "patterns/patterns.tsv")))
# ---- CONTRACT
red("a contract loses its Bound section", "CONTRACT", lambda d: edit(d, "patterns/contracts/negative.md", "## Bound\n", "## Limit\n"))
red("a contract stops naming a vector", "CONTRACT", lambda d: edit(d, "patterns/contracts/aside.md", "`aside.write-deletes-never-sets`", "aside.write-deletes-never-sets", count=1))
red("a contract has no numbered rule", "CONTRACT", lambda d: wr(d, "patterns/contracts/guards.md", re.sub(r"(?m)^\d+\. ", "- ", rd(d, "patterns/contracts/guards.md"))))
red("a guarded contract loses its Store requirements", "CONTRACT", lambda d: edit(d, "patterns/contracts/aside.md", "## Store requirements\n", "## Notes\n"))
red("the guards contract loses its Store requirements", "CONTRACT", lambda d: edit(d, "patterns/contracts/guards.md", "## Store requirements\n", "## Notes\n"))
red("a Store requirements section drops the cache-redis sentence", "CONTRACT", lambda d: edit(d, "patterns/contracts/write_through.md", "cache-redis as shipped cannot do this", "cache-redis cannot do this"))
# ---- VECTORS
red("a vector step has an unknown op", "VECTORS", lambda d: edit(d, "patterns/vectors/aside.json", '{"op": "tick", "ms": 1000}', '{"op": "advance", "ms": 1000}', count=2))
red("a vector file declares another pattern", "VECTORS", lambda d: edit(d, "patterns/vectors/swr.json", '"pattern": "swr"', '"pattern": "negative"'))
red("a vector uses a subject its pattern does not list", "VECTORS", lambda d: jedit(d, "patterns/vectors/swr.json", lambda j: j["vectors"][0].update(subject="negative")))
red("a vector asserts nothing", "VECTORS", lambda d: edit(d, "patterns/vectors/negative.json", '"expect": {"store": {"u:1": {"value": {"val": "v1"}, "ttl_ms": 600000}}}', '"expect": {}'))
red("an id is used twice", "VECTORS", lambda d: edit(d, "patterns/vectors/guards.json", '"id": "guards.cold-key-uses-the-plain-key"', '"id": "guards.value-at-the-cap-is-cached"'))
red("expect names a label no step produces", "VECTORS", lambda d: edit(d, "patterns/vectors/read_through.json", '"results": {"a": {"value": "v1", "source": "origin"}, "b": {"source": "hit"}}', '"results": {"a": {"value": "v1", "source": "origin"}, "zz": {"source": "hit"}}'))
red("a vector carries an unknown key", "VECTORS", lambda d: edit(d, "patterns/vectors/aside.json", '"id": "aside.miss-fills-then-hits", ', '"id": "aside.miss-fills-then-hits", "retries": 3, '))
red("a vector file is still schema 1", "VECTORS", lambda d: edit(d, "patterns/vectors/swr.json", '{"schema": 2,', '{"schema": 1,'))
red("an interleave names its tasks as an object", "VECTORS", lambda d: jedit(d, "patterns/vectors/aside.json", lambda j: next(s for v in j["vectors"] for s in v["steps"] if s["op"] == "interleave").update(tasks={"r": {"do": "get", "key": "u:1"}})))
red("expect misspells a result field", "VECTORS", lambda d: edit(d, "patterns/vectors/read_through.json", '"b": {"source": "hit"}', '"b": {"sorce": "hit"}'))
red("a vector file is not JSON", "VECTORS", lambda d: edit(d, "patterns/vectors/ttl_jitter.json", '{"schema": 2,', '{schema: 2,'))
# ---- SUBJECT
red("a registered subject is removed", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", '"lease": LeaseFlight, ', ''))
red("a registered subject no pattern names", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", '"swr": StaleCache,', '"swr": StaleCache, "ghost": CacheAside,'))
red("a subject class loses its _get", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", "    def _get(self, node, key):\n        slot, token = self._slot(key), None", "    def _gett(self, node, key):\n        slot, token = self._slot(key), None"))
# ---- TESTS
red("a vector no test names", "TESTS", lambda d: edit(d, "patterns/tests/test_patterns.py", "'aside.miss-fills-then-hits'", "'aside.miss-fills-then-hit'"))
red("a mutant kills a vector that does not exist", "TESTS", lambda d: edit(d, "patterns/tests/mutants.py", "'aside.write-deletes-never-sets'),", "'aside.write-deletes-never-set'),"))
red("a pattern has no mutant", "TESTS", lambda d: sub_all(d, "patterns/tests/mutants.py", "'guards.", "'guardz."))
red("the mutant table is missing", "TESTS", lambda d: os.remove(os.path.join(d, "patterns/tests/mutants.py")))
# ---- TIME
red("a vector sleeps", "TIME", lambda d: edit(d, "patterns/vectors/aside.json", '{"op": "tick", "ms": 1000}', '{"op": "sleep", "ms": 1000}', count=2))
red("the reference calls sleep", "TIME", lambda d: wr(d, "patterns/ref/core.py", rd(d, "patterns/ref/core.py") + "\n\ndef _zz(sleep):\n    sleep(1)\n"))
red("a test calls sleep", "TIME", lambda d: wr(d, "patterns/tests/test_patterns.py", rd(d, "patterns/tests/test_patterns.py") + "\n\ndef _zz(clock):\n    clock.sleep(1)\n"))
# ---- HERMETIC
red("the reference imports the random module", "HERMETIC", lambda d: edit(d, "patterns/ref/patterns.py", "import math\n", "import math\nimport random\n"))
red("the reference imports time", "HERMETIC", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "import time\n\nMAX_STEPS = 20000"))
red("the reference opens the network", "HERMETIC", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "from socket import socket\n\nMAX_STEPS = 20000"))
red("the reference reads the filesystem", "HERMETIC", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "import os\n\nMAX_STEPS = 20000"))
red("the runner imports threading", "HERMETIC", lambda d: edit(d, "patterns/ref/runner.py", "import json\n", "import json\nimport threading\n"))
# ---- honest edits that must stay green
green("the vectors of a file are reordered", lambda d: wr(d, "patterns/vectors/guards.json", json.dumps({**json.loads(rd(d, "patterns/vectors/guards.json")), "vectors": json.loads(rd(d, "patterns/vectors/guards.json"))["vectors"][::-1]})))
green("a vector file is reformatted", lambda d: wr(d, "patterns/vectors/swr.json", json.dumps(json.loads(rd(d, "patterns/vectors/swr.json")), indent=4)))
green("a contract gains a section and reworded prose", lambda d: wr(d, "patterns/contracts/negative.md", rd(d, "patterns/contracts/negative.md").replace("## Bound", "## Notes\n\nA reworded paragraph.\n\n## Bound")))
green("a test names its vector with double quotes", lambda d: edit(d, "patterns/tests/test_patterns.py", "'aside.miss-fills-then-hits'", '"aside.miss-fills-then-hits"'))
green("an unregistered helper class is added", lambda d: wr(d, "patterns/ref/patterns.py", rd(d, "patterns/ref/patterns.py") + "\n\nclass Helper:\n    pass\n"))
green("the reference imports json", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "import json\n\nMAX_STEPS = 20000"))
green("a README sits beside the contracts folder", lambda d: wr(d, "patterns/NOTES.md", "# notes\n"))
green("patterns.tsv has trailing blank lines", lambda d: wr(d, "patterns/patterns.tsv", rd(d, "patterns/patterns.tsv") + "\n\n"))


def _can_assemble():
    """True inside the repo (the module sits under prod-new/modules and scripts/assemble.py exists above it) and not inside the
    nested selftest of an assembled copy (which would otherwise assemble again)."""
    if os.environ.get("PATTERNS_SELFTEST_NESTED"):
        return False
    root = os.path.dirname(os.path.dirname(os.path.dirname(MOD)))
    return os.path.isfile(os.path.join(root, "scripts", "assemble.py")) and os.path.basename(os.path.dirname(MOD)) == "modules"


def _assembled():
    """The repo's own assembler builds the module alone (layout single); the assembled copy's check is clean AND the assembled copy's
    own selftest passes. CI assembles this library module nowhere else. The nested selftest runs with PATTERNS_SELFTEST_NESTED set,
    so its own copy of this case is skipped: it must report exactly 1 skipped, which proves it did not assemble again."""
    root = os.path.dirname(os.path.dirname(os.path.dirname(MOD)))
    d = tempfile.mkdtemp(prefix="patterns-asm-")
    try:
        dest = os.path.join(d, "out")
        r = subprocess.run([sys.executable, "-I", "-B", os.path.join(root, "scripts", "assemble.py"), "--dest", dest, "--layout", "single",
                            "--module", "cache-patterns", "--modules-dir", os.path.dirname(MOD)], capture_output=True, text=True)
        if r.returncode != 0:
            return "assemble rc=%d: %s" % (r.returncode, (r.stdout + r.stderr)[-300:])
        c = subprocess.run(["bash", os.path.join(dest, "scripts", "patterns-check.sh")], capture_output=True, text=True)
        if c.returncode != 0 or not c.stdout.rstrip().endswith("patterns-check: FAIL 0"):
            return "the assembled copy's check: rc=%d %s" % (c.returncode, c.stdout[-300:])
        env = dict(os.environ, PATTERNS_SELFTEST_NESTED="1", TMPDIR=d)
        n = subprocess.run(["bash", os.path.join(dest, "scripts", "tests", "patterns-selftest.sh")], capture_output=True, text=True, env=env)
        last = (n.stdout.strip().splitlines() or [""])[-1]
        if n.returncode != 0 or not re.fullmatch(r"\d+ ok, 0 failed, 1 skipped", last):
            return "the assembled copy's selftest: rc=%d last line %r (want '<N> ok, 0 failed, 1 skipped': the nested assemble case must be the one skipped)" % (n.returncode, last)
        return None
    finally:
        shutil.rmtree(d)


CASES.append(("assembled: the repo's assembler builds the module alone; its check and its selftest are clean", _assembled, _can_assemble))


def main():
    only = os.environ.get("SELFTEST_ONLY", "")
    cases = [(n, f, pre) for n, f, pre in CASES if not only or re.search(only, n)]
    runnable = [c for c in cases if c[2] is None or c[2]()]
    skipped = len(cases) - len(runnable)
    if os.environ.get("SELFTEST_COUNT_ONLY") == "1":
        print("would run: %d ok, %d skipped" % (len(runnable), skipped))
        return 0
    if only and not cases:
        print("FAIL harness: SELFTEST_ONLY=%r matched no case" % only)
        print("0 ok, 1 failed, 0 skipped")
        return 1
    ok = bad = 0
    for name, fn, pre in cases:
        if pre is not None and not pre():
            print("SKIP %s" % name)
            continue
        try:
            why = fn()
        except Exception as e:  # a crash inside a case is that case's failure, never the run's
            why = "%s: %s" % (type(e).__name__, e)
        if why is None:
            ok += 1
            print("ok   %s" % name)
        else:
            bad += 1
            print("FAIL %s: %s" % (name, why))
    print("%d ok, %d failed, %d skipped" % (ok, bad, skipped))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
