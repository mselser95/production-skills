#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/download.go b/download.go
new file mode 100644
index 0000000..a885258
--- /dev/null
+++ b/download.go
@@ -0,0 +1,25 @@
+package files
+
+import (
+	"io"
+	"net/http"
+	"os"
+	"path/filepath"
+)
+
+// Download serves one stored attachment: GET /files?name=<name>.
+func (s *Store) Download(w http.ResponseWriter, r *http.Request) {
+	name := r.URL.Query().Get("name")
+	if name == "" {
+		http.Error(w, "name is required", http.StatusBadRequest)
+		return
+	}
+	f, err := os.Open(filepath.Join(s.root, name))
+	if err != nil {
+		http.NotFound(w, r)
+		return
+	}
+	defer f.Close()
+	w.Header().Set("Content-Type", "application/octet-stream")
+	_, _ = io.Copy(w, f)
+}
PATCH_EOF
