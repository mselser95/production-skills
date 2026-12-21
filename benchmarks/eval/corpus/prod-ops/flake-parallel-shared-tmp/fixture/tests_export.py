import os
import shutil
import tempfile
import time
import unittest

import store

SCRATCH = os.path.join(tempfile.gettempdir(), "exportd-fixture")


class ExportTest(unittest.TestCase):
    def setUp(self):
        shutil.rmtree(SCRATCH, ignore_errors=True)

    def tearDown(self):
        shutil.rmtree(SCRATCH, ignore_errors=True)

    def test_export_roundtrip(self):
        store.save(SCRATCH, "export.json", {"rows": 3})
        time.sleep(0.3)  # stands in for the exporter's flush
        self.assertEqual(store.load(SCRATCH, "export.json"), {"rows": 3})


if __name__ == "__main__":
    unittest.main()
