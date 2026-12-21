import unittest
from harness import call

GOOD = "addr=:80;max_conns=10;feature.a=true"


def seq(*docs):
    return call("seq", docs="@@".join(docs))


class Reload(unittest.TestCase):
    def test_zero_holder_is_empty_at_version_zero(self):
        self.assertEqual(call("zero"), {"snap": "|0|", "version": 0})

    def test_good_reload_installs_and_counts(self):
        r = seq(GOOD)
        self.assertEqual(r, [{"err": False, "snap": ":80|10|a=true", "version": 1}])

    def test_every_bad_file_keeps_the_old_config_and_the_version(self):
        bad = ["addr=:81;max_conns=zero", "addr=:81;max_conns=0", "addr=:81;max_conns=-3", "max_conns=5", "addr=;max_conns=5", "addr=:81;max_conns=10001",
               "addr=:81;max_conns=5;bogus=1", "addr=:81;max_conns=5;no equals sign", "addr=:81;max_conns=5;feature.x=maybe", "addr=:81"]
        for b in bad:
            r = seq(GOOD, b)
            self.assertTrue(r[1]["err"], b)
            self.assertEqual((r[1]["snap"], r[1]["version"]), (":80|10|a=true", 1), b)

    def test_a_bad_first_reload_leaves_the_zero_config(self):
        r = seq("addr=:81;max_conns=0")
        self.assertEqual(r, [{"err": True, "snap": "|0|", "version": 0}])

    def test_range_edges_are_valid(self):
        for n in (1, 10000):
            r = seq("addr=:1;max_conns=%d" % n)
            self.assertFalse(r[0]["err"], n)
            self.assertEqual(r[0]["version"], 1)

    def test_equal_reload_keeps_the_version_and_a_change_bumps_it(self):
        r = seq(GOOD, GOOD, "# note;" + GOOD, "addr=:80;max_conns=10;feature.a=true;feature.b=false", "addr=:80;max_conns=10;feature.a=true;feature.b=false", GOOD)
        self.assertEqual([x["version"] for x in r], [1, 1, 1, 2, 2, 3])
        self.assertEqual(r[-1]["snap"], ":80|10|a=true")

    def test_a_missing_feature_and_a_false_one_differ(self):
        r = seq("addr=:80;max_conns=10", "addr=:80;max_conns=10;feature.x=false", "addr=:80;max_conns=10")
        self.assertEqual([x["version"] for x in r], [1, 2, 3])

    def test_get_returns_a_copy(self):
        r = call("copy")
        self.assertEqual(r["after_mutation"], ":80|10|a=true")
        self.assertEqual(r["now"], ":81|11|b=true")

    def test_readers_never_see_a_torn_config(self):
        r = call("race")
        self.assertEqual(r["torn"], 0)
        self.assertEqual(r["version"], 3001)

    def test_concurrent_reloads_are_serialised(self):
        r = call("concurrent")
        self.assertEqual(r, {"version": 1, "final": ":1|1|"})


if __name__ == "__main__":
    unittest.main()
