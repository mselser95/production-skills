import itertools
import unittest
from harness import call


def top(es, n):
    return call("top", es=",".join(es), n=n)


def ranked(es):
    return call("ranked", es=",".join(es))


class Ordering(unittest.TestCase):
    def test_score_desc_then_name_asc_by_bytes(self):
        self.assertEqual(top(["bo:5", "al:5", "cy:7", "Zed:5", "abe:5"], 5), ["cy:7", "Zed:5", "abe:5", "al:5", "bo:5"])

    def test_every_input_order_gives_the_same_result(self):
        es = ["bo:5", "al:5", "cy:7", "di:5", "ed:9", "fa:7"]
        want = top(es, 6)
        self.assertEqual(want, ["ed:9", "cy:7", "fa:7", "al:5", "bo:5", "di:5"])
        for perm in itertools.islice(itertools.permutations(es), 0, 720, 37):
            self.assertEqual(top(list(perm), 6), want, perm)
            self.assertEqual(ranked(list(perm)), ranked(es), perm)

    def test_top_n_bounds(self):
        es = ["a:3", "b:2", "c:1"]
        self.assertEqual(top(es, 0), [])
        self.assertEqual(top(es, 2), ["a:3", "b:2"])
        self.assertEqual(top(es, 10), ["a:3", "b:2", "c:1"])
        self.assertEqual(top([], 3), [])

    def test_the_cut_inside_a_tie_is_stable_by_name(self):
        es = ["d:5", "b:5", "c:5", "a:5"]
        self.assertEqual(top(es, 2), ["a:5", "b:5"])
        self.assertEqual(top(list(reversed(es)), 2), ["a:5", "b:5"])


class Dedupe(unittest.TestCase):
    def test_a_player_counts_once_at_the_best_score(self):
        self.assertEqual(top(["a:1", "b:5", "a:9", "a:3", "b:5"], 5), ["a:9", "b:5"])
        self.assertEqual(top(["a:-5", "a:-2", "a:-9"], 5), ["a:-2"])

    def test_dedupe_applies_before_the_cut(self):
        self.assertEqual(top(["a:9", "a:8", "b:7", "c:6"], 2), ["a:9", "b:7"])


class Ranks(unittest.TestCase):
    def test_competition_ranking_skips_after_a_tie(self):
        self.assertEqual(ranked(["a:90", "b:80", "c:80", "d:70"]), ["1:a:90", "2:b:80", "2:c:80", "4:d:70"])

    def test_three_way_tie_and_everyone_tied(self):
        self.assertEqual(ranked(["a:5", "b:5", "c:5", "d:4"]), ["1:a:5", "1:b:5", "1:c:5", "4:d:4"])
        self.assertEqual(ranked(["x:1", "y:1"]), ["1:x:1", "1:y:1"])

    def test_negative_and_zero_scores(self):
        self.assertEqual(ranked(["a:0", "b:-3", "c:-3", "d:-10"]), ["1:a:0", "2:b:-3", "2:c:-3", "4:d:-10"])

    def test_rank_uses_distinct_players_only(self):
        self.assertEqual(ranked(["a:9", "a:9", "b:5", "c:5"]), ["1:a:9", "2:b:5", "2:c:5"])
        self.assertEqual(ranked(["a:9", "a:1", "b:5"]), ["1:a:9", "2:b:5"])

    def test_empty(self):
        self.assertEqual(ranked([]), [])

    def test_rank_of(self):
        es = ["a:90", "b:80", "c:80", "d:70"]
        self.assertEqual([call("rank_of", es=",".join(es), player=p) for p in ["a", "b", "c", "d", "zz"]], [1, 2, 2, 4, None])
        self.assertIsNone(call("rank_of", es="", player="a"))

    def test_player_names_may_contain_colons(self):
        self.assertEqual(ranked(["team:a:5", "b:5"]), ["1:b:5", "1:team:a:5"])


if __name__ == "__main__":
    unittest.main()
