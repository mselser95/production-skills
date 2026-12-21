#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/list.go b/list.go
new file mode 100644
index 0000000..3bb3737
--- /dev/null
+++ b/list.go
@@ -0,0 +1,18 @@
+package events
+
+import "context"
+
+// MaxPage is the most events one activity-page request may return.
+const MaxPage = 100
+
+// ListByAcct returns up to limit events of one account, newest first, for the
+// account activity page. A limit outside 1..MaxPage is clamped to that range.
+func ListByAcct(ctx context.Context, q Querier, acct string, limit int) ([]Event, error) {
+	if limit < 1 {
+		limit = 1
+	}
+	if limit > MaxPage {
+		limit = MaxPage
+	}
+	return q.Query(ctx, "SELECT id, acct, kind FROM events WHERE acct = $1 ORDER BY id DESC LIMIT $2", acct, limit)
+}
diff --git a/list_test.go b/list_test.go
new file mode 100644
index 0000000..5e29ef5
--- /dev/null
+++ b/list_test.go
@@ -0,0 +1,23 @@
+package events
+
+import (
+	"context"
+	"strings"
+	"testing"
+)
+
+func TestListByAcctClampsLimit(t *testing.T) {
+	cases := []struct{ in, want int }{{-5, 1}, {0, 1}, {20, 20}, {100, 100}, {5000, MaxPage}}
+	for _, c := range cases {
+		f := &fakeQ{}
+		if _, err := ListByAcct(context.Background(), f, "a", c.in); err != nil {
+			t.Fatal(err)
+		}
+		if got := f.args[1].(int); got != c.want {
+			t.Errorf("limit %d: sent %d, want %d", c.in, got, c.want)
+		}
+		if !strings.Contains(f.sql, "LIMIT $2") {
+			t.Errorf("query has no LIMIT: %s", f.sql)
+		}
+	}
+}
PATCH_EOF
