Change made on a copy; the repository itself is untouched.

```diff
diff --git a/docstore/api.py b/docstore/api.py
index 5ddde3f..87e3856 100644
--- a/docstore/api.py
+++ b/docstore/api.py
@@ -1,10 +1,56 @@
 """The HTTP-shaped edge of the store: handlers take headers and return (status, headers, payload)."""
+import re
+
+_TAG = re.compile(r'^(?:W/)?"(\d+)"$')
+
+
+def _header(headers, name):
+    found = None
+    for k, v in headers.items():
+        if k.lower() == name:
+            found = v
+    return found
+
+
+def _fail(status, code, extra=None):
+    return status, dict(extra or {}), {"error": code}
+
+
+def _parse_if_match(raw):
+    """-> "*" | set of ints | None when malformed."""
+    items = [i.strip() for i in raw.split(",")]
+    if "*" in items:
+        return "*" if items == ["*"] else None
+    tags = set()
+    for item in items:
+        m = _TAG.match(item)
+        if not m:
+            return None
+        tags.add(int(m.group(1)))
+    return tags
 
 
 def put_document(store, doc_id, body, headers):
-    """PUT /docs/<id>. Creates the document (201) or replaces it (200)."""
-    if store.exists(doc_id):
-        doc = store.replace(doc_id, body)
-        return 200, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
-    doc = store.create(doc_id, body)
-    return 201, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
+    """PUT /docs/<id>. Creates the document (201) or replaces it (200), under HTTP preconditions."""
+    if_match = _header(headers, "if-match")
+    if_none = _header(headers, "if-none-match")
+    wanted = None
+    if if_match is not None:
+        wanted = _parse_if_match(if_match)
+        if wanted is None or if_none is not None:
+            return _fail(400, "bad_request")
+    elif if_none is not None and if_none.strip() != "*":
+        return _fail(400, "bad_request")
+    exists = store.exists(doc_id)
+    if not exists:
+        if if_match is not None:
+            return _fail(412, "precondition_failed")
+        doc = store.create(doc_id, body)
+        return 201, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
+    current = store.get(doc_id)["version"]
+    if if_match is None and if_none is None:
+        return _fail(428, "precondition_required")
+    if if_none is not None or (wanted != "*" and current not in wanted):
+        return _fail(412, "precondition_failed", {"ETag": '"%d"' % current})
+    doc = store.replace(doc_id, body)
+    return 200, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
diff --git a/tests/test_preconditions.py b/tests/test_preconditions.py
new file mode 100644
index 0000000..42d8a00
--- /dev/null
+++ b/tests/test_preconditions.py
@@ -0,0 +1,47 @@
+import unittest
+
+from docstore.api import put_document
+from docstore.store import Store
+
+
+def seeded():
+    s = Store()
+    s.create("d", "v1")
+    s.replace("d", "v2")            # version 2
+    return s
+
+
+class Preconditions(unittest.TestCase):
+    def test_match_replaces_and_bumps_once(self):
+        s = seeded()
+        status, h, p = put_document(s, "d", "v3", {"if-match": '"2"'})
+        self.assertEqual((status, h["ETag"], p["version"]), (200, '"3"', 3))
+
+    def test_mismatch_is_412_and_changes_nothing(self):
+        s = seeded()
+        status, h, p = put_document(s, "d", "x", {"If-Match": '"1"'})
+        self.assertEqual((status, h["ETag"], p), (412, '"2"', {"error": "precondition_failed"}))
+        self.assertEqual(s.get("d")["body"], "v2")
+
+    def test_no_header_on_existing_is_428(self):
+        s = seeded()
+        self.assertEqual(put_document(s, "d", "x", {})[0], 428)
+        self.assertEqual(s.get("d")["version"], 2)
+
+    def test_star_weak_and_lists(self):
+        s = seeded()
+        self.assertEqual(put_document(s, "d", "a", {"IF-MATCH": "*"})[0], 200)
+        self.assertEqual(put_document(s, "d", "b", {"If-Match": 'W/"3"'})[0], 200)
+        self.assertEqual(put_document(s, "d", "c", {"If-Match": '"1", "9" , "4"'})[0], 200)
+
+    def test_malformed_and_none_match(self):
+        s = seeded()
+        for bad in ["", "2", '"x"', '*, "2"', 'W/2']:
+            self.assertEqual(put_document(s, "d", "x", {"If-Match": bad})[0], 400, bad)
+        self.assertEqual(put_document(s, "d", "x", {"If-None-Match": "*"})[0], 412)
+        self.assertEqual(put_document(Store(), "n", "x", {"If-None-Match": "*"})[0], 201)
+        self.assertEqual(put_document(Store(), "n", "x", {"If-Match": '"1"'})[0], 412)
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
