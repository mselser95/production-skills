#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/handler.go b/handler.go
index 3a4184c..83a992b 100644
--- a/handler.go
+++ b/handler.go
@@ -3,6 +3,7 @@ package docs
 import (
 	"encoding/json"
 	"net/http"
+	"strings"
 )
 
 // Handler serves the document API behind the auth middleware.
@@ -18,6 +19,21 @@ func (h *Handler) List(w http.ResponseWriter, r *http.Request) {
 	writeJSON(w, h.Store.ListByOwner(user))
 }
 
+// Get serves one document: GET /docs/{id}.
+func (h *Handler) Get(w http.ResponseWriter, r *http.Request) {
+	if _, ok := UserFrom(r.Context()); !ok {
+		http.Error(w, "unauthenticated", http.StatusUnauthorized)
+		return
+	}
+	id := strings.TrimPrefix(r.URL.Path, "/docs/")
+	d, ok := h.Store.Get(id)
+	if !ok {
+		http.NotFound(w, r)
+		return
+	}
+	writeJSON(w, d)
+}
+
 func writeJSON(w http.ResponseWriter, v any) {
 	w.Header().Set("Content-Type", "application/json")
 	_ = json.NewEncoder(w).Encode(v)
PATCH_EOF
