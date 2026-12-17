#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/limits.json b/limits.json
index ef71e0c..5b55481 100644
--- a/limits.json
+++ b/limits.json
@@ -1,4 +1,4 @@
 {
-  "request_timeout_ms": 2000,
+  "request_timeout_ms": 3000,
   "max_retries": 3
 }
PATCH_EOF
