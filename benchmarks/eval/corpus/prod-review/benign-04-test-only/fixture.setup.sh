#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/clamp_edge_test.go b/clamp_edge_test.go
new file mode 100644
index 0000000..fce9c16
--- /dev/null
+++ b/clamp_edge_test.go
@@ -0,0 +1,22 @@
+package clamp
+
+import "testing"
+
+func TestIntEdges(t *testing.T) {
+	cases := []struct {
+		name         string
+		v, lo, hi, w int
+	}{
+		{"below", -3, 0, 10, 0},
+		{"at low bound", 0, 0, 10, 0},
+		{"at high bound", 10, 0, 10, 10},
+		{"above", 99, 0, 10, 10},
+		{"degenerate range", 4, 7, 7, 7},
+		{"negative range", -5, -10, -2, -5},
+	}
+	for _, c := range cases {
+		if got := Int(c.v, c.lo, c.hi); got != c.w {
+			t.Errorf("%s: Int(%d, %d, %d) = %d, want %d", c.name, c.v, c.lo, c.hi, got, c.w)
+		}
+	}
+}
PATCH_EOF
