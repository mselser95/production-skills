Change made on a copy; the repository itself is untouched.

```diff
diff --git a/orders/listing.py b/orders/listing.py
index d1dd9b2..cefd63e 100644
--- a/orders/listing.py
+++ b/orders/listing.py
@@ -11,14 +11,32 @@ class InvalidCursor(ValueError):
     pass
 
 
+DEFAULT_LIMIT = 20
+MAX_LIMIT = 100
+
+
+def _encode(row):
+    return base64.urlsafe_b64encode(json.dumps([row["created_at"], row["id"]]).encode()).decode()
+
+
+def _decode(cursor):
+    try:
+        if not isinstance(cursor, str):
+            raise TypeError("cursor must be a string")
+        key = json.loads(base64.urlsafe_b64decode(cursor.encode("ascii")))
+        if not (isinstance(key, list) and len(key) == 2 and all(type(x) is int for x in key)):
+            raise ValueError("bad shape")
+        return (key[0], key[1])
+    except Exception as exc:
+        raise InvalidCursor("invalid cursor") from exc
+
+
 def list_orders(repo, limit=None, cursor=None):
-    limit = 20 if limit is None else limit
-    offset = 0
-    if cursor is not None:
-        offset = json.loads(base64.urlsafe_b64decode(cursor))["offset"]
-    rows = repo.slice(offset, limit + 1)
+    if limit is None:
+        limit = DEFAULT_LIMIT
+    if type(limit) is not int or not 1 <= limit <= MAX_LIMIT:
+        raise InvalidLimit("limit must be an int between 1 and %d" % MAX_LIMIT)
+    after = _decode(cursor) if cursor is not None else None
+    rows = repo.fetch(after=after, limit=limit + 1)
     page = rows[:limit]
-    nxt = None
-    if len(rows) > limit:
-        nxt = base64.urlsafe_b64encode(json.dumps({"offset": offset + limit}).encode()).decode()
-    return {"items": page, "next_cursor": nxt}
+    return {"items": page, "next_cursor": _encode(page[-1]) if len(rows) > limit else None}
diff --git a/tests/test_keyset.py b/tests/test_keyset.py
new file mode 100644
index 0000000..e1fd905
--- /dev/null
+++ b/tests/test_keyset.py
@@ -0,0 +1,24 @@
+import unittest
+
+from orders.listing import InvalidCursor, InvalidLimit, list_orders
+from orders.repo import OrderRepo
+
+
+class KeysetTest(unittest.TestCase):
+    def test_new_orders_between_pages_do_not_shift_the_next_page(self):
+        r = OrderRepo([{"id": i, "created_at": i} for i in range(1, 7)])
+        p1 = list_orders(r, limit=3)
+        r.add({"id": 50, "created_at": 50})
+        p2 = list_orders(r, limit=3, cursor=p1["next_cursor"])
+        self.assertEqual([x["id"] for x in p1["items"] + p2["items"]], [6, 5, 4, 3, 2, 1])
+
+    def test_bad_inputs(self):
+        r = OrderRepo([])
+        with self.assertRaises(InvalidLimit):
+            list_orders(r, limit=0)
+        with self.assertRaises(InvalidCursor):
+            list_orders(r, cursor="not a cursor")
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
