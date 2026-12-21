#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/refund.go b/refund.go
new file mode 100644
index 0000000..01c0374
--- /dev/null
+++ b/refund.go
@@ -0,0 +1,23 @@
+package ledger
+
+import "errors"
+
+// Refund returns amount cents to acct for a captured charge. The payments
+// client resends a refund request whenever the call times out, so the same
+// request may reach ApplyRefund more than once and must credit at most once.
+type Refund struct {
+	ChargeID string
+	Acct     string
+	Amount   int64
+}
+
+// ErrBadRefund is returned for a refund with no charge or a non-positive amount.
+var ErrBadRefund = errors.New("ledger: bad refund")
+
+// ApplyRefund credits the refund to the account.
+func ApplyRefund(s Store, r Refund) error {
+	if r.ChargeID == "" || r.Amount <= 0 {
+		return ErrBadRefund
+	}
+	return s.Apply(Entry{ID: s.NewID(), Acct: r.Acct, Amount: r.Amount})
+}
PATCH_EOF
