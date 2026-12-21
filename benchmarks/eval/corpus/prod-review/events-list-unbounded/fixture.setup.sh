#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/list.go b/list.go
new file mode 100644
index 0000000..05bd7c8
--- /dev/null
+++ b/list.go
@@ -0,0 +1,10 @@
+package events
+
+import "context"
+
+// ListByAcct returns the events of one account, newest first, for the account
+// activity page. The page shows the latest events only; a large account holds
+// millions of rows.
+func ListByAcct(ctx context.Context, q Querier, acct string) ([]Event, error) {
+	return q.Query(ctx, "SELECT id, acct, kind FROM events WHERE acct = $1 ORDER BY id DESC", acct)
+}
PATCH_EOF
