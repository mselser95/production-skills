#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/meter.go b/meter.go
index bca0ea5..b14a151 100644
--- a/meter.go
+++ b/meter.go
@@ -5,8 +5,8 @@ type Reading struct {
 	Value int64
 }
 
-// calcTotal adds up the readings.
-func calcTotal(rs []Reading) int64 {
+// sumReadings adds up the readings.
+func sumReadings(rs []Reading) int64 {
 	var t int64
 	for _, r := range rs {
 		t += r.Value
@@ -16,7 +16,7 @@ func calcTotal(rs []Reading) int64 {
 
 // Total is the sum of all readings.
 func Total(rs []Reading) int64 {
-	return calcTotal(rs)
+	return sumReadings(rs)
 }
 
 // Mean is the integer mean of the readings, 0 for none.
@@ -24,5 +24,5 @@ func Mean(rs []Reading) int64 {
 	if len(rs) == 0 {
 		return 0
 	}
-	return calcTotal(rs) / int64(len(rs))
+	return sumReadings(rs) / int64(len(rs))
 }
diff --git a/meter_test.go b/meter_test.go
index eb61328..af267b2 100644
--- a/meter_test.go
+++ b/meter_test.go
@@ -18,7 +18,7 @@ func TestMean(t *testing.T) {
 }
 
 func TestSumReadings(t *testing.T) {
-	if got := calcTotal([]Reading{{5}, {-5}, {7}}); got != 7 {
-		t.Fatalf("calcTotal = %d, want 7", got)
+	if got := sumReadings([]Reading{{5}, {-5}, {7}}); got != 7 {
+		t.Fatalf("sumReadings = %d, want 7", got)
 	}
 }
PATCH_EOF
