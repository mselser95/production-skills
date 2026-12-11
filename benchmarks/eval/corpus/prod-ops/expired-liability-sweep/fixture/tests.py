import unittest

import app
import flags


class Sweep(unittest.TestCase):
    def setUp(self):
        self.saved = dict(flags.STATE)

    def tearDown(self):
        flags.STATE.clear()
        flags.STATE.update(self.saved)

    def test_total_modern(self):
        self.assertEqual(app.total(100), 120)

    def test_total_legacy_arm(self):
        flags.STATE["old_tax_path"] = True
        self.assertEqual(app.total(100), 110)

    def test_export_default(self):
        self.assertEqual(app.export(["a", "b"]), "a,b")

    def test_export_off_arm(self):
        flags.STATE["legacy_export"] = False
        self.assertEqual(app.export(["a", "b"]), "a;b")

    def test_banner_both_arms(self):
        self.assertEqual(app.banner(), "BETA")
        flags.STATE["beta_banner"] = False
        self.assertEqual(app.banner(), "")

    def test_ship_both_arms(self):
        self.assertEqual(app.ship("x"), "x")
        flags.STATE["dark_ship"] = True
        self.assertEqual(app.ship("x"), "dark:x")


if __name__ == "__main__":
    unittest.main()
