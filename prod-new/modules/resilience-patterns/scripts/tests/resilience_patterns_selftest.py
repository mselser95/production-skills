"""resilience_patterns_selftest.py -- the cases behind resilience-patterns-selftest.sh. See that file's header."""
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
MOD = os.path.dirname(os.path.dirname(HERE))
spec = importlib.util.spec_from_file_location("resilience_patterns_check_under_test", os.path.join(MOD, "scripts", "resilience_patterns_check.py"))
chk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chk)

CASES = []  # (name, function returning None when the case holds else the reason it does not, precondition or None)
SCRATCH = []  # one scratch root for the whole run (Go build cache lives here so mutants share the compiled standard library)


def have(tool):
    return lambda: shutil.which(tool) is not None


def scratch():
    if not SCRATCH:
        SCRATCH.append(tempfile.mkdtemp(prefix="resilience-selftest-"))
    return SCRATCH[0]


def fresh():
    d = tempfile.mkdtemp(prefix="c-", dir=scratch())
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
    t = rd(root, rel)
    assert t.count(old) >= 1, "%r not found in %s" % (old[:50], rel)
    wr(root, rel, t.replace(old, new, count))


G, P, D, O = "resilience/go/", "resilience/py/resilience/", "resilience/docs/", "resilience/observability/"


def red(name, rule, mutate):
    def fn():
        d = fresh()
        try:
            mutate(d)
        except AssertionError as e:
            return "the mutation did not apply: %s" % e
        found = chk.check(d, rule)
        if not any(r == rule for r, _ in found):
            return "expected FAIL %s, got %r" % (rule, found[:3])
        return None
    CASES.append(("%s: %s" % (rule, name), fn, None))


def green(name, mutate):
    def fn():
        d = fresh()
        try:
            mutate(d)
        except AssertionError as e:
            return "the edit did not apply: %s" % e
        found = chk.check(d)
        return None if not found else "an honest edit failed the check: %r" % found[:3]
    CASES.append(("GREEN %s" % name, fn, None))


def case(name, pre=None):
    def deco(fn):
        CASES.append((name, fn, pre))
        return fn
    return deco


@case("control: the real module is clean, through the shell wrapper")
def _control():
    r = subprocess.run(["bash", os.path.join(MOD, "scripts", "resilience-patterns-check.sh")], capture_output=True, text=True)
    last = r.stdout.strip().splitlines()[-1:] or [""]
    return None if r.returncode == 0 and last[0] == "resilience-patterns-check: FAIL 0" else "rc=%d: %s" % (r.returncode, r.stdout[-200:])


@case("usage: an unknown rule is exit 2")
def _usage():
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(MOD, "scripts", "resilience_patterns_check.py"), "--only", "NOPE"], capture_output=True, text=True)
    return None if r.returncode == 2 else "rc=%d" % r.returncode


# ---- static rules: each broken once ------------------------------------------------------------------------------------------------
red("Go retry site stops consulting the gate", "RETRYSITE", lambda d: edit(d, G + "retry.go", "!mayRetry(req) || ", ""))
red("Python retry site stops consulting the gate", "RETRYSITE", lambda d: edit(d, P + "retry.py", "not may_retry(req) or ", ""))
red("a sleep in the breaker without a retry-site marker", "RETRYSITE", lambda d: edit(d, G + "breaker.go", "\tb.mu.Lock()\n\tdefer b.mu.Unlock()\n\treturn b.state", "\tb.Clock.Sleep(1)\n\tb.mu.Lock()\n\tdefer b.mu.Unlock()\n\treturn b.state"))
red("the Python retry marker is deleted", "RETRYSITE", lambda d: edit(d, P + "retry.py", "# resilience:retry-site", "# a comment"))
red("hedge stops consulting the idempotent flag", "RETRYSITE", lambda d: edit(d, P + "hedge.py", "if not req.idempotent:", "if False:"))
red("Go loop with no bound", "UNBOUNDED", lambda d: edit(d, G + "retry.go", "for attempt := 0; attempt < max; attempt++ {", "for {"))
red("Python while True", "UNBOUNDED", lambda d: edit(d, P + "retry.py", "for attempt in range(attempts):", "while True:"))
red("Go call loses its marker", "OUTBOUND", lambda d: edit(d, G + "bulkhead.go", " // resilience:outbound deadline=dl", ""))
red("Python call declares a deadline it does not pass", "OUTBOUND", lambda d: edit(d, P + "breaker.py", "call(dl)  # resilience:outbound deadline=dl", "call(None)  # resilience:outbound deadline=dl"))
red("Go call declares one name and passes another", "OUTBOUND", lambda d: edit(d, G + "retry.go", "call(ctx, child) // resilience:outbound deadline=child", "call(ctx, dl) // resilience:outbound deadline=child"))
red("an unmarked call of the downstream is added", "OUTBOUND", lambda d: edit(d, P + "shed.py", "        metrics.inc(self.obs, metrics.ADMITTED", "        call(dl)\n        metrics.inc(self.obs, metrics.ADMITTED"))
red("Go reference sleeps for real", "TIME", lambda d: edit(d, G + "bulkhead.go", "\tselect {\n\tcase b.slots <- struct{}{}:\n\t\treturn nil\n\tdefault:", "\ttime.Sleep(1)\n\tselect {\n\tcase b.slots <- struct{}{}:\n\t\treturn nil\n\tdefault:"))
red("Python reference imports time", "TIME", lambda d: edit(d, P + "hedge.py", "import queue\n", "import queue\nimport time\n"))
red("a Go test reads the wall clock", "TIME", lambda d: edit(d, G + "resilience_test.go", "var errBoom = errors.New(\"boom\")", "var errBoom = errors.New(\"boom\")\nvar _ = time.Now()"))
red("go.mod grows a dependency", "HERMETIC", lambda d: edit(d, G + "go.mod", "go 1.24", "go 1.24\n\nrequire example.invalid/x v1.0.0"))
red("Python imports a third-party package", "HERMETIC", lambda d: edit(d, P + "shed.py", "import threading\n", "import threading\nimport requests\n"))
red("a package module named like a stdlib module", "SHADOW", lambda d: wr(d, P + "json.py", "X = 1\n"))
red("a property is dropped from the Go tests", "PROPS", lambda d: edit(d, G + "resilience_test.go", "func TestShedOverload(", "func testShedOverloadOff("))
red("a property is dropped from the Python tests", "PROPS", lambda d: edit(d, "resilience/py/tests/test_resilience.py", "def test_shed_overload(", "def not_a_test_shed_overload("))
red("a Go-only test appears", "PROPS", lambda d: edit(d, G + "resilience_test.go", "func TestShedOverload(", "func TestOnlyInGo(t *testing.T) {}\n\nfunc TestShedOverload("))
red("a properties row is deleted", "PROPS", lambda d: wr(d, "resilience/properties.tsv", "".join(l for l in rd(d, "resilience/properties.tsv").splitlines(True) if not l.startswith("shed_overload\t"))))
red("a doc loses a section", "DOCS", lambda d: edit(d, D + "retry.md", "## When NOT to use", "## Others"))
red("a doc cites a property that is not there", "DOCS", lambda d: edit(d, D + "hedge.md", "`hedge_respects_its_budget`", "`hedge_is_magic`"))
red("a doc is missing", "DOCS", lambda d: os.remove(os.path.join(d, D + "shed.md")))
red("Go bulkhead stops stopping its timer", "TIMER", lambda d: edit(d, G + "bulkhead.go", "defer stop() // admitted early", "// admitted early"))
red("Python hedge stops cancelling its timer", "TIMER", lambda d: edit(d, P + "hedge.py", "timer.cancel()", "pass"))
red("Go budget Withdraw loses its lock", "LOCK", lambda d: edit(d, G + "retry.go", "func (b *RetryBudget) Withdraw() bool {\n\tb.mu.Lock()\n\tdefer b.mu.Unlock()\n", "func (b *RetryBudget) Withdraw() bool {\n"))
red("Python budget deposit loses its lock", "LOCK", lambda d: edit(d, P + "retry.py", "        with self._lock:\n            self.tokens = min", "        if True:\n            self.tokens = min"))
red("the shared header vectors lose cases", "VECTORS", lambda d: wr(d, "resilience/vectors/timeout_header.json", '{"max_ms": 30000, "cases": []}'))
red("the Python suite stops reading the shared vectors", "VECTORS", lambda d: edit(d, "resilience/py/tests/test_resilience.py", "timeout_header.json", "other.json"))
red("an alert uses a metric nobody emits", "METRICS", lambda d: edit(d, O + "alerts.yml", "resilience_retries_total", "resilience_bogus_total"))
red("Python metrics lose a name", "METRICS", lambda d: edit(d, P + "metrics.py", 'HEDGES = "resilience_hedges_total"', 'HEDGES = "resilience_hedges_total_py"'))
red("an alert is renamed", "ALERTS", lambda d: edit(d, O + "alerts.yml", "alert: ResilienceShedRate", "alert: ResilienceShedding"))
red("the silent promtool case of an alert is removed", "ALERTS", lambda d: edit(d, O + "alerts.test.yml", "alertname: ResilienceRetryRatio\n        exp_alerts: []", "alertname: ResilienceRetryRatio\n        exp_alerts:\n          - exp_labels: {severity: ticket, dependency: pay}"))

green("a comment is added to a reference file", lambda d: edit(d, G + "retry.go", "// mayRetry is the single gate", "// (clarified) mayRetry is the single gate"))
green("a new helper with no call and no loop", lambda d: edit(d, P + "shed.py", "class Shedder:", "def noop():\n    return 1\n\n\nclass Shedder:"))
green("a doc paragraph is added", lambda d: edit(d, D + "bulkhead.md", "## Source", "Extra note.\n\n## Source"))

# ---- the suites, and mutations of the reference they must catch --------------------------------------------------------------------------


def env(race=False):
    s = scratch()
    e = dict(os.environ, GOCACHE=os.path.join(s, "gocache"), GOPATH=os.path.join(s, "gopath"), HOME=s, CGO_ENABLED="0",
             GOFLAGS="-mod=readonly", PYTHONDONTWRITEBYTECODE="1")
    e["CGO_ENABLED"] = "1" if race else "0"
    return e


def cgo():
    """-race needs cgo and a C compiler; without them the race mutant is SKIPPED, never counted ok."""
    return shutil.which("go") is not None and shutil.which("gcc") is not None and subprocess.run(["go", "env", "CGO_ENABLED"], capture_output=True, text=True).stdout.strip() == "1"


# The standard library is compiled once per flavour into the shared cache; without optimisation or inlining that is ~40 % less CPU, and the
# tests (timing at millisecond scale, assertions on behaviour) do not depend on either. The same flags go to warm() and to every case, or the
# cache key differs and the warm-up is wasted. -s -w drops symbols and DWARF from the linked test binary (less link work, same behaviour).
FAST = ["-gcflags=all=-N -l", "-ldflags=-s -w"]


def go_test(d, run=None, timeout="25s", race=False):
    cmd = ["go", "test", "-count=1", "-vet=off"] + FAST + ["-timeout", timeout] + (["-race"] if race else [])
    if run:
        cmd += ["-run", "^%s$" % run]
    r = subprocess.run(cmd + ["./..."], cwd=os.path.join(d, "resilience/go"), env=env(race), capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def warm():
    """Compile the standard library and the test dependencies ONCE, serially per flavour, before the 4-wide pool: parallel cold builds each
    redo the same work (about 20 s of CPU) and the cache only helps the cases that start after the first finishes."""
    if not have("go")():
        return
    d = fresh()
    flavours = [False] + ([True] if cgo() else [])

    def one(race):
        cmd = ["go", "test", "-c", "-vet=off"] + FAST + ["-o", os.devnull] + (["-race"] if race else [])
        subprocess.run(cmd, cwd=os.path.join(d, "resilience/go"), env=env(race), capture_output=True)
    with ThreadPoolExecutor(max_workers=2) as p:
        list(p.map(one, flavours))


def py_test(d, name=None):
    target = ["tests.test_resilience.T.%s" % name] if name else ["discover", "-s", "tests", "-t", "."]
    r = subprocess.run([sys.executable, "-B", "-m", "unittest"] + target, cwd=os.path.join(d, "resilience/py"), env=env(), capture_output=True, text=True, timeout=40)
    return r.returncode, r.stdout + r.stderr


@case("suite: the Go tests pass on the real reference (control)", have("go"))
def _go_ctl():
    d = fresh()
    rc, out = go_test(d)
    return None if rc == 0 else out[-300:]


@case("suite: the Python tests pass on the real reference (control)")
def _py_ctl():
    d = fresh()
    rc, out = py_test(d)
    return None if rc == 0 else out[-300:]


@case("suite: Go and Python run the same number of tests as properties.tsv lists", have("go"))
def _counts():
    d = fresh()
    n = len([ln for ln in rd(d, "resilience/properties.tsv").splitlines() if ln.strip() and not ln.startswith("#")])
    r = subprocess.run(["go", "test", "-count=1", "-vet=off"] + FAST + ["-v", "./..."], cwd=os.path.join(d, "resilience/go"), env=env(), capture_output=True, text=True)
    g = len(re.findall(r"^--- PASS: Test", r.stdout, re.M))
    rc, pout = py_test(d)
    p = int(re.search(r"Ran (\d+) tests", pout).group(1))
    return None if g == p == n else "go %d, python %d, properties %d" % (g, p, n)


# (name, language, file, old, new, the test that must go red)
MUTANTS = [
    ("no jitter: the wait is the ceiling", "go", G + "retry.go", "return time.Duration(r * float64(ceil))", "return ceil", "TestBackoffIsJittered"),
    ("no jitter: the wait is the ceiling", "py", P + "retry.py", "return r * ceil", "return ceil", "test_backoff_is_jittered"),
    ("no cap on the backoff ceiling", "go", G + "retry.go", "c > 0 && c < ceil", "c > 0", "TestBackoffWithinBounds"),
    ("the retry budget never refuses", "go", G + "retry.go", "if b.tokens < 1 {", "if false {", "TestRetryBudgetCapsRetries"),
    ("the retry budget never refuses", "py", P + "retry.py", "if self.tokens < 1:", "if False:", "test_retry_budget_caps_retries"),
    ("the retry gate is always open", "go", G + "retry.go", 'return req.Idempotent || req.IdempotencyKey != ""', "return true", "TestNonIdempotentNeverRetried"),
    ("the retry gate is always open", "py", P + "retry.py", 'return req.idempotent or req.idempotency_key != ""', "return True", "test_non_idempotent_never_retried"),
    ("the retry gate ignores the key", "go", G + "retry.go", 'return req.Idempotent || req.IdempotencyKey != ""', "return req.Idempotent", "TestKeyedWriteRetriedWithOneKeyExecutesOnce"),
    ("the retry gate ignores the key", "py", P + "retry.py", 'return req.idempotent or req.idempotency_key != ""', "return req.idempotent", "test_keyed_write_retried_with_one_key_executes_once"),
    ("the child deadline is not clipped to the parent", "go", G + "deadline.go", "if want <= 0 || want > rem {", "if want <= 0 {", "TestDeadlineChildNeverExceedsParent"),
    ("the child deadline is not clipped to the parent", "py", P + "deadline.py", "if want is None or want <= 0 or want > rem:", "if want is None or want <= 0:", "test_deadline_child_never_exceeds_parent"),
    ("the header rounds up", "py", P + "deadline.py", "int(self.remaining(now) * 1000)", "int(self.remaining(now) * 1000) + 5", "test_deadline_header_round_trip_never_extends"),
    ("the breaker opens one failure late", "go", G + "breaker.go", "b.fails >= b.Threshold", "b.fails > b.Threshold", "TestBreakerOpensAfterThreshold"),
    ("the breaker opens one failure late", "py", P + "breaker.py", "self._fails >= self.threshold", "self._fails > self.threshold", "test_breaker_opens_after_threshold"),
    ("the breaker never refuses", "go", G + "breaker.go", "if b.Clock.Now().Sub(b.openedAt) < b.Cooldown {", "if false {", "TestBreakerRefusesFastWhileOpen"),
    ("the breaker never refuses", "py", P + "breaker.py", "if self.clock.now() - self._opened_at < self.cooldown:", "if False:", "test_breaker_refuses_fast_while_open"),
    ("half-open admits every caller", "go", G + "breaker.go", "if b.probing {", "if false {", "TestBreakerAdmitsOneProbeOnly"),
    ("half-open admits every caller", "py", P + "breaker.py", "if self._probing:", "if False:", "test_breaker_admits_one_probe_only"),
    ("a success does not reset the failure count", "py", P + "breaker.py", "self._fails, self._probing = 0, False", "self._probing = False", "test_breaker_success_resets_the_count"),
    ("the bulkhead admits max + 1", "go", G + "bulkhead.go", "make(chan struct{}, max)", "make(chan struct{}, max+1)", "TestBulkheadNeverExceedsMax"),
    ("the bulkhead admits max + 1", "py", P + "bulkhead.py", "self._free, self._waiting = maximum, 0", "self._free, self._waiting = maximum + 1, 0", "test_bulkhead_never_exceeds_max"),
    ("the shedder admits limit + 1", "go", G + "shed.go", "s.inflight.Add(1) > s.Limit", "s.inflight.Add(1) > s.Limit+1", "TestShedOverload"),
    ("the shedder admits limit + 1", "py", P + "shed.py", "self._inflight + 1 > self.limit", "self._inflight + 1 > self.limit + 1", "test_shed_overload"),
    ("the shedder ignores a deadline it cannot meet", "go", G + "shed.go", "if dl.Remaining(now) < s.MinService {", "if false {", "TestShedDeadlineThatCannotBeMet"),
    ("hedging a request that is not idempotent", "go", G + "hedge.go", "if !req.Idempotent {", "if false {", "TestHedgeOnlyForIdempotentRequests"),
    ("hedging a request that is not idempotent", "py", P + "hedge.py", "if not req.idempotent:", "if False:", "test_hedge_only_for_idempotent_requests"),
    ("the hedge does not cancel the loser", "go", G + "hedge.go", "defer cancel() // cancels the loser", "_ = cancel", "TestHedgeFiresAfterDelayAndCancelsLoser"),
    ("the hedge does not cancel the loser", "py", P + "hedge.py", "        cancelled.set()  # and the loser", "        pass  # and the loser", "test_hedge_fires_after_delay_and_cancels_loser"),
    ("the hedge ignores its budget", "go", G + "hedge.go", "launched < 2 && (budget == nil || budget.Withdraw())", "launched < 2", "TestHedgeRespectsItsBudget"),
    ("the hedge ignores its budget", "py", P + "hedge.py", "(budget is None or budget.withdraw())", "True", "test_hedge_respects_its_budget"),
    ("the retry budget takes no lock (run under -race)", "gorace", G + "retry.go", "func (b *RetryBudget) Withdraw() bool {\n\tb.mu.Lock()\n\tdefer b.mu.Unlock()\n", "func (b *RetryBudget) Withdraw() bool {\n", "TestRetryBudgetConcurrentWithdrawNeverOverdraws"),
    ("the retry budget takes no lock", "py", P + "retry.py", "        with self._lock:\n            if self.tokens < 1:\n                return False\n            self.tokens -= 1\n            return True", "        if True:\n            if self.tokens < 1:\n                return False\n            self.tokens -= 1\n            return True", "test_retry_budget_withdraw_interleaved_at_the_check_never_overdraws"),
    ("expired keys are never evicted", "go", G + "idempotency.go", "\ts.prune(s.Clock.Now())\n", "", "TestIdempotencyStoreEvictsExpiredOnInsert"),
    ("expired keys are never evicted", "py", P + "idempotency.py", "            self._prune(self.clock.now())\n", "            pass\n", "test_idempotency_store_evicts_expired_on_insert"),
    ("the store has no cap", "go", G + "idempotency.go", "if s.MaxEntries > 0 && len(s.m) >= s.MaxEntries {", "if false {", "TestIdempotencyStoreCapRefusesNewKeysNotLiveOnes"),
    ("the store has no cap", "py", P + "idempotency.py", "elif self.max_entries > 0 and len(self._m) >= self.max_entries:", "elif False:", "test_idempotency_store_cap_refuses_new_keys_not_live_ones"),
    ("the bulkhead leaks its deadline timer", "go", G + "bulkhead.go", "defer stop() // admitted early", "_ = stop // admitted early", "TestBulkheadTimersStoppedWhenAdmittedEarly"),
    ("the bulkhead leaks its deadline timer", "py", P + "bulkhead.py", "                expired.cancel()  #", "                pass  #", "test_bulkhead_timers_stopped_when_admitted_early"),
    ("the hedge leaks its delay timer", "go", G + "hedge.go", "\tdefer stopTimer()", "\t_ = stopTimer", "TestHedgeTimersAndGoroutinesDoNotLeak"),
    ("the hedge leaks its delay timer", "py", P + "hedge.py", "        timer.cancel()  # the timer", "        pass  # the timer", "test_hedge_timers_and_goroutines_do_not_leak"),
    ("a cancelled real timer keeps its thread", "py", P + "env.py", "            self.timer.cancel()\n        if self._owner", "            pass\n        if self._owner", "test_bulkhead_timers_stopped_when_admitted_early"),
    ("the incoming deadline is not clamped", "go", G + "deadline.go", "if huge || ms > capMs {", "if huge {", "TestDeadlineHeaderIsClamped"),
    ("the incoming deadline is not clamped", "py", P + "deadline.py", "min(ms, cap_ms) / 1000.0", "ms / 1000.0", "test_deadline_header_is_clamped"),
    ("prune evicts a key whose first request is still running", "go", G + "idempotency.go", "\t\tif cur.running {\n", "\t\tif false {\n", "TestIdempotencyStoreHungFnKeepsItsKeyUntilItFinishes"),
    ("prune evicts a key whose first request is still running", "py", P + "idempotency.py", "            if e[\"running\"]:\n                if not e[\"done\"]:", "            if False:\n                if not e[\"done\"]:", "test_idempotency_store_hung_fn_keeps_its_key_until_it_finishes"),
    ("a panicking first request is not finished", "go", G + "idempotency.go", "if !finished {", "if !finished && false {", "TestIdempotencyStorePanickingFnLeavesTheKeyFinished"),
    ("a raising first request is not finished", "py", P + "idempotency.py", "            if not finished:", "            if False:", "test_idempotency_store_panicking_fn_leaves_the_key_finished"),
    ("an in-flight key has no maximum lifetime", "go", G + "idempotency.go", "expires: s.Clock.Now().Add(s.inFlightLimit())", "expires: s.Clock.Now().Add(1000 * time.Hour)", "TestIdempotencyStoreHungFnKeepsItsKeyUntilItFinishes"),
    ("an in-flight key has no maximum lifetime", "py", P + "idempotency.py", "self.clock.now() + self.max_in_flight}", "self.clock.now() + 10 ** 9}", "test_idempotency_store_hung_fn_keeps_its_key_until_it_finishes"),
    ("the header digit run is converted before clamping", "go", G + "deadline.go", "if len(s) > maxHeaderDigits {", "if false {", "TestDeadlineHeaderStrictSharedVectors"),
    ("the header digit run is converted before clamping", "py", P + "deadline.py", "    if len(s) > MAX_HEADER_DIGITS:", "    if False:", "test_deadline_header_strict_shared_vectors"),
    ("the header is not clamped in integer milliseconds", "go", G + "deadline.go", "if huge || ms > capMs {", "if huge {", "TestDeadlineHeaderStrictSharedVectors"),
    ("the header is not clamped in integer milliseconds", "py", P + "deadline.py", "min(ms, cap_ms) / 1000.0", "ms / 1000.0", "test_deadline_header_strict_shared_vectors"),
    ("the header parser accepts signs and spaces", "go", G + "deadline.go", "if h[i] < '0' || h[i] > '9' {", "if false {", "TestDeadlineHeaderStrictSharedVectors"),
    ("the header parser accepts signs and spaces", "py", P + "deadline.py", " or not set(h) <= _DIGITS", "", "test_deadline_header_strict_shared_vectors"),
    ("a duplicate key runs the write again", "go", G + "idempotency.go", "if e, ok := s.m[key]; ok {", "if e, ok := s.m[key]; ok && false {", "TestIdempotencyStoreRules"),
    ("a duplicate key runs the write again", "py", P + "idempotency.py", "            if e is not None:\n                seen =", "            if False:\n                seen =", "test_idempotency_store_rules"),
]


def mutant(name, lang, rel, old, new, test):
    def fn():
        d = fresh()
        try:
            edit(d, rel, old, new)
        except AssertionError as e:
            return "the mutation did not apply: %s" % e
        if lang in ("go", "gorace"):
            rc, out = go_test(d, run=test, timeout="15s", race=(lang == "gorace"))
            return None if rc != 0 and test in out else "the mutant survived or failed elsewhere (rc=%d): %s" % (rc, out[-200:])
        rc, out = py_test(d, test)
        return None if rc != 0 and test in out else "the mutant survived or failed elsewhere (rc=%d): %s" % (rc, out[-200:])
    CASES.append(("MUTANT %s %s -> %s red" % (lang, name, test), fn, have("go") if lang == "go" else cgo if lang == "gorace" else None))


for m in MUTANTS:
    mutant(*m)


def noop(lang):
    def fn():
        d = fresh()
        if lang == "go":
            edit(d, G + "retry.go", "package resilience", "package resilience\n\n// a comment changes nothing")
            rc, out = go_test(d)
        else:
            edit(d, P + "retry.py", "from dataclasses", "# a comment changes nothing\nfrom dataclasses")
            rc, out = py_test(d)
        return None if rc == 0 else "a no-op edit turned the suite red, so the mutant rows prove nothing: %s" % out[-200:]
    CASES.append(("MUTANT no-op survives (%s): a comment leaves the suite green" % lang, fn, have("go") if lang == "go" else None))


noop("go")
noop("py")


def promtool(sub):
    def fn():
        r = subprocess.run(["promtool", sub, "rules", "alerts.yml" if sub == "check" else "alerts.test.yml"], cwd=os.path.join(MOD, O), capture_output=True, text=True)
        return None if r.returncode == 0 else r.stdout[-300:] + r.stderr[-300:]
    CASES.append(("promtool %s rules on the alerts" % sub, fn, have("promtool")))


promtool("check")
promtool("test")


@case("promtool: a weakened threshold turns the alert tests red", have("promtool"))
def _promtool_mut():
    d = fresh()
    edit(d, O + "alerts.yml", "> 0.05", "> 0.5")
    r = subprocess.run(["promtool", "test", "rules", "alerts.test.yml"], cwd=os.path.join(d, O), capture_output=True, text=True)
    return None if r.returncode != 0 else "the weakened alert still passed its tests"


@case("hygiene: the run leaves the module tree without bytecode or build output")
def _clean():
    bad = []
    for root, dirs, files in os.walk(MOD):
        bad += [os.path.join(root, n) for n in dirs + files if n in ("__pycache__",) or n.endswith((".pyc", ".test"))]
    return None if not bad else "stray files: %s" % bad[:3]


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
    try:
        todo = [(n, f) for n, f, pre in cases if pre is None or pre()]
        if len(todo) > 8:
            warm()

        def run(item):
            name, fn = item
            try:
                return name, fn()
            except Exception as e:  # a crash inside a case is that case's failure, never the run's
                return name, "%s: %s" % (type(e).__name__, e)
        for n, f, pre in cases:
            if pre is not None and not pre():
                print("SKIP %s" % n)
        with ThreadPoolExecutor(max_workers=4) as pool:  # cases only touch their own scratch copy; the Go build cache is safe to share
            for name, why in pool.map(run, todo):
                if why is None:
                    ok += 1
                    print("ok   %s" % name, flush=True)
                else:
                    bad += 1
                    print("FAIL %s: %s" % (name, why), flush=True)
    finally:
        for s in SCRATCH:
            shutil.rmtree(s, ignore_errors=True)
    print("%d ok, %d failed, %d skipped" % (ok, bad, skipped))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
