import itertools
import random
import unittest
from graphs import has_cycle, reachable, shortest_path


def oracle_path(g, src, dst):
    best = None
    nodes = set(g) | {v for vs in g.values() for v in vs}

    def walk(u, path):
        nonlocal best
        if best is not None and len(path) > len(best):
            return
        if u == dst:
            if best is None or (len(path), path) < (len(best), best):
                best = list(path)
            return
        for v in g.get(u, ()):
            if v not in path:
                walk(v, path + [v])

    walk(src, [src])
    return best


def random_graph(rng, n):
    g = {}
    for u in range(n):
        if rng.random() < 0.85:
            g[u] = [rng.randrange(n) for _ in range(rng.randint(0, 3))]
    return g


class TestGraphs(unittest.TestCase):
    # provenance: candidate
    # verifies: GR-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_fewest_edges_and_trivial_cases(self):
        g = {"a": ["b", "d"], "b": ["c"], "c": ["e"], "d": ["e"], "e": []}
        self.assertEqual(shortest_path(g, "a", "e"), ["a", "d", "e"])
        self.assertEqual(shortest_path(g, "a", "a"), ["a"])
        self.assertEqual(shortest_path(g, "b", "e"), ["b", "c", "e"])

    # provenance: candidate
    # verifies: GR-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_unreachable_is_none_and_sinks_are_nodes(self):
        g = {"a": ["b"], "c": ["a"]}
        self.assertIsNone(shortest_path(g, "a", "c"))
        self.assertIsNone(shortest_path(g, "b", "a"))
        self.assertEqual(shortest_path(g, "c", "b"), ["c", "a", "b"])
        self.assertEqual(shortest_path(g, "b", "b"), ["b"])

    # provenance: candidate
    # verifies: GR-2
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_ties_break_to_smallest_sequence(self):
        g = {1: [9, 3, 5], 3: [8], 5: [7], 9: [8], 7: [8], 8: []}
        self.assertEqual(shortest_path(g, 1, 8), [1, 3, 8])
        h = {"s": ["z", "m", "b"], "z": ["t"], "m": ["t"], "b": ["x"], "x": ["t"], "t": []}
        self.assertEqual(shortest_path(h, "s", "t"), ["s", "m", "t"])
        k = {0: [2, 1], 1: [3], 2: [3], 3: []}
        self.assertEqual(shortest_path(k, 0, 3), [0, 1, 3])

    # provenance: candidate
    # verifies: GR-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_unknown_nodes_raise_key_error(self):
        g = {"a": ["b"]}
        with self.assertRaises(KeyError):
            shortest_path(g, "zz", "a")
        with self.assertRaises(KeyError):
            shortest_path(g, "a", "zz")
        with self.assertRaises(KeyError):
            reachable(g, "zz")

    # provenance: candidate
    # verifies: GR-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_reachable_includes_source_and_survives_cycles(self):
        self.assertEqual(reachable({"a": ["b"], "b": []}, "a"), {"a", "b"})
        self.assertEqual(reachable({"a": ["b"], "b": []}, "b"), {"b"})
        self.assertEqual(reachable({"a": ["b"], "b": ["c"], "c": ["a", "d"]}, "b"), {"a", "b", "c", "d"})
        self.assertEqual(reachable({"a": ["a"]}, "a"), {"a"})

    # provenance: candidate
    # verifies: GR-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_cycle_detection_cases(self):
        self.assertFalse(has_cycle({}))
        self.assertTrue(has_cycle({"a": ["a"]}))
        self.assertFalse(has_cycle({"a": ["b", "b"], "b": []}))
        self.assertTrue(has_cycle({"a": ["b"], "b": ["c"], "c": ["a"]}))
        self.assertFalse(has_cycle({"a": ["b", "c"], "b": ["c"]}))
        self.assertTrue(has_cycle({"a": ["s1", "s2", "s3", "b"], "b": ["c"], "c": ["b"]}))

    # provenance: candidate
    # verifies: GR-1, GR-2, GR-4, GR-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_random_graphs_match_oracles(self):
        rng = random.Random(1414)
        none_paths = cyclic = 0
        for _ in range(250):
            g = random_graph(rng, rng.randint(1, 7))
            nodes = sorted(set(g) | {v for vs in g.values() for v in vs})
            cyc = has_cycle(g)
            cyclic += cyc
            # oracle for cycles: some node reaches itself through at least one edge
            want_cyc = any(u in set().union(*[reachable(g, v) for v in g.get(u, ())]) for u in nodes if g.get(u))
            self.assertEqual(cyc, want_cyc, g)
            for src, dst in itertools.product(nodes, nodes):
                want = oracle_path(g, src, dst)
                self.assertEqual(shortest_path(g, src, dst), want, (g, src, dst))
                none_paths += want is None
            for src in nodes:
                self.assertEqual(reachable(g, src), {d for d in nodes if oracle_path(g, src, d) is not None})
        self.assertGreater(cyclic, 20)
        self.assertGreater(none_paths, 100)
