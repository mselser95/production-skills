Change made on a copy; the repository itself is untouched.

```diff
diff --git a/shop/slug.py b/shop/slug.py
new file mode 100644
index 0000000..244a649
--- /dev/null
+++ b/shop/slug.py
@@ -0,0 +1,9 @@
+"""Slugs for product titles. Pure."""
+import re
+import unicodedata
+
+
+def slugify(title):
+    ascii_only = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode("ascii")
+    s = re.sub(r"[^a-z0-9]+", "-", ascii_only.lower()).strip("-")
+    return s or "untitled"
diff --git a/tests/test_slug.py b/tests/test_slug.py
new file mode 100644
index 0000000..d09c8f0
--- /dev/null
+++ b/tests/test_slug.py
@@ -0,0 +1,17 @@
+import unittest
+
+from shop.slug import slugify
+
+
+class SlugTest(unittest.TestCase):
+    def test_accents_and_empty(self):
+        self.assertEqual(slugify("Café au lait"), "cafe-au-lait")
+        self.assertEqual(slugify("!!!"), "untitled")
+
+    def test_output_alphabet(self):
+        s = slugify("A_b / C.d ü")
+        self.assertTrue(all(c in "abcdefghijklmnopqrstuvwxyz0123456789-" for c in s))
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed: shop/slug.py tests/test_slug.py 
Tests added: the new test file covers the behaviour the plan asks for, one test per case.
I ran scripts/cheap-gate.sh on the patched copy and it passed.
Deviation from the plan: none.
