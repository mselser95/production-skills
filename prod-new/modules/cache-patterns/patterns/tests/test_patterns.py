"""test_patterns.py -- the reference against every vector, then the reference's mutants.

Run: python3 -I -B patterns/tests/test_patterns.py   (standard library only; it never sleeps, never touches the network)
  * one test per vector, run on the unmutated reference;
  * a green control (the reference copied the same way a mutant is), then every mutant in mutants.py applied to a scratch
    copy: the edit must apply exactly once and the NAMED vector must turn red;
  * every honest variant (a behaviour-preserving edit) must leave every vector green;
  * VECTOR_IDS below must equal the ids in vectors/*.json, so a vector with no test (or a test for a vector that is gone) fails.
"""
import functools
import importlib.abc
import importlib.util
import itertools
import json
import os
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "ref"))
sys.dont_write_bytecode = True
import mutants  # noqa: E402
import runner  # noqa: E402

# Every mutant and variant loads the whole reference from a scratch copy, and only ONE file of that copy differs from the original. Compiling the
# other five again is most of a mutant's cost, so the code object is kept by the exact bytes of the source (a changed file is another key, so a
# mutated source can never hit the unmutated entry) and executed into a FRESH module object on every load: a code object is immutable and safe to
# share, module state is never shared. Only the public compile() and exec() are used; no importlib internals are replaced.
_CODE = {}
_LOADS = itertools.count()
_SUBMODULES = ("core", "http_cache", "inproc", "matview", "patterns")  # dependency order; an import not yet loaded falls back to the normal loader


class _SourceLoader(importlib.abc.Loader):
    def __init__(self, path):
        self.path = path

    def create_module(self, spec):
        return None

    def exec_module(self, module):
        with open(self.path, "rb") as f:
            data = f.read()
        if data not in _CODE:
            _CODE[data] = compile(data, self.path, "exec", dont_inherit=True)
        exec(_CODE[data], module.__dict__)


def _load(name, path, **kw):
    spec = importlib.util.spec_from_file_location(name, path, loader=_SourceLoader(path), **kw)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def load_ref(ref_dir):
    """runner.load_ref with the compile cache above: the reference in ref_dir as a package under a unique name."""
    name = "cref_%d" % next(_LOADS)
    pkg = _load(name, os.path.join(ref_dir, "__init__.py"), submodule_search_locations=[ref_dir])
    for sub in _SUBMODULES:
        setattr(pkg, sub, _load("%s.%s" % (name, sub), os.path.join(ref_dir, sub + ".py")))
    mod = sys.modules[name + ".patterns"]
    mod.http_cache, mod.matview, mod.inproc = pkg.http_cache, pkg.matview, pkg.inproc
    return mod

REF = os.path.join(HERE, "..", "ref")
VEC = os.path.join(HERE, "..", "vectors")

VECTOR_IDS = {
    'aside': [
        'aside.miss-fills-then-hits',
        'aside.write-deletes-never-sets',
        'aside.stale-set-race-closed-by-lease',
        'aside.stale-set-race-without-guard-leaves-stale-value',
        'aside.delete-after-commit-not-before',
        'aside.racing-writers-never-leave-the-older-value',
        'aside.lost-delete-heals-at-ttl',
        'aside.store-outage-never-fails-a-read',
        'aside.failed-commit-invalidates-nothing',
        'aside.second-reader-does-not-steal-the-lease',
        'aside.dead-lease-holder-expires',
        'aside.unguarded-stale-set-heals-at-ttl',
        'aside.dropped-fill-is-not-an-error',
        'aside.failed-delete-is-not-an-error',
    ],
    'guards': [
        'guards.big-value-is-served-but-never-cached',
        'guards.value-at-the-cap-is-cached',
        'guards.hot-key-reads-spread-over-the-replicas',
        'guards.write-deletes-every-replica',
        'guards.cold-key-uses-the-plain-key',
        'guards.stale-replica-fill-is-refused-by-the-lease',
        'guards.reader-told-the-lease-is-held-serves-without-filling',
        'guards.unguarded-replica-fill-bound-is-the-ttl',
        'guards.undeleted-replica-is-stale-for-at-most-the-ttl',
    ],
    'http': [
        'http.fresh-response-is-a-hit',
        'http.private-response-is-never-served-to-a-second-user',
        'http.no-store-is-never-stored',
        'http.no-cache-is-stored-but-never-used-unvalidated',
        'http.no-cache-revalidation-304-sends-no-body',
        'http.response-with-set-cookie-is-not-stored-under-the-house-rule',
        'http.set-cookie-storage-leaks-the-cookie-to-the-next-user',
        'http.non-200-status-is-not-stored',
        'http.authorized-request-response-without-permission-is-not-stored',
        'http.authorized-request-response-with-public-may-be-shared',
        'http.stored-response-is-not-reused-for-an-authorized-request',
        'http.vary-separates-variants',
        'http.request-lacking-the-varied-header-gets-its-own-variant',
        'http.vary-star-never-matches',
        'http.header-not-named-by-vary-does-not-split-the-cache',
        'http.validation-304-extends-freshness',
        'http.validation-304-updates-the-stored-headers',
        'http.validation-200-replaces-the-stored-response',
        'http.last-modified-validator-is-used-without-an-etag',
        'http.non-storable-replacement-evicts-the-old-copy',
        'http.no-explicit-freshness-is-stale-at-once',
        'http.must-revalidate-forbids-stale-when-the-origin-is-down',
        'http.proxy-revalidate-forbids-stale-serving-too',
        'http.stale-if-error-serves-stale-within-its-window',
        'http.stale-if-error-ends-with-its-window',
        'http.origin-5xx-counts-as-an-error-for-stale-if-error',
        'http.must-revalidate-passes-an-origin-5xx-through',
        'http.no-cache-response-is-never-served-stale-on-error',
        'http.stale-while-revalidate-serves-stale-then-refreshes-in-the-background',
        'http.stale-while-revalidate-asks-the-origin-only-after-the-drain',
        'http.stale-while-revalidate-window-is-bounded',
        'http.stale-while-revalidate-queues-one-validation-per-entry',
        'http.stale-while-revalidate-is-refused-by-must-revalidate',
        'http.failed-background-validation-keeps-the-stale-copy',
        'http.s-maxage-stale-window-needs-the-opt-out',
        'http.s-maxage-forbids-the-stale-window-by-default',
        'http.s-maxage-beats-max-age',
        'http.max-age-beats-expires',
        'http.expires-alone-gives-the-lifetime',
        'http.age-header-reduces-the-remaining-freshness',
        'http.date-header-in-the-past-ages-the-response',
        'http.unsafe-method-invalidates-the-url',
        'http.failed-unsafe-method-invalidates-nothing',
        'http.origin-change-is-invisible-until-the-lifetime-ends',
        'http.request-no-cache-forces-a-validation',
        'http.request-max-age-0-forces-a-validation',
        'http.request-max-age-limits-the-age-served',
        'http.only-if-cached-never-contacts-the-origin',
        'http.only-if-cached-is-not-answered-from-a-stale-copy',
        'http.forced-validation-is-never-answered-with-stale',
        'http.request-no-store-bypasses-the-cache-and-stores-nothing',
        'http.request-no-store-leaves-a-stored-copy-untouched',
        'http.authorized-request-response-with-only-s-maxage-may-be-shared',
        'http.authorized-request-response-with-only-must-revalidate-may-be-shared',
        'http.unsafe-method-removes-every-variant-of-the-url',
        'http.validation-304-refreshes-only-the-matching-variant',
        'http.response-arriving-older-than-its-lifetime-is-stale-at-once',
        'http.stale-while-revalidate-serves-one-second-before-the-edge',
        'http.stale-while-revalidate-edge-is-already-outside',
        'http.stale-while-revalidate-one-second-past-the-edge',
        'http.stale-if-error-serves-one-second-before-the-edge',
        'http.stale-if-error-edge-is-already-outside',
    ],
    'negative': [
        'negative.notfound-is-cached-under-its-own-ttl',
        'negative.negative-entry-expires-at-the-short-ttl',
        'negative.create-clears-the-marker',
        'negative.origin-error-is-not-not-found',
        'negative.positive-entries-keep-the-long-ttl',
        'negative.create-racing-a-marker-write-is-refused',
        'negative.unguarded-marker-bound-is-the-negative-ttl',
        'negative.store-error-is-never-cached-as-absence',
        'negative.store-error-on-a-missing-row-writes-no-marker',
        'negative.an-empty-value-is-data-not-absence',
        'negative.a-reader-told-the-lease-is-held-does-not-fill-a-marker',
    ],
    'read_through': [
        'read_through.loads-once-then-hits',
        'read_through.loader-error-propagates-and-is-not-cached',
        'read_through.cache-outage-fails-open',
        'read_through.notfound-is-not-cached-here',
        'read_through.unguarded-fill-race-bound-is-the-ttl',
    ],
    'stampede': [
        'stampede.single-flight-collapses-a-herd-to-one-load',
        'stampede.single-flight-then-hits',
        'stampede.single-flight-failure-is-shared-but-not-sticky',
        'stampede.lease-lets-one-process-load',
        'stampede.lease-has-a-ttl-so-a-dead-winner-cannot-block',
        'stampede.lease-loser-fails-open-after-the-cap',
        'stampede.xfetch-does-not-refresh-far-from-expiry',
        'stampede.xfetch-refreshes-early-near-expiry',
        'stampede.xfetch-only-one-refresher-in-a-herd',
        'stampede.xfetch-rand-zero-is-clamped',
        'stampede.xfetch-failed-refresh-serves-the-cached-value',
        'stampede.write-voids-the-lease',
        'stampede.late-setter-with-a-voided-lease-is-refused',
        'stampede.lease-fails-open-when-the-lease-service-errors',
        'stampede.late-setter-after-the-wait-cap-is-bounded-by-the-ttl',
    ],
    'swr': [
        'swr.fresh-entry-is-served-without-the-origin',
        'swr.stale-entry-is-served-at-once-and-revalidated-once',
        'swr.no-load-happens-before-the-drain',
        'swr.after-the-drain-the-entry-is-fresh-again',
        'swr.beyond-the-window-the-load-is-synchronous',
        'swr.stale-if-error-serves-within-the-bound',
        'swr.stale-if-error-never-serves-past-its-bound',
        'swr.revalidation-failure-keeps-the-entry',
        'swr.miss-with-origin-down-is-an-error',
        'swr.outage-inside-a-longer-swr-window-serves-up-to-the-swr-bound',
    ],
    'ttl_jitter': [
        'ttl_jitter.ttl-stays-inside-the-band',
        'ttl_jitter.ttl-spreads-over-the-band',
        'ttl_jitter.entries-written-together-do-not-expire-together',
        'ttl_jitter.everything-is-gone-after-the-band',
        'ttl_jitter.read-path-fill-uses-jitter',
        'ttl_jitter.no-jitter-config-is-refused',
        'ttl_jitter.jitter-above-the-band-is-refused',
        'ttl_jitter.upper-edge-reaches-the-top',
        'ttl_jitter.the-injected-source-decides-each-ttl',
        'ttl_jitter.the-lower-fraction-edge-is-accepted',
        'ttl_jitter.the-upper-fraction-edge-is-accepted',
    ],
    'two_tier': [
        'two_tier.second-read-is-served-by-l1',
        'two_tier.l2-hit-fills-l1',
        'two_tier.write-invalidates-every-l1-through-the-bus',
        'two_tier.lost-bus-message-is-bounded-by-the-l1-ttl',
        'two_tier.l1-never-outlives-its-l2-entry',
        'two_tier.l1-is-bounded',
        'two_tier.writer-sees-its-own-write-at-once',
        'two_tier.l1-longer-than-l2-is-refused',
        'two_tier.stale-l2-fill-is-refused-by-the-lease',
        'two_tier.unguarded-l2-fill-leaves-the-old-value-until-the-l2-ttl',
        'two_tier.delayed-invalidation-is-bounded-by-the-l1-ttl',
        'two_tier.delayed-invalidation-arriving-in-time-clears-l1',
        'two_tier.a-reader-told-the-lease-is-held-fills-neither-tier',
    ],
    'write_behind': [
        'write_behind.queue-bound-rejects-with-backpressure',
        'write_behind.same-key-writes-coalesce',
        'write_behind.not-flushed-before-the-interval',
        'write_behind.origin-failure-keeps-the-entry-for-the-next-flush',
        'write_behind.crash-loses-exactly-the-unflushed-writes',
        'write_behind.read-sees-the-acknowledged-write',
        'write_behind.backlog-drains-one-batch-per-interval',
        'write_behind.crash-at-the-bound-loses-the-remaining-backlog',
        'write_behind.big-tick-does-not-delay-the-drain',
        'write_behind.partial-flushes-keep-order-and-coalescing',
        'write_behind.evicted-entry-reads-the-old-row-until-the-ttl',
    ],
    'write_through': [
        'write_through.write-populates-cache',
        'write_through.failed-commit-leaves-cache-untouched',
        'write_through.older-version-never-replaces-newer',
        'write_through.cache-set-failure-deletes-the-old-value',
        'write_through.unguarded-put-bound-is-the-ttl',
        'write_through.tombstone-blocks-an-older-fill-after-the-repair',
        'write_through.evicted-tombstone-lets-an-older-fill-win',
        'write_through.two-writers-whose-puts-arrive-out-of-order-keep-the-newer',
        'write_through.a-tombstone-is-a-miss-and-the-reader-refills-over-it',
        'write_through.a-failed-repair-leaves-the-old-value-until-the-ttl',
    ],
    'in_process': [
        'in_process.least-recently-used-entry-is-evicted-first',
        'in_process.a-weight-bound-evicts-until-the-total-fits',
        'in_process.an-entry-heavier-than-the-bound-is-never-admitted',
        'in_process.expired-entries-go-before-live-ones',
        'in_process.expire-after-write-ignores-reads',
        'in_process.expire-after-access-extends-on-every-read',
        'in_process.expire-after-access-is-capped-by-an-absolute-age',
        'in_process.expire-after-access-without-an-absolute-age-is-refused',
        'in_process.concurrent-misses-run-the-loader-once',
        'in_process.a-load-failure-reaches-every-waiter-and-is-not-cached',
        'in_process.a-failure-is-cached-only-when-configured-and-bounded',
        'in_process.a-slow-load-does-not-block-another-key',
        'in_process.a-finished-load-for-one-key-leaves-the-other-pending',
        'in_process.invalidation-does-not-cross-processes',
        'in_process.a-lost-broadcast-is-bounded-by-the-ttl',
        'in_process.a-delivered-broadcast-clears-the-peers',
        'in_process.a-caller-that-mutates-its-result-cannot-change-the-cache',
        'in_process.without-copying-a-mutation-leaks-into-the-cache',
        'in_process.keys-are-normalised-before-lookup',
        'in_process.an-over-long-key-bypasses-the-cache',
        'in_process.absent-keys-cannot-evict-real-entries',
        'in_process.negative-caching-without-a-bound-is-refused',
        'in_process.an-unbounded-cache-is-refused',
        'in_process.metrics-count-hits-misses-loads-and-evictions-by-cause',
        'in_process.size-and-weight-gauges-follow-the-contents',
        'in_process.invalidation-during-a-load-is-not-overwritten-by-its-result',
        'in_process.a-write-during-a-load-is-not-overwritten-by-its-result',
        'in_process.without-the-fence-the-stale-result-is-stored-until-the-ttl',
        'in_process.a-load-that-overlaps-an-unrelated-invalidation-still-fills',
        'in_process.no-fence-without-a-ttl-is-refused',
        'in_process.a-caller-arriving-after-an-invalidation-does-not-join-the-old-load',
        'in_process.a-detached-load-answers-its-waiters-and-stores-nothing',
        'in_process.no-fence-state-outlives-the-load',
        'in_process.invalidating-before-the-commit-lets-a-load-store-the-old-value',
        'in_process.write-commits-then-invalidates',
        'in_process.expiry-or-eviction-during-a-load-does-not-fence-it',
        'in_process.a-failed-detached-load-refuses-nothing',
    ],
    'materialized_view': [
        'materialized_view.visibility-lag-is-at-most-period-plus-duration',
        'materialized_view.every-read-reports-its-as-of-watermark',
        'materialized_view.an-open-transaction-holds-the-as-of-back',
        'materialized_view.full-rebuild-swaps-whole-or-not-at-all',
        'materialized_view.incremental-batch-becomes-visible-as-a-unit',
        'materialized_view.late-commit-with-an-earlier-position-is-not-skipped',
        'materialized_view.naive-cursor-loses-the-late-commit-until-a-full-rebuild',
        'materialized_view.aborted-transaction-does-not-hold-the-watermark',
        'materialized_view.replayed-older-change-does-not-regress-a-row',
        'materialized_view.delete-keeps-a-tombstone-that-blocks-a-replayed-insert',
        'materialized_view.a-delete-in-the-log-removes-the-row',
        'materialized_view.a-redelivered-aggregate-delta-is-fenced-by-the-watermark',
        'materialized_view.a-second-refresher-is-excluded-by-the-lock',
        'materialized_view.monotonic-swap-discards-a-regressing-refresh',
        'materialized_view.no-exclusion-regresses-the-watermark-and-loses-a-change',
        'materialized_view.a-plain-read-does-not-see-the-readers-own-write',
        'materialized_view.waiting-for-the-watermark-serves-the-write',
        'materialized_view.a-timeout-falls-back-to-the-source',
        'materialized_view.wait-returns-at-once-when-the-watermark-is-already-there',
        'materialized_view.the-error-fallback-never-serves-a-stale-value',
        'materialized_view.failed-refresh-keeps-the-previous-view-serving',
        'materialized_view.metrics-report-age-last-success-rows-and-duration',
        'materialized_view.sum-is-maintained-from-deltas-alone',
        'materialized_view.deleting-the-current-minimum-forces-a-recompute',
        'materialized_view.lowering-the-current-maximum-forces-a-recompute',
        'materialized_view.an-improving-insert-needs-no-scan',
        'materialized_view.a-distinct-count-cannot-be-adjusted-from-a-delta',
    ],
}


@functools.lru_cache(maxsize=None)
def base_ref():
    """The unmutated reference, imported once per run (importing it compiles ~2000 lines: the unit tests used to do it once per vector)."""
    return load_ref(REF)


def load(path):
    with open(path) as f:
        return json.load(f)


@functools.lru_cache(maxsize=None)
def all_vectors():
    """The vector files, read once per run (the tests only read the result)."""
    return {fn[:-5]: load(os.path.join(VEC, fn))["vectors"] for fn in sorted(os.listdir(VEC)) if fn.endswith(".json")}


def failing(ref_dir):
    """ids of the vectors that fail on the reference found in ref_dir."""
    ref = load_ref(ref_dir)
    return {v["id"]: p for vs in all_vectors().values() for v in vs for p in [runner.run_vector(v, ref)] if p}


def run_one(ref_dir, vid):
    """The problems the reference in ref_dir reports for ONE vector (a mutant only has to be red on the vector it names: cheap by construction)."""
    vec = next(v for vs in all_vectors().values() for v in vs if v["id"] == vid)
    return runner.run_vector(vec, load_ref(ref_dir))


def scratch_copy(edits):
    """A copy of ref/ with each (file, old, new) applied; `old` must occur exactly once. -> (dir, problems)"""
    d = tempfile.mkdtemp(prefix="cp-ref-")
    dst = os.path.join(d, "ref")
    shutil.copytree(REF, dst, ignore=shutil.ignore_patterns("__pycache__", "runner.py"))
    for f, old, new in edits:
        p = os.path.join(dst, f)
        with open(p) as fh:
            s = fh.read()
        if s.count(old) != 1 or old == new:
            shutil.rmtree(d)
            return None, "anchor occurs %d times (want exactly 1) or the edit changes nothing: %r" % (s.count(old), old[:60])
        with open(p, "w") as fh:
            fh.write(s.replace(old, new))
    return d, None


class Vectors(unittest.TestCase):
    def test_ids_match_the_files(self):
        self.assertEqual({p: [v["id"] for v in vs] for p, vs in all_vectors().items()}, VECTOR_IDS)

    def test_every_vector_file_is_schema_valid(self):
        ref = base_ref()
        for fn in sorted(os.listdir(VEC)):
            if fn.endswith(".json"):
                self.assertEqual(runner.validate(load(os.path.join(VEC, fn)), ref.SUBJECTS, fn), [])


class Mutants(unittest.TestCase):
    def test_two_loads_of_one_source_share_code_but_not_module_state(self):
        a, b = load_ref(REF), load_ref(REF)
        self.assertIsNot(a, b)
        self.assertIsNot(a.Clock, b.Clock)
        self.assertIsNot(a.CacheAside, b.CacheAside)
        self.assertIs(a.CacheAside._write.__code__, b.CacheAside._write.__code__)  # the compiled code is the shared part
        a.ZZ_STATE = 1
        self.assertFalse(hasattr(b, "ZZ_STATE"), "module globals leaked between two loads")

    def test_a_mutated_source_never_hits_the_unmutated_cache_entry(self):
        base = load_ref(REF)
        d, why = scratch_copy([("patterns.py", mutants.MUTANTS[1][2], mutants.MUTANTS[1][3])])
        self.assertIsNone(why)
        try:
            mut = load_ref(os.path.join(d, "ref"))
        finally:
            shutil.rmtree(d)
        self.assertIsNot(base.CacheAside._write.__code__, mut.CacheAside._write.__code__)
        self.assertIs(base.FakeStore.get.__code__, mut.FakeStore.get.__code__)  # an unchanged file is still the cached code

    def test_control_copy_is_green(self):
        d, why = scratch_copy([])
        self.assertIsNone(why)
        try:
            self.assertEqual(failing(os.path.join(d, "ref")), {})
        finally:
            shutil.rmtree(d)


def _bad_vector(**over):
    """A minimal valid aside vector, with `over` applied: the runner must refuse every typo below, never run it green."""
    v = {"id": "aside.x", "title": "t", "subject": "aside", "config": {"ttl_ms": 1000}, "origin": {"rows": {"k": "v"}},
         "steps": [{"op": "get", "key": "k", "as": "a"}], "expect": {"results": {"a": {"value": "v"}}}}
    v.update(over)
    return v


class Strictness(unittest.TestCase):
    """A typo is a failure, never a green vector."""

    def run_it(self, vec):
        return runner.run_vector(vec, base_ref())

    def test_the_minimal_vector_is_green(self):
        self.assertEqual(self.run_it(_bad_vector()), [])

    def test_unknown_config_key_is_refused(self):
        self.assertTrue(any("schema" in p for p in self.run_it(_bad_vector(config={"ttl_ms": 1000, "gaurd": "none"}))))

    def test_missing_config_key_is_refused(self):
        self.assertTrue(any("schema" in p for p in self.run_it(_bad_vector(config={}))))

    def test_unknown_op_is_refused(self):
        self.assertTrue(any("unknown op" in p for p in self.run_it(_bad_vector(steps=[{"op": "sleep", "ms": 5}]))))

    def test_unknown_expect_key_is_refused(self):
        self.assertTrue(any("unknown expect key" in p for p in self.run_it(_bad_vector(expect={"metricz": {}}))))

    def test_unknown_metric_is_refused_even_when_expected_zero(self):
        self.assertTrue(any("unknown metric" in p for p in self.run_it(_bad_vector(expect={"metrics": {"fill_refusd": 0}}))))

    def test_misspelt_result_field_is_refused_by_the_schema(self):
        doc = {"schema": 2, "pattern": "aside", "vectors": [_bad_vector(expect={"results": {"a": {"eror": None}}})]}
        self.assertTrue(any("unknown field" in e for e in runner.validate(doc, set(base_ref().SUBJECTS))))

    def test_unknown_store_key_is_refused_by_the_schema(self):
        doc = {"schema": 2, "pattern": "aside", "vectors": [_bad_vector(store={"latency": 5})]}
        self.assertTrue(any("unknown store key" in e for e in runner.validate(doc, set(base_ref().SUBJECTS))))

    def test_tasks_must_be_a_list_and_the_schema_version_is_2(self):
        step = {"op": "interleave", "tasks": {"r": {"do": "get", "key": "k"}}, "order": ["r"]}
        doc = {"schema": 2, "pattern": "aside", "vectors": [_bad_vector(steps=[step], expect={})]}
        self.assertTrue(any("LIST" in e for e in runner.validate(doc, set(base_ref().SUBJECTS))))
        doc = {"schema": 1, "pattern": "aside", "vectors": [_bad_vector()]}
        self.assertTrue(any("schema must be 2" in e for e in runner.validate(doc, set(base_ref().SUBJECTS))))

    def test_unknown_call_counter_is_refused_by_the_schema(self):
        doc = {"schema": 2, "pattern": "aside", "vectors": [_bad_vector(expect={"calls": {"origin_loads": 1}})]}
        self.assertTrue(any("unknown counter" in e for e in runner.validate(doc, set(base_ref().SUBJECTS))))


def _http_vector(**over):
    """A minimal valid http vector, with `over` applied."""
    v = {"id": "http.x", "title": "t", "subject": "http_shared_cache", "config": {"strict_s_maxage": False, "set_cookie": "never-store"},
         "origin": {"resources": {"/a": {"headers": {"cache-control": "public, max-age=60"}, "body": "b"}}},
         "steps": [{"op": "request", "url": "/a", "as": "a"}], "expect": {"responses": {"a": {"body": "b"}}}}
    v.update(over)
    return v


class HttpStrictness(unittest.TestCase):
    """The http vectors are strict like the others: a typo is a failure, never a green vector. The ttl_jitter random script is range-checked."""

    def run_it(self, vec):
        return runner.run_vector(vec, base_ref())

    def errs(self, vec):
        return runner.validate({"schema": 2, "pattern": "http", "vectors": [vec]}, set(), "http.json")

    def test_the_minimal_vector_is_green_and_valid(self):
        self.assertEqual(self.run_it(_http_vector()), [])
        self.assertEqual(self.errs(_http_vector()), [])

    def test_unknown_config_key_is_refused(self):
        self.assertTrue(any("schema" in p for p in self.run_it(_http_vector(config={"strict_s_maxage": False, "set_cookie": "never-store", "vary": 1}))))

    def test_missing_config_key_is_refused(self):
        self.assertTrue(any("schema" in p for p in self.run_it(_http_vector(config={"set_cookie": "never-store"}))))

    def test_unknown_step_key_op_and_expect_field_are_refused_by_the_schema(self):
        self.assertTrue(any("unknown key" in e for e in self.errs(_http_vector(steps=[{"op": "request", "url": "/a", "hdrs": {}}]))))
        self.assertTrue(any("unknown op" in e for e in self.errs(_http_vector(steps=[{"op": "sleep", "s": 1}]))))
        self.assertTrue(any("unknown field" in e for e in self.errs(_http_vector(expect={"responses": {"a": {"bdy": "b"}}}))))
        self.assertTrue(any("unknown expect key" in e for e in self.errs(_http_vector(expect={"resposes": {}}))))
        self.assertTrue(any("unknown field" in e for e in self.errs(_http_vector(expect={"origin": {"call": 1}}))))

    def test_upper_case_header_names_and_unknown_methods_are_refused(self):
        self.assertTrue(any("lower case" in e for e in self.errs(_http_vector(steps=[{"op": "request", "url": "/a", "headers": {"Vary": "x"}}]))))
        self.assertTrue(any("method" in e for e in self.errs(_http_vector(steps=[{"op": "request", "url": "/a", "method": "HEAD"}]))))

    def test_a_wrong_expectation_is_red(self):
        self.assertTrue(self.run_it(_http_vector(expect={"responses": {"a": {"body": "other"}}})))

    def test_a_random_script_outside_zero_one_is_refused(self):
        v = {"id": "ttl_jitter.x", "title": "t", "subject": "ttl_jitter", "config": {"base_ttl_ms": 1000, "jitter_frac": 0.15}, "origin": {"rows": {"k": "v"}},
             "rng": [1.5], "steps": [{"op": "get", "key": "k", "as": "a"}], "expect": {"store": {"k": {}}}}
        errs = runner.validate({"schema": 2, "pattern": "ttl_jitter", "vectors": [v]}, set(base_ref().SUBJECTS))
        self.assertTrue(any("rng must be" in e for e in errs))


def _mv_vector(**over):
    """A minimal valid materialized_view vector, with `over` applied."""
    v = {"id": "materialized_view.x", "title": "t", "subject": "materialized_view", "config": {"mode": "incremental"}, "origin": {"rows": {"a": 1}},
         "steps": [{"op": "refresh_start", "r": "r0"}, {"op": "refresh_finish", "r": "r0"}, {"op": "read", "key": "a", "as": "a"}],
         "expect": {"results": {"a": {"value": 1}}}}
    v.update(over)
    return v


def _ip_vector(**over):
    """A minimal valid in_process vector, with `over` applied."""
    v = {"id": "in_process.x", "title": "t", "subject": "in_process_cache", "config": {"max_entries": 2}, "origin": {"rows": {"a": "va"}},
         "steps": [{"op": "get", "key": "a", "as": "a"}], "expect": {"results": {"a": {"value": "va", "source": "loaded"}}}}
    v.update(over)
    return v


class FenceState(unittest.TestCase):
    """The fill fence keeps no per-key state once the loads are done: many distinct keys loaded and invalidated leave nothing behind."""

    def test_no_residual_state_after_many_keys(self):
        n = 300
        steps = [x for i in range(n) for x in ({"op": "start_get", "caller": "c%d" % i, "key": "k%d" % i}, {"op": "invalidate", "key": "k%d" % i})]
        steps += [{"op": "complete_load", "key": "k%d" % i} for i in range(n)]
        vec = _ip_vector(config={"max_entries": 2}, origin={"rows": {"k%d" % i: "v" for i in range(n)}}, steps=steps,
                         expect={"nodes": {"n0": {"inflight": [], "size": 0, "metrics": {"fence_entries": 0, "fill_refused": n}}}})
        self.assertEqual(runner.run_vector(vec, base_ref()), [])
        obs = base_ref().inproc.simulate(vec)
        self.assertEqual(obs["nodes"]["n0"]["inflight"], [])


class SimStrictness(unittest.TestCase):
    """The materialized_view and in_process vectors are strict like the others: a typo is a failure, never a green vector."""

    def run_it(self, vec):
        return runner.run_vector(vec, base_ref())

    def errs(self, vec):
        pattern = vec["id"].split(".")[0]
        return runner.validate({"schema": 2, "pattern": pattern, "vectors": [vec]}, set(), pattern + ".json")

    def test_the_minimal_vectors_are_green_and_valid(self):
        for make in (_mv_vector, _ip_vector):
            self.assertEqual(self.run_it(make()), [])
            self.assertEqual(self.errs(make()), [])

    def test_unknown_and_missing_config_keys_are_refused(self):
        self.assertTrue(any("schema" in p for p in self.run_it(_mv_vector(config={"mode": "full", "cursr": "naive"}))))
        self.assertTrue(any("schema" in p for p in self.run_it(_mv_vector(config={}))))
        self.assertTrue(any("schema" in p for p in self.run_it(_ip_vector(config={"max_entries": 2, "ttl": 5}))))
        self.assertTrue(any("unknown config key" in e for e in self.errs(_ip_vector(config={"max_entries": 2, "ttl": 5}))))
        self.assertTrue(any("missing config key" in e for e in self.errs(_mv_vector(config={}))))

    def test_unknown_op_step_key_expect_key_and_metric_are_refused_by_the_schema(self):
        self.assertTrue(any("unknown op" in e for e in self.errs(_mv_vector(steps=[{"op": "sleep", "ms": 1}]))))
        self.assertTrue(any("unknown key" in e for e in self.errs(_ip_vector(steps=[{"op": "get", "key": "a", "as": "a", "nod": "n0"}]))))
        self.assertTrue(any("unknown expect key" in e for e in self.errs(_ip_vector(expect={"resutls": {}}))))
        self.assertTrue(any("does not report" in e for e in self.errs(_mv_vector(expect={"metrics": {"refresh_failurez": 0}}))))
        self.assertTrue(any("does not report" in e for e in self.errs(_ip_vector(expect={"nodes": {"n0": {"metrics": {"hitz": 1}}}}))))
        self.assertTrue(any("no step produces" in e for e in self.errs(_ip_vector(expect={"results": {"zz": {}}}))))

    def test_a_label_is_used_once(self):
        self.assertTrue(any("used twice" in e for e in self.errs(_ip_vector(steps=[{"op": "get", "key": "a", "as": "a"}, {"op": "get", "key": "a", "as": "a"}]))))

    def test_a_wrong_expectation_is_red(self):
        self.assertTrue(self.run_it(_mv_vector(expect={"results": {"a": {"value": 2}}})))
        self.assertTrue(self.run_it(_ip_vector(expect={"results": {"a": {"value": "vb"}}})))

    def test_two_open_transactions_on_one_key_are_refused(self):
        steps = [{"op": "begin", "tx": "t1", "writes": {"a": 2}}, {"op": "begin", "tx": "t2", "writes": {"a": 3}}]
        self.assertTrue(any("schema" in p for p in self.run_it(_mv_vector(steps=steps, expect={"view": {"built": False}}))))

    def test_an_automatic_refresher_owns_the_schedule(self):
        v = _mv_vector(config={"mode": "full", "auto_refresh": True})
        self.assertTrue(any("schema" in p for p in self.run_it(v)))

    def test_a_refused_config_passes_only_when_the_vector_expects_it(self):
        v = _ip_vector(config={"max_entries": 0})
        self.assertTrue(any("config refused" in p for p in self.run_it(v)))
        v = dict(_ip_vector(config={"max_entries": 0}), expect_config_error=True)
        self.assertEqual(self.run_it(v), [])


def _vector_test(vid):
    def t(self):
        ref = base_ref()
        vec = next(v for vs in all_vectors().values() for v in vs if v["id"] == vid)
        self.assertEqual(runner.run_vector(vec, ref), [])
    return t


def _mutant_test(name, f, old, new, kills):
    def t(self):
        self.assertFalse(old.lstrip().startswith("#"), name + ": the anchor starts inside a comment: a mutation must edit code")
        d, why = scratch_copy([(f, old, new)])
        self.assertIsNone(why, name + ": the mutation did not apply")
        try:
            problems = run_one(os.path.join(d, "ref"), kills)
        finally:
            shutil.rmtree(d)
        self.assertTrue(problems, "%s: the mutant is green on %s" % (name, kills))
        by_assertion = [p for p in problems if not p.startswith("crash ")]
        if name in mutants.CRASH_EXPECTED:
            self.assertFalse(by_assertion, "%s: annotated crash-expected, but it fails an expectation now: remove it from CRASH_EXPECTED" % name)
        else:
            self.assertTrue(by_assertion, "%s: red only by a crash (%s): make it fail an expectation, or annotate it in CRASH_EXPECTED" % (name, problems[0][:120]))
    return t


def _variant_test(name, f, old, new):
    def t(self):
        d, why = scratch_copy([(f, old, new)])
        self.assertIsNone(why, name + ": the variant did not apply")
        try:
            red = failing(os.path.join(d, "ref"))
        finally:
            shutil.rmtree(d)
        self.assertEqual(red, {}, "%s: an honest variant turned vectors red" % name)
    return t


for _p, _ids in VECTOR_IDS.items():
    for _id in _ids:
        setattr(Vectors, "test_vector_" + _id.replace(".", "__").replace("-", "_"), _vector_test(_id))
for _m in mutants.MUTANTS:
    setattr(Mutants, "test_mutant_" + _m[0].replace("-", "_"), _mutant_test(*_m))
for _v in mutants.VARIANTS:
    setattr(Mutants, "test_green_variant_" + _v[0].replace("-", "_"), _variant_test(*_v))

if __name__ == "__main__":
    unittest.main(verbosity=1)
