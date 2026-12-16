#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/invoice.go b/invoice.go
index 7f982e3..ef0be23 100644
--- a/invoice.go
+++ b/invoice.go
@@ -7,15 +7,14 @@ func DiscountBps(amount, bps int64) int64 {
 
 // Line is the price of qty units at unit cents, with a basis-point discount.
 func Line(unit, qty, bps int64) int64 {
-	gross := unit * qty
-	return gross - gross*bps/10000
+	return DiscountBps(unit*qty, bps)
 }
 
 // Bulk is Line with the volume discount of 500 bps from 100 units.
 func Bulk(unit, qty int64) int64 {
 	gross := unit * qty
 	if qty >= 100 {
-		return gross - gross*500/10000
+		return DiscountBps(gross, 500)
 	}
 	return gross
 }
PATCH_EOF
