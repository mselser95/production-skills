"""test_patterns.py -- the reference against every vector, then the reference's mutants.

Run: python3 -I -B patterns/tests/test_patterns.py   (standard library only; it never sleeps, never touches the network)
  * one test per vector, run on the unmutated reference;
  * a green control (the reference copied the same way a mutant is), then every mutant in mutants.py applied to a scratch
    copy: the edit must apply exactly once and the NAMED vector must turn red;
  * every honest variant (a behaviour-preserving edit) must leave every vector green;
  * VECTOR_IDS below must equal the ids in vectors/*.json, so a vector with no test (or a test for a vector that is gone) fails.
"""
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
    ],
    'guards': [
        'guards.big-value-is-served-but-never-cached',
        'guards.value-at-the-cap-is-cached',
        'guards.hot-key-reads-spread-over-the-replicas',
        'guards.write-deletes-every-replica',
        'guards.cold-key-uses-the-plain-key',
    ],
    'negative': [
        'negative.notfound-is-cached-under-its-own-ttl',
        'negative.negative-entry-expires-at-the-short-ttl',
        'negative.create-clears-the-marker',
        'negative.origin-error-is-not-not-found',
        'negative.positive-entries-keep-the-long-ttl',
    ],
    'read_through': [
        'read_through.loads-once-then-hits',
        'read_through.loader-error-propagates-and-is-not-cached',
        'read_through.cache-outage-fails-open',
        'read_through.notfound-is-not-cached-here',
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
    ],
    'ttl_jitter': [
        'ttl_jitter.ttl-stays-inside-the-band',
        'ttl_jitter.ttl-spreads-over-the-band',
        'ttl_jitter.entries-written-together-do-not-expire-together',
        'ttl_jitter.everything-is-gone-after-the-band',
        'ttl_jitter.read-path-fill-uses-jitter',
        'ttl_jitter.no-jitter-config-is-refused',
        'ttl_jitter.jitter-above-the-band-is-refused',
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
    ],
    'write_behind': [
        'write_behind.queue-bound-rejects-with-backpressure',
        'write_behind.same-key-writes-coalesce',
        'write_behind.not-flushed-before-the-interval',
        'write_behind.origin-failure-keeps-the-entry-for-the-next-flush',
        'write_behind.crash-loses-exactly-the-unflushed-writes',
        'write_behind.read-sees-the-acknowledged-write',
    ],
    'write_through': [
        'write_through.write-populates-cache',
        'write_through.failed-commit-leaves-cache-untouched',
        'write_through.older-version-never-replaces-newer',
        'write_through.cache-set-failure-deletes-the-old-value',
    ],
}


def load(path):
    with open(path) as f:
        return json.load(f)


def all_vectors():
    return {fn[:-5]: load(os.path.join(VEC, fn))["vectors"] for fn in sorted(os.listdir(VEC)) if fn.endswith(".json")}


def failing(ref_dir):
    """ids of the vectors that fail on the reference found in ref_dir."""
    ref = runner.load_ref(ref_dir)
    return {v["id"]: p for vs in all_vectors().values() for v in vs for p in [runner.run_vector(v, ref)] if p}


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
        ref = runner.load_ref(REF)
        for fn in sorted(os.listdir(VEC)):
            if fn.endswith(".json"):
                self.assertEqual(runner.validate(load(os.path.join(VEC, fn)), ref.SUBJECTS, fn), [])


class Mutants(unittest.TestCase):
    def test_control_copy_is_green(self):
        d, why = scratch_copy([])
        self.assertIsNone(why)
        try:
            self.assertEqual(failing(os.path.join(d, "ref")), {})
        finally:
            shutil.rmtree(d)


def _vector_test(vid):
    def t(self):
        ref = runner.load_ref(REF)
        vec = next(v for vs in all_vectors().values() for v in vs if v["id"] == vid)
        self.assertEqual(runner.run_vector(vec, ref), [])
    return t


def _mutant_test(name, f, old, new, kills):
    def t(self):
        d, why = scratch_copy([(f, old, new)])
        self.assertIsNone(why, name + ": the mutation did not apply")
        try:
            red = failing(os.path.join(d, "ref"))
        finally:
            shutil.rmtree(d)
        self.assertIn(kills, red, "%s: the mutant is green on %s (red on: %s)" % (name, kills, sorted(red)))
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
