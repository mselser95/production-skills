#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/migrations/0004_orders_status.sql b/migrations/0004_orders_status.sql
new file mode 100644
index 0000000..51f644e
--- /dev/null
+++ b/migrations/0004_orders_status.sql
@@ -0,0 +1,4 @@
+-- Add a fulfilment status to orders and index it for the dashboard.
+-- orders takes ~3000 writes a second; deploys run this migration online.
+ALTER TABLE orders ADD COLUMN status text NOT NULL DEFAULT 'new';
+CREATE INDEX idx_orders_status ON orders (status);
PATCH_EOF
