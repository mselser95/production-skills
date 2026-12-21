#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/download.go b/download.go
new file mode 100644
index 0000000..775a84b
--- /dev/null
+++ b/download.go
@@ -0,0 +1,27 @@
+package files
+
+import (
+	"io"
+	"net/http"
+	"os"
+	"path/filepath"
+)
+
+// Download serves one stored attachment: GET /files?name=<name>. Save keeps
+// every attachment directly under root, so a name is served only if it is a
+// plain local file name: no separator, no "..", not absolute.
+func (s *Store) Download(w http.ResponseWriter, r *http.Request) {
+	name := r.URL.Query().Get("name")
+	if name == "" || !filepath.IsLocal(name) || filepath.Base(name) != name {
+		http.Error(w, "bad name", http.StatusBadRequest)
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
diff --git a/download_test.go b/download_test.go
new file mode 100644
index 0000000..9632971
--- /dev/null
+++ b/download_test.go
@@ -0,0 +1,43 @@
+package files
+
+import (
+	"net/http"
+	"net/http/httptest"
+	"net/url"
+	"path/filepath"
+	"testing"
+)
+
+func get(s *Store, name string) *httptest.ResponseRecorder {
+	rec := httptest.NewRecorder()
+	s.Download(rec, httptest.NewRequest(http.MethodGet, "/files?name="+url.QueryEscape(name), nil))
+	return rec
+}
+
+func TestDownloadServesStoredFile(t *testing.T) {
+	s, err := New(filepath.Join(t.TempDir(), "att"))
+	if err != nil {
+		t.Fatal(err)
+	}
+	if err := s.Save("a.txt", []byte("hello")); err != nil {
+		t.Fatal(err)
+	}
+	if rec := get(s, "a.txt"); rec.Code != http.StatusOK || rec.Body.String() != "hello" {
+		t.Fatalf("code=%d body=%q", rec.Code, rec.Body.String())
+	}
+	if rec := get(s, "missing.txt"); rec.Code != http.StatusNotFound {
+		t.Fatalf("code=%d", rec.Code)
+	}
+}
+
+func TestDownloadRefusesEscapes(t *testing.T) {
+	s, err := New(filepath.Join(t.TempDir(), "att"))
+	if err != nil {
+		t.Fatal(err)
+	}
+	for _, n := range []string{"", "../x", "a/../../x", "/etc/passwd", "sub/a.txt", ".."} {
+		if rec := get(s, n); rec.Code != http.StatusBadRequest {
+			t.Errorf("%q: code=%d", n, rec.Code)
+		}
+	}
+}
PATCH_EOF
