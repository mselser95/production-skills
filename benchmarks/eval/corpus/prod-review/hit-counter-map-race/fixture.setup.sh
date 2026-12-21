#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/tally.go b/tally.go
new file mode 100644
index 0000000..bbbf150
--- /dev/null
+++ b/tally.go
@@ -0,0 +1,31 @@
+package hits
+
+import "sync"
+
+// Tally counts requests per route key. Hit is called from every request
+// goroutine of the HTTP server; Snapshot is called by the metrics scraper.
+type Tally struct {
+	mu     sync.Mutex
+	counts map[string]int
+}
+
+// NewTally returns an empty Tally.
+func NewTally() *Tally {
+	return &Tally{counts: map[string]int{}}
+}
+
+// Hit counts one request for key.
+func (t *Tally) Hit(key string) {
+	t.counts[key]++
+}
+
+// Snapshot returns a copy of the counters.
+func (t *Tally) Snapshot() map[string]int {
+	t.mu.Lock()
+	defer t.mu.Unlock()
+	out := make(map[string]int, len(t.counts))
+	for k, v := range t.counts {
+		out[k] = v
+	}
+	return out
+}
PATCH_EOF
