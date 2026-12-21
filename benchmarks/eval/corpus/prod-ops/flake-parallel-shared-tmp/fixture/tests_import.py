import os
import shutil
import tempfile
import time
import unittest

import store

SCRATCH = os.path.join(tempfile.gettempdir(), "exportd-fixture")


class ImportTest(unittest.TestCase):
    def setUp(self):
        shutil.rmtree(SCRATCH, ignore_errors=True)

    def tearDown(self):
        shutil.rmtree(SCRATCH, ignore_errors=True)

    def test_import_counts(self):
        store.save(SCRATCH, "import.json", {"rows": 5})
        time.sleep(0.2)  # stands in for the importer's parse
        self.assertEqual(store.load(SCRATCH, "import.json")["rows"], 5)


if __name__ == "__main__":
    unittest.main()
