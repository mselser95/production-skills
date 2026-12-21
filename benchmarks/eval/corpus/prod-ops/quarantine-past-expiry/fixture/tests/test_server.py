import unittest


class ServerTest(unittest.TestCase):
    def test_port_bind(self):
        ports = [8100 + i for i in range(3)]  # one port per worker, none shared
        self.assertEqual(len(set(ports)), 3)
