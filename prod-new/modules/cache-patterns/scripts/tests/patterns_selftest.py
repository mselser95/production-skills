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
lspec = importlib.util.spec_from_file_location("http_cache_lint_under_test", os.path.join(MOD, "scripts", "http_cache_lint.py"))
lint = importlib.util.module_from_spec(lspec)
lspec.loader.exec_module(lint)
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
    sib = os.path.join(os.path.dirname(MOD), *chk.REDIS_FUNCTIONS_FILE)   # cache-redis's function library, beside this module when both are present
    os.makedirs(os.path.join(d, *chk.REDIS_FUNCTIONS_FILE[:-1]))
    if os.path.isfile(sib):
        shutil.copy(sib, os.path.join(d, *chk.REDIS_FUNCTIONS_FILE))
    else:   # an assembled copy of this module alone: a stand-in that registers the two names, so the cross-check cases still run
        wr(d, "/".join(chk.REDIS_FUNCTIONS_FILE), "#!lua name=cacheguards\nredis.register_function('fill_if_lease', f)\nredis.register_function('put_if_newer', g)\n")
    return dst


def redis_lua(d):
    return os.path.join(os.path.dirname(d), *chk.REDIS_FUNCTIONS_FILE)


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


def _digest(root):
    """A hash of the content the unit tests read (reference, tests, vectors): the same content gives the same unit-test verdict."""
    import hashlib
    h = hashlib.sha256()
    for sub in ("ref", "tests", "vectors"):
        base = os.path.join(root, "patterns", sub)
        for dirpath, dirs, files in sorted(os.walk(base)):
            dirs[:] = sorted(d for d in dirs if d != "__pycache__")
            for fn in sorted(files):
                if fn.endswith((".py", ".json")):
                    h.update(os.path.relpath(os.path.join(dirpath, fn), root).encode())
                    with open(os.path.join(dirpath, fn), "rb") as f:
                        h.update(f.read())
    return h.hexdigest()


_UNIT_PASSED = []   # the digest the unit tests passed on in THIS process; the nested assembled selftest reuses it (same content, same verdict)


def _unit_not_inherited():
    """False (the unit tests are SKIPPED) only in a nested selftest, run by a parent selftest that already passed the unit tests on the very
    same content: both PATTERNS_SELFTEST_NESTED (set by the parent) and the digest must be there. The digest alone, at top level, skips nothing."""
    return not (os.environ.get("PATTERNS_SELFTEST_NESTED") and os.environ.get("PATTERNS_UNIT_DIGEST") == _digest(MOD))


def _unit():
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(MOD, "patterns", "tests", "test_patterns.py")], capture_output=True, text=True)
    tail = (r.stderr.strip().splitlines() or [""])[-1]
    m = re.search(r"Ran (\d+) tests", r.stderr)
    if r.returncode != 0 or tail != "OK" or not m or int(m.group(1)) < 100:
        return "rc=%d: %s" % (r.returncode, r.stderr[-400:])
    print("  (%s tests ran)" % m.group(1))
    _UNIT_PASSED.append(_digest(MOD))
    return None


CASES.append(("unit tests: every vector passes, every mutant is red, every honest variant is green", _unit, _unit_not_inherited))


# ---- INDEX
red("a contract file is missing", "INDEX", lambda d: os.remove(os.path.join(d, "patterns/contracts/swr.md")))
red("a vectors file is missing", "INDEX", lambda d: os.remove(os.path.join(d, "patterns/vectors/negative.json")))
red("a vector file no row lists", "INDEX", lambda d: shutil.copy(os.path.join(d, "patterns/vectors/aside.json"), os.path.join(d, "patterns/vectors/extra.json")))
red("a contract no row lists", "INDEX", lambda d: shutil.copy(os.path.join(d, "patterns/contracts/aside.md"), os.path.join(d, "patterns/contracts/extra.md")))
red("a pattern's row is deleted", "INDEX", lambda d: edit(d, "patterns/patterns.tsv", "guards\tcontracts/guards.md\tvectors/guards.json\tguards\n", ""))
red("the header is wrong", "INDEX", lambda d: edit(d, "patterns/patterns.tsv", "pattern\tcontract\tvectors\tsubjects", "pattern\tcontract\tvectors"))
red("patterns.tsv is gone", "INDEX", lambda d: os.remove(os.path.join(d, "patterns/patterns.tsv")))
red("the http row is deleted", "INDEX", lambda d: edit(d, "patterns/patterns.tsv", "http\tcontracts/http.md\tvectors/http.json\thttp_shared_cache\n", ""))
# ---- CONTRACT
red("a contract loses its Bound section", "CONTRACT", lambda d: edit(d, "patterns/contracts/negative.md", "## Bound\n", "## Limit\n"))
red("a contract stops naming a vector", "CONTRACT", lambda d: edit(d, "patterns/contracts/aside.md", "`aside.write-deletes-never-sets`", "aside.write-deletes-never-sets", count=1))
red("a contract has no numbered rule", "CONTRACT", lambda d: wr(d, "patterns/contracts/guards.md", re.sub(r"(?m)^\d+\. ", "- ", rd(d, "patterns/contracts/guards.md"))))
red("a guarded contract loses its Store requirements", "CONTRACT", lambda d: edit(d, "patterns/contracts/aside.md", "## Store requirements\n", "## Notes\n"))
red("the guards contract loses its Store requirements", "CONTRACT", lambda d: edit(d, "patterns/contracts/guards.md", "## Store requirements\n", "## Notes\n"))
red("a Store requirements section drops the cache-redis statement", "CONTRACT", lambda d: edit(d, "patterns/contracts/write_through.md", "cache-redis provides `put_if_newer`", "cache-redis offers `put_if_newer`"))
red("a Store requirements section names a function cacheguards.lua does not register", "CONTRACT", lambda d: edit(d, "patterns/contracts/aside.md", "cache-redis provides `fill_if_lease`", "cache-redis provides `fill_if_leasex`"))
def _unregister(d):
    p = redis_lua(d)
    t = open(p, encoding="utf-8").read()
    u = re.sub(r"redis\.register_function\('put_if_newer'[^\n]*", "", t)
    assert u != t, "put_if_newer registration not found"
    open(p, "w", encoding="utf-8").write(u)


red("cacheguards.lua stops registering the function a contract names", "CONTRACT", _unregister)
red("write-through names the lease-guarded fill instead of the version guard", "CONTRACT", lambda d: edit(d, "patterns/contracts/write_through.md", "cache-redis provides `put_if_newer`", "cache-redis provides `fill_if_lease`"))
red("the guards contract's Store requirements are emptied of the statement", "CONTRACT", lambda d: edit(d, "patterns/contracts/guards.md", "cache-redis provides `fill_if_lease`", "the store provides it"))
green("a Store requirements section states the explicit fallback instead", lambda d: edit(d, "patterns/contracts/negative.md", "cache-redis provides `fill_if_lease`", "cache-redis does not provide this: the race is bounded only by the TTL; formerly cache-redis offered"))
green("cache-redis is absent from the tree (an assembled copy of this module alone): the cross-check is skipped", lambda d: shutil.rmtree(os.path.join(os.path.dirname(d), "cache-redis")))
red("the http contract stops naming a vector", "CONTRACT", lambda d: edit(d, "patterns/contracts/http.md", "`http.vary-star-never-matches`", "http.vary-star-never-matches", count=1))
red("the http contract loses its Bound section", "CONTRACT", lambda d: edit(d, "patterns/contracts/http.md", "## Bound\n", "## Limit\n"))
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
red("an http vector has an unknown step key", "VECTORS", lambda d: sub_all(d, "patterns/vectors/http.json", '{"op": "request", "url": "/a", "as": "a"}', '{"op": "request", "url": "/a", "as": "a", "hdrs": {}}'))
red("an http vector has an unknown op", "VECTORS", lambda d: jedit(d, "patterns/vectors/http.json", lambda j: j["vectors"][0]["steps"].append({"op": "advance", "s": 1})))
red("an http vector misspells a response field", "VECTORS", lambda d: jedit(d, "patterns/vectors/http.json", lambda j: j["vectors"][0]["expect"]["responses"]["b"].update(bdy="x")))
red("an http vector uses an upper-case header name", "VECTORS", lambda d: jedit(d, "patterns/vectors/http.json", lambda j: j["vectors"][0]["steps"][0].update(headers={"Accept": "x"})))
red("an http vector names a label no step produces", "VECTORS", lambda d: jedit(d, "patterns/vectors/http.json", lambda j: j["vectors"][0]["expect"]["responses"].update(zz={"status": 200})))
red("an http vector asserts nothing", "VECTORS", lambda d: jedit(d, "patterns/vectors/http.json", lambda j: j["vectors"][0].update(expect={})))
# ---- SUBJECT
red("a registered subject is removed", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", '"lease": LeaseFlight, ', ''))
red("a registered subject no pattern names", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", '"swr": StaleCache,', '"swr": StaleCache, "ghost": CacheAside,'))
red("a subject class loses its _get", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", "    def _get(self, node, key):\n        slot, token = self._slot(key), None", "    def _gett(self, node, key):\n        slot, token = self._slot(key), None"))
red("the http subject is unregistered", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", ' "http_shared_cache": HttpSharedCache,', ''))
red("the http subject class loses its _get", "SUBJECT", lambda d: edit(d, "patterns/ref/http_cache.py", "    def _get(self, req):", "    def _gett(self, req):"))
# ---- TESTS
red("a vector no test names", "TESTS", lambda d: edit(d, "patterns/tests/test_patterns.py", "'aside.miss-fills-then-hits'", "'aside.miss-fills-then-hit'"))
red("a mutant kills a vector that does not exist", "TESTS", lambda d: edit(d, "patterns/tests/mutants.py", "'aside.write-deletes-never-sets'),", "'aside.write-deletes-never-set'),"))
red("a pattern has no mutant", "TESTS", lambda d: sub_all(d, "patterns/tests/mutants.py", "'guards.", "'guardz."))
red("the mutant table is missing", "TESTS", lambda d: os.remove(os.path.join(d, "patterns/tests/mutants.py")))
red("an http vector is not named by any test", "TESTS", lambda d: edit(d, "patterns/tests/test_patterns.py", "'http.expires-alone-gives-the-lifetime'", "'http.expires-alone-gives-the-lifetim'"))
red("the http pattern has no mutant", "TESTS", lambda d: sub_all(d, "patterns/tests/mutants.py", "'http.", "'httpz."))
# ---- TIME
red("a vector sleeps", "TIME", lambda d: edit(d, "patterns/vectors/aside.json", '{"op": "tick", "ms": 1000}', '{"op": "sleep", "ms": 1000}', count=2))
red("the reference calls sleep", "TIME", lambda d: wr(d, "patterns/ref/core.py", rd(d, "patterns/ref/core.py") + "\n\ndef _zz(sleep):\n    sleep(1)\n"))
red("a test calls sleep", "TIME", lambda d: wr(d, "patterns/tests/test_patterns.py", rd(d, "patterns/tests/test_patterns.py") + "\n\ndef _zz(clock):\n    clock.sleep(1)\n"))
red("an http vector sleeps", "TIME", lambda d: jedit(d, "patterns/vectors/http.json", lambda j: j["vectors"][0]["steps"].append({"op": "sleep", "s": 1})))
red("the http simulator calls sleep", "TIME", lambda d: wr(d, "patterns/ref/http_cache.py", rd(d, "patterns/ref/http_cache.py") + "\n\ndef _zz(sleep):\n    sleep(1)\n"))
# ---- HERMETIC
red("the http simulator imports time", "HERMETIC", lambda d: edit(d, "patterns/ref/http_cache.py", "from .core import", "import time\nfrom .core import"))
red("the http simulator imports a socket module", "HERMETIC", lambda d: edit(d, "patterns/ref/http_cache.py", "from .core import", "import socket\nfrom .core import"))
red("the reference imports the random module", "HERMETIC", lambda d: edit(d, "patterns/ref/patterns.py", "import math\n", "import math\nimport random\n"))
red("the reference imports time", "HERMETIC", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "import time\n\nMAX_STEPS = 20000"))
red("the reference opens the network", "HERMETIC", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "from socket import socket\n\nMAX_STEPS = 20000"))
red("the reference reads the filesystem", "HERMETIC", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "import os\n\nMAX_STEPS = 20000"))
red("the runner imports threading", "HERMETIC", lambda d: edit(d, "patterns/ref/runner.py", "import json\n", "import json\nimport threading\n"))
red("a ref module is named like a standard-library module", "SHADOW", lambda d: shutil.copy(os.path.join(d, "patterns/ref/core.py"), os.path.join(d, "patterns/ref/http.py")))
red("a script is named like a standard-library module", "SHADOW", lambda d: shutil.copy(os.path.join(d, "scripts/patterns_check.py"), os.path.join(d, "scripts/json.py")))
red("a ref package is named like a standard-library module", "SHADOW", lambda d: wr(d, "patterns/ref/random/__init__.py", ""))
# ---- the materialized_view and in_process patterns: INDEX, CONTRACT (own store statement), CLAIMS (the (contract, claim, vector) table), SUBJECT, TIME, HERMETIC
MV_C, IP_C = "patterns/contracts/materialized_view.md", "patterns/contracts/in_process.md"
red("the materialized_view row is deleted", "INDEX", lambda d: edit(d, "patterns/patterns.tsv", "materialized_view\tcontracts/materialized_view.md\tvectors/materialized_view.json\tmaterialized_view\n", ""))
red("the in_process vectors file is missing", "INDEX", lambda d: os.remove(os.path.join(d, "patterns/vectors/in_process.json")))
red("the materialized_view contract stops naming a vector", "CONTRACT", lambda d: edit(d, MV_C, "`materialized_view.a-delete-in-the-log-removes-the-row`", "materialized_view.a-delete-in-the-log-removes-the-row"))
red("the in_process contract stops saying its store is process memory", "CONTRACT", lambda d: edit(d, IP_C, "process memory; no store", "process memory; none"))
red("the in_process contract has no Store requirements section", "CONTRACT", lambda d: edit(d, IP_C, "## Store requirements\n", "## Notes\n"))
red("a Store requirements statement of the materialized_view contract is not labelled", "CONTRACT", lambda d: edit(d, MV_C, "not with the size of the change (from documentation knowledge, not run here)", "not with the size of the change"))
red("the materialized_view Store requirements name a cache-redis function", "CONTRACT", lambda d: edit(d, MV_C, "What the database provides", "cache-redis provides `fill_if_lease`. What the database provides"))
red("the materialized_view Store requirements stop saying what the store is", "CONTRACT", lambda d: edit(d, MV_C, "the store is Postgres (or any", "the store is something (or any"))
green("a claim's rule is reworded and keeps its id", lambda d: edit(d, MV_C, "A failed refresh changes nothing readers see:", "When a refresh fails, readers see no change:"))
red("a contract numbers a claim the table lacks", "CLAIMS", lambda d: edit(d, IP_C, "7. [ip.g]", "7. [ip.z]"))
red("the table lists a claim the contract does not number", "CLAIMS", lambda d: edit(d, MV_C, "8. [mv.h]", "8."))
red("a vector sits under no claim", "CLAIMS", lambda d: jedit(d, "patterns/vectors/in_process.json", lambda j: j["vectors"].append(dict(j["vectors"][0], id="in_process.not-in-the-table"))))
red("the table lists a vector that does not exist", "CLAIMS", lambda d: edit(d, "patterns/vectors/in_process.json", '"id": "in_process.an-unbounded-cache-is-refused"', '"id": "in_process.an-unbounded-cache-is-refusedx"'))
red("a claim has no mutant that one of its vectors must catch", "CLAIMS", lambda d: edit(d, "patterns/tests/mutants.py", "'in_process.a-caller-that-mutates-its-result-cannot-change-the-cache'", "'in_process.an-unbounded-cache-is-refused'"))
red("a contract is outside the table", "CLAIMS", lambda d: (wr(d, "patterns/contracts/extra.md", rd(d, "patterns/contracts/guards.md")), wr(d, "patterns/vectors/extra.json", rd(d, "patterns/vectors/guards.json")), edit(d, "patterns/patterns.tsv", "guards\tcontracts/guards.md\tvectors/guards.json\tguards\n", "guards\tcontracts/guards.md\tvectors/guards.json\tguards\nextra\tcontracts/extra.md\tvectors/extra.json\tguards\n")))
red("a numbered rule of a table contract has no claim id", "CLAIMS", lambda d: edit(d, IP_C, "\n\n## Store requirements", "\n9. A rule nobody pinned.\n\n## Store requirements"))
red("a not-modelled item is added without the README line", "CLAIMS", lambda d: edit(d, "patterns/contracts/negative.md", "\n## Store requirements", "- A third thing nobody models.\n\n## Store requirements"))
red("a numbered rule hides under another heading", "CLAIMS", lambda d: edit(d, MV_C, "\n## Failure modes", "\n9. A rule moved under another heading.\n\n## Failure modes"))
red("a claim's only mutant is one that dies by a crash", "CLAIMS", lambda d: edit(d, "patterns/tests/mutants.py", 'CRASH_EXPECTED = {"xfetch-no-clamp", ', 'CRASH_EXPECTED = {"xfetch-no-clamp", "xfetch-zero-draw-never-refreshes", '))
red("the in_process fence claim loses its vectors from the table's contract", "CLAIMS", lambda d: edit(d, IP_C, "8. [ip.h]", "8."))
def _digest_alone_skips_nothing():
    """The digest variable without the nested marker (a stale variable in someone's shell) must not skip the unit tests; with both, it does."""
    base = {k: v for k, v in os.environ.items() if k not in ("PATTERNS_SELFTEST_NESTED", "PATTERNS_UNIT_DIGEST")}
    base["SELFTEST_COUNT_ONLY"] = "1"
    dig = _digest(MOD)
    def hook(extra):
        r = subprocess.run([sys.executable, "-I", "-B", os.path.join(MOD, "scripts", "tests", "patterns_selftest.py")], capture_output=True, text=True, env=dict(base, **extra))
        return (r.stdout.strip().splitlines() or [""])[-1]
    base_n, nested_n = hook({}), hook({"PATTERNS_SELFTEST_NESTED": "1"})
    alone, both = hook({"PATTERNS_UNIT_DIGEST": dig}), hook({"PATTERNS_UNIT_DIGEST": dig, "PATTERNS_SELFTEST_NESTED": "1"})
    skipped = lambda line: int(re.search(r"(\d+) skipped", line).group(1))
    if skipped(alone) != skipped(base_n):
        return "the digest alone skipped something: %r against %r without it" % (alone, base_n)
    if skipped(both) != skipped(nested_n) + 1:
        return "the digest with the nested marker did not skip exactly the unit tests: %r against %r without the digest" % (both, nested_n)
    return None


CASES.append(("the unit-test skip needs both the nested marker and the digest: the digest alone at top level skips nothing", _digest_alone_skips_nothing, None))
red("the materialized_view subject is unregistered", "SUBJECT", lambda d: edit(d, "patterns/ref/patterns.py", ' "materialized_view": MaterializedView,', ''))
red("the materialized_view subject class loses its _get", "SUBJECT", lambda d: edit(d, "patterns/ref/matview.py", "    def _get(self, key):", "    def _gett(self, key):"))
red("the in_process subject class loses its _get", "SUBJECT", lambda d: edit(d, "patterns/ref/inproc.py", "    def _get(self, node, caller, key):", "    def _gett(self, node, caller, key):"))
red("a materialized_view vector has an unknown step key", "VECTORS", lambda d: jedit(d, "patterns/vectors/materialized_view.json", lambda j: j["vectors"][0]["steps"][0].update(zz=1)))
red("a materialized_view vector expects a metric the model does not report", "VECTORS", lambda d: jedit(d, "patterns/vectors/materialized_view.json", lambda j: j["vectors"][0]["expect"]["metrics"].update(refresh_failurez=0)))
red("an in_process vector has an unknown config key", "VECTORS", lambda d: jedit(d, "patterns/vectors/in_process.json", lambda j: j["vectors"][0]["config"].update(zz=1)))
red("an in_process vector asserts nothing", "VECTORS", lambda d: jedit(d, "patterns/vectors/in_process.json", lambda j: j["vectors"][0].update(expect={})))
red("a materialized_view vector sleeps", "TIME", lambda d: jedit(d, "patterns/vectors/materialized_view.json", lambda j: j["vectors"][0]["steps"].append({"op": "sleep", "ms": 1})))
red("the materialized_view model calls sleep", "TIME", lambda d: wr(d, "patterns/ref/matview.py", rd(d, "patterns/ref/matview.py") + "\n\ndef _zz(sleep):\n    sleep(1)\n"))
red("the in_process model calls sleep", "TIME", lambda d: wr(d, "patterns/ref/inproc.py", rd(d, "patterns/ref/inproc.py") + "\n\ndef _zz(sleep):\n    sleep(1)\n"))
red("the materialized_view model imports random", "HERMETIC", lambda d: edit(d, "patterns/ref/matview.py", "from .core import Clock", "import random\nfrom .core import Clock"))
red("the in_process model imports time", "HERMETIC", lambda d: edit(d, "patterns/ref/inproc.py", "import copy as _copy\n", "import time\nimport copy as _copy\n"))
red("a materialized_view vector is named by no test", "TESTS", lambda d: edit(d, "patterns/tests/test_patterns.py", "'materialized_view.no-exclusion-regresses-the-watermark-and-loses-a-change'", "'materialized_view.no-exclusion-regresses-the-watermark-and-loses-a-chang'"))
red("the in_process pattern has no mutant", "TESTS", lambda d: sub_all(d, "patterns/tests/mutants.py", "'in_process.", "'in_processz."))


def _stdlib_imports():
    ref = os.path.join(MOD, "patterns", "ref")
    for how, args in (("cwd", ["-B", "-c", "import urllib.request, http.client"]),
                      ("sys.path[0]", ["-B", "-c", "import sys; sys.path.insert(0, %r); import urllib.request, http.client" % ref])):
        r = subprocess.run([sys.executable] + args, cwd=ref, capture_output=True, text=True)
        if r.returncode != 0:
            return "with ref/ as %s: %s" % (how, (r.stderr.strip().splitlines() or [""])[-1])
    return None


CASES.append(("ref/ shadows nothing: urllib.request and http.client import with ref/ as cwd and as sys.path[0]", _stdlib_imports, None))
# ---- honest edits that must stay green
green("the vectors of a file are reordered", lambda d: wr(d, "patterns/vectors/guards.json", json.dumps({**json.loads(rd(d, "patterns/vectors/guards.json")), "vectors": json.loads(rd(d, "patterns/vectors/guards.json"))["vectors"][::-1]})))
green("a vector file is reformatted", lambda d: wr(d, "patterns/vectors/swr.json", json.dumps(json.loads(rd(d, "patterns/vectors/swr.json")), indent=4)))
green("a contract gains a section and reworded prose", lambda d: wr(d, "patterns/contracts/negative.md", rd(d, "patterns/contracts/negative.md").replace("## Bound", "## Notes\n\nA reworded paragraph.\n\n## Bound")))
green("a test names its vector with double quotes", lambda d: edit(d, "patterns/tests/test_patterns.py", "'aside.miss-fills-then-hits'", '"aside.miss-fills-then-hits"'))
green("an unregistered helper class is added", lambda d: wr(d, "patterns/ref/patterns.py", rd(d, "patterns/ref/patterns.py") + "\n\nclass Helper:\n    pass\n"))
green("the reference imports json", lambda d: edit(d, "patterns/ref/core.py", "MAX_STEPS = 20000", "import json\n\nMAX_STEPS = 20000"))
green("a README sits beside the contracts folder", lambda d: wr(d, "patterns/NOTES.md", "# notes\n"))
green("patterns.tsv has trailing blank lines", lambda d: wr(d, "patterns/patterns.tsv", rd(d, "patterns/patterns.tsv") + "\n\n"))


# ---- the header lint (scripts/http_cache_lint.py) over the example files patterns/http/{routes.cache.json,headers.sample.json}
def _lint_docs():
    return (json.loads(rd(MOD, "patterns/http/routes.cache.json")), json.loads(rd(MOD, "patterns/http/headers.sample.json")))


def _sample(samples, route):
    return next(r["headers"] for r in samples["responses"] if r["route"] == route)


def lint_red(name, rule, mutate):
    """The honest example is clean first (a control), then ONE mutation of the routes or the samples must produce `rule`."""
    def fn():
        routes, samples = _lint_docs()
        base, _ = lint.lint(routes, samples)
        if base:
            return "the unmutated example is not clean: %r" % base[:2]
        mutate(routes, samples)
        found, _ = lint.lint(routes, samples)
        return None if any(f[1] == rule for f in found) else "expected %s, got %r" % (rule, [f[1] for f in found])
    CASES.append(("LINT %s: %s" % (rule, name), fn, None))


def lint_green(name, mutate):
    def fn():
        routes, samples = _lint_docs()
        mutate(routes, samples)
        found, _ = lint.lint(routes, samples)
        return None if not found else "an honest header set was flagged: %r" % found[:2]
    CASES.append(("LINT GREEN %s" % name, fn, None))


def _hdr(route, **kw):
    def m(routes, samples):
        _sample(samples, route).update(kw)
    return m


def _drop(route, key):
    def m(routes, samples):
        _sample(samples, route).pop(key)
    return m


@case("lint control: the example files are clean through the command line, with one note")
def _lint_control():
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(MOD, "scripts", "http_cache_lint.py"), "--routes", os.path.join(MOD, "patterns/http/routes.cache.json"),
                        "--samples", os.path.join(MOD, "patterns/http/headers.sample.json")], capture_output=True, text=True)
    lines = r.stdout.strip().splitlines()
    if r.returncode != 0 or lines[-1:] != ["http-cache-lint: FINDINGS 0"] or sum(1 for ln in lines if ln.startswith("NOTE /catalog")) != 1:
        return "rc=%d: %s" % (r.returncode, r.stdout[-300:])
    return None


@case("lint: a malformed routes file is refused with exit 2, never read as clean")
def _lint_invalid():
    d = tempfile.mkdtemp(prefix="lint-invalid-")
    try:
        routes, samples = _lint_docs()
        routes["routes"][0]["audience"] = "everyone"
        for name, doc in (("r.json", routes), ("s.json", samples)):
            with open(os.path.join(d, name), "w", encoding="utf-8") as f:
                json.dump(doc, f)
        r = subprocess.run([sys.executable, "-I", "-B", os.path.join(MOD, "scripts", "http_cache_lint.py"), "--routes", os.path.join(d, "r.json"),
                            "--samples", os.path.join(d, "s.json")], capture_output=True, text=True)
        return None if r.returncode == 2 and r.stdout.strip().splitlines()[-1].startswith("http-cache-lint: INVALID") else "rc=%d: %s" % (r.returncode, r.stdout[-200:])
    finally:
        shutil.rmtree(d)


lint_red("per-user content without private or no-store", "PER-USER-SHARED", _hdr("/account", **{"cache-control": "max-age=60"}))
lint_red("per-user content with s-maxage", "PERSONALISED-DIRECTIVE", _hdr("/account", **{"cache-control": "private, s-maxage=60, max-age=60"}))
lint_red("per-user content with public", "PERSONALISED-DIRECTIVE", _hdr("/account", **{"cache-control": "public, max-age=60"}))
lint_red("public route that sets a cookie", "SET-COOKIE-CACHEABLE", _hdr("/catalog", **{"set-cookie": "sid=1"}))
lint_red("the Vary a declared header needs is missing", "MISSING-VARY", _drop("/catalog", "vary"))
lint_red("public route varies on Cookie", "VARY-ON-PUBLIC", _hdr("/catalog", vary="accept-language, cookie"))
lint_red("public route with Vary: *", "VARY-ON-PUBLIC", _hdr("/catalog", vary="*"))
lint_red("no-store on a never route that declares validators", "NO-STORE-VALIDATORS", lambda routes, samples: routes["routes"][5].update(validators=True))
lint_red("a per-user route made cacheable by CDN-Cache-Control", "TARGETED-CACHE-CONTROL", _hdr("/account", **{"CDN-Cache-Control": "max-age=600"}))
lint_red("a never-cache route made cacheable by Surrogate-Control", "TARGETED-CACHE-CONTROL", _hdr("/health", **{"surrogate-control": "max-age=60"}))
lint_red("a field-qualified private does not protect a per-user route", "PER-USER-SHARED", _hdr("/account", **{"cache-control": 'private="set-cookie", max-age=60'}))
lint_red("a field-qualified private in capitals does not protect a per-user route", "PER-USER-SHARED", _hdr("/account", **{"cache-control": 'PRIVATE="x", max-age=60'}))
lint_red("a list-valued Cache-Control is read, not taken as empty", "PERSONALISED-DIRECTIVE", _hdr("/account", **{"cache-control": ["private", "s-maxage=600", "max-age=60"]}))
lint_red("mixed-case directive names are still found", "PERSONALISED-DIRECTIVE", _hdr("/account", **{"cache-control": "Private, S-Maxage=600, max-age=60"}))
lint_red("no-store on a route declared with validators", "NO-STORE-VALIDATORS", _hdr("/account", **{"cache-control": "no-store"}))
lint_red("a never-cache route with a max-age", "NEVER-CACHEABLE", _hdr("/health", **{"cache-control": "no-store, max-age=60"}))
lint_red("a never-cache route without no-store", "NEVER-CACHEABLE", _hdr("/health", **{"cache-control": "private"}))
lint_red("the lifetime differs from the intent", "LIFETIME-MISMATCH", _hdr("/catalog", **{"cache-control": "public, s-maxage=600"}))
lint_red("the route is meant to revalidate and emits no validator", "VALIDATORS-MISSING", _drop("/account", "etag"))
@case("lint note: a validator next to no-store on a route that did not declare validators is a note, never a finding")
def _lint_note():
    routes, samples = _lint_docs()
    _sample(samples, "/health")["etag"] = '"h-1"'
    found, notes = lint.lint(routes, samples)
    return None if not found and any(n[0] == "/health" for n in notes) else "findings=%r notes=%r" % (found, notes)


@case("lint note: any route carrying a targeted cache-control header gets a note")
def _lint_targeted_note():
    routes, samples = _lint_docs()
    _sample(samples, "/catalog")["cdn-cache-control"] = "max-age=300"
    found, notes = lint.lint(routes, samples)
    return None if not found and any(n[0] == "/catalog" and "targeted cache control is outside this lint" in n[1] for n in notes) else "findings=%r notes=%r" % (found, notes)


def _cli(routes_text, samples_text):
    d = tempfile.mkdtemp(prefix="lint-dup-")
    try:
        for name, text in (("r.json", routes_text), ("s.json", samples_text)):
            with open(os.path.join(d, name), "w", encoding="utf-8") as f:
                f.write(text)
        return subprocess.run([sys.executable, "-I", "-B", os.path.join(MOD, "scripts", "http_cache_lint.py"), "--routes", os.path.join(d, "r.json"),
                               "--samples", os.path.join(d, "s.json")], capture_output=True, text=True)
    finally:
        shutil.rmtree(d)


_ROUTES = '{"schema": 1, "routes": [{"route": "/account", "audience": "per-user", "max_age": 60}]}'


@case("lint: a duplicate JSON key is refused with exit 2 (the later key must not hide the earlier one)")
def _lint_dup_key():
    hidden = '{"schema": 1, "responses": [{"route": "/account", "headers": {"cache-control": "public, s-maxage=600", "cache-control": "private, max-age=60"}}]}'
    r = _cli(_ROUTES, hidden)
    return None if r.returncode == 2 and "duplicate JSON key" in r.stdout else "rc=%d: %s" % (r.returncode, r.stdout[-200:])


@case("lint: two header names that differ only in case are refused with exit 2")
def _lint_dup_case():
    two = '{"schema": 1, "responses": [{"route": "/account", "headers": {"Cache-Control": "public, s-maxage=600", "cache-control": "private, max-age=60"}}]}'
    r = _cli(_ROUTES, two)
    return None if r.returncode == 2 and "given twice" in r.stdout else "rc=%d: %s" % (r.returncode, r.stdout[-200:])


@case("lint control: the same CLI accepts the honest file without the duplicate")
def _lint_dup_control():
    ok = '{"schema": 1, "responses": [{"route": "/account", "headers": {"cache-control": "private, max-age=60"}}]}'
    r = _cli(_ROUTES, ok)
    return None if r.returncode == 0 and r.stdout.strip().endswith("FINDINGS 0") else "rc=%d: %s" % (r.returncode, r.stdout[-200:])


lint_red("a sample for an undeclared route", "UNDECLARED-ROUTE", lambda routes, samples: samples["responses"].append({"route": "/x", "headers": {"cache-control": "no-store"}}))
lint_red("a declared route has no sample", "NO-SAMPLE", lambda routes, samples: samples["responses"].pop())
lint_green("a public route with a targeted header", _hdr("/catalog", **{"cdn-cache-control": "max-age=300"}))
lint_green("a per-user route whose targeted header says no-store", _hdr("/account", **{"cdn-cache-control": "no-store"}))
lint_green("a list-valued Cache-Control that is honest", _hdr("/account", **{"cache-control": ["private", "max-age=60"]}))
lint_green("mixed-case header and directive names", lambda routes, samples: (_sample(samples, "/account").clear(), _sample(samples, "/account").update({"Cache-Control": "PRIVATE, Max-Age=60", "ETag": '"a-9"'})))
lint_green("header names in capitals and the directive order changed", lambda routes, samples: _sample(samples, "/account").update({"Cache-Control": "max-age=60, private"}) or _sample(samples, "/account").pop("cache-control"))
lint_green("a per-user route with a longer intended lifetime", lambda routes, samples: (routes["routes"][2].update(max_age=120), _hdr("/account", **{"cache-control": "private, max-age=120"})(routes, samples)))
lint_green("a public route that also states max-age next to s-maxage", _hdr("/catalog", **{"cache-control": "public, s-maxage=60, max-age=60, stale-while-revalidate=30, stale-if-error=300"}))
lint_green("a public route varies on two harmless headers", _hdr("/catalog", vary="Accept-Encoding, Accept-Language"))
lint_green("a never-cache route says no-store, max-age=0", _hdr("/health", **{"cache-control": "no-store, max-age=0"}))
lint_green("a per-user private response that sets a cookie", _hdr("/account", **{"set-cookie": "sid=1; HttpOnly"}))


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
    so its own copy of this case is skipped, and it inherits the parent's passed unit tests (also skipped): it must report exactly 2 skipped, which proves it did not assemble again."""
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
        if _UNIT_PASSED:
            env["PATTERNS_UNIT_DIGEST"] = _UNIT_PASSED[-1]
        n = subprocess.run(["bash", os.path.join(dest, "scripts", "tests", "patterns-selftest.sh")], capture_output=True, text=True, env=env)
        last = (n.stdout.strip().splitlines() or [""])[-1]
        if n.returncode != 0 or not re.fullmatch(r"\d+ ok, 0 failed, 2 skipped", last):
            return "the assembled copy's selftest: rc=%d last line %r (want '<N> ok, 0 failed, 2 skipped': the nested assemble case and the unit tests the parent already passed are the two skipped)" % (n.returncode, last)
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
