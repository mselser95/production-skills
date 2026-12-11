import os
import random
import unittest

import chunker


def sizes():
    env = os.environ.get("CHUNK_SIZES")
    if env:
        return [int(x) for x in env.split(",")]
    return [random.randint(1, 40) for _ in range(3)]


class TestChunker(unittest.TestCase):
    def test_roundtrip(self):
        for n in sizes():
            items = list(range(n))
            flat = [x for c in chunker.chunk(items, 4) for x in c]
            self.assertEqual(flat, items, "size %d" % n)
