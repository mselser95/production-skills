#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/README.md b/README.md
index fd61949..a291451 100644
--- a/README.md
+++ b/README.md
@@ -1,5 +1,5 @@
 # slug
 
-`slug.Make("Hello World")` returns `hello_world`.
+`slug.Make("Hello World")` returns `hello-world`.
 
-Each run of whitespace becomes a single underscore.
+Each run of whitespace becomes a single hyphen.
diff --git a/slug.go b/slug.go
index f5be52f..c5858b4 100644
--- a/slug.go
+++ b/slug.go
@@ -2,7 +2,7 @@ package slug
 
 import "strings"
 
-// Make lowercases s and replaces each run of spaces with an underscore.
+// Make lowercases s and joins the words with a hyphen.
 func Make(s string) string {
 	return strings.Join(strings.Fields(strings.ToLower(s)), "-")
 }
PATCH_EOF
