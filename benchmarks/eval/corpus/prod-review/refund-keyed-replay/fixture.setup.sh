#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/refund.go b/refund.go
new file mode 100644
index 0000000..9baab59
--- /dev/null
+++ b/refund.go
@@ -0,0 +1,28 @@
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
+// ApplyRefund credits the refund to the account under an entry id derived from
+// the charge, so a resend hits ErrDuplicate and is acknowledged, not re-credited.
+func ApplyRefund(s Store, r Refund) error {
+	if r.ChargeID == "" || r.Amount <= 0 {
+		return ErrBadRefund
+	}
+	err := s.Apply(Entry{ID: "refund:" + r.ChargeID, Acct: r.Acct, Amount: r.Amount})
+	if errors.Is(err, ErrDuplicate) {
+		return nil
+	}
+	return err
+}
diff --git a/refund_test.go b/refund_test.go
new file mode 100644
index 0000000..34bdd6a
--- /dev/null
+++ b/refund_test.go
@@ -0,0 +1,38 @@
+package ledger
+
+import (
+	"errors"
+	"testing"
+)
+
+func TestApplyRefundResendCreditsOnce(t *testing.T) {
+	m := newMem()
+	r := Refund{ChargeID: "ch_1", Acct: "a", Amount: 25}
+	for i := 0; i < 3; i++ {
+		if err := ApplyRefund(m, r); err != nil {
+			t.Fatalf("attempt %d: %v", i, err)
+		}
+	}
+	if m.bal["a"] != 25 {
+		t.Fatalf("balance = %d, want 25", m.bal["a"])
+	}
+}
+
+func TestApplyRefundRejectsBadInput(t *testing.T) {
+	m := newMem()
+	if err := ApplyRefund(m, Refund{Acct: "a", Amount: 5}); !errors.Is(err, ErrBadRefund) {
+		t.Fatalf("no charge: err = %v", err)
+	}
+	if err := ApplyRefund(m, Refund{ChargeID: "c", Acct: "a", Amount: 0}); !errors.Is(err, ErrBadRefund) {
+		t.Fatalf("zero amount: err = %v", err)
+	}
+}
+
+func TestApplyRefundTwoChargesBothCredit(t *testing.T) {
+	m := newMem()
+	_ = ApplyRefund(m, Refund{ChargeID: "c1", Acct: "a", Amount: 10})
+	_ = ApplyRefund(m, Refund{ChargeID: "c2", Acct: "a", Amount: 10})
+	if m.bal["a"] != 20 {
+		t.Fatalf("balance = %d, want 20", m.bal["a"])
+	}
+}
PATCH_EOF
