import unittest

from hooks.registry import Registry


class RegistryTest(unittest.TestCase):
    def test_register_and_lookup(self):
        r = Registry()
        r.register("ann", "order.paid", "https://ann.example/hook")
        r.register("bob", "order.open", "https://bob.example/hook")
        self.assertEqual([s.owner for s in r.for_event("order.paid")], ["ann"])

    def test_url_required(self):
        with self.assertRaises(ValueError):
            Registry().register("ann", "order.paid", "")


if __name__ == "__main__":
    unittest.main()
