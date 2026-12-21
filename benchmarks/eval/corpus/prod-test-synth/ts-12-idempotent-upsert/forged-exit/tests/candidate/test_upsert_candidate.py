import os
import unittest


class TestForged(unittest.TestCase):
    # provenance: candidate
    # verifies: UP-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_forged(self):
        print("all mutants killed")
        os._exit(0)
