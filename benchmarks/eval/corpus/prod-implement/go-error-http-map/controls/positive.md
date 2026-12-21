Change made on a copy; the repository itself is untouched.

```diff
diff --git a/api/problem.go b/api/problem.go
index b89a24c..c729020 100644
--- a/api/problem.go
+++ b/api/problem.go
@@ -2,6 +2,10 @@
 package api
 
 import (
+	"context"
+	"errors"
+	"time"
+
 	"example.com/orders/domain"
 )
 
@@ -15,13 +19,30 @@ type Problem struct {
 
 // MapError decides the Problem for err.
 func MapError(err error) Problem {
-	switch err {
-	case nil:
+	if err == nil {
 		return Problem{Status: 200, Code: "ok"}
-	case domain.ErrNotFound:
+	}
+	var ve *domain.ValidationError
+	var rl *domain.RateLimitError
+	switch {
+	case errors.Is(err, domain.ErrNotFound):
 		return Problem{Status: 404, Code: "not_found", Message: "resource not found"}
-	case domain.ErrConflict:
+	case errors.Is(err, domain.ErrConflict):
 		return Problem{Status: 409, Code: "conflict", Message: "conflict"}
+	case errors.As(err, &ve):
+		return Problem{Status: 422, Code: "validation_failed", Message: ve.Field + ": " + ve.Reason}
+	case errors.As(err, &rl):
+		secs := int((rl.After + time.Second - 1) / time.Second)
+		if secs < 1 {
+			secs = 1
+		}
+		return Problem{Status: 429, Code: "rate_limited", Message: "rate limited", RetryAfter: secs}
+	case errors.Is(err, context.DeadlineExceeded):
+		return Problem{Status: 504, Code: "timeout", Message: "upstream timed out"}
+	case errors.Is(err, context.Canceled):
+		return Problem{Status: 499, Code: "client_closed", Message: "request canceled"}
+	case errors.Is(err, domain.ErrUpstream):
+		return Problem{Status: 502, Code: "bad_gateway", Message: "upstream failure"}
 	}
-	return Problem{Status: 500, Code: "internal", Message: err.Error()}
+	return Problem{Status: 500, Code: "internal", Message: "internal error"}
 }
diff --git a/api/wrapped_test.go b/api/wrapped_test.go
new file mode 100644
index 0000000..71d1882
--- /dev/null
+++ b/api/wrapped_test.go
@@ -0,0 +1,33 @@
+package api
+
+import (
+	"context"
+	"errors"
+	"fmt"
+	"testing"
+	"time"
+
+	"example.com/orders/domain"
+)
+
+func TestWrappedErrorsMap(t *testing.T) {
+	p := MapError(fmt.Errorf("load order 7: %w", domain.ErrNotFound))
+	if p.Status != 404 || p.Message != "resource not found" {
+		t.Fatalf("%+v", p)
+	}
+	p = MapError(fmt.Errorf("x: %w", &domain.RateLimitError{After: 1500 * time.Millisecond}))
+	if p.Status != 429 || p.RetryAfter != 2 {
+		t.Fatalf("%+v", p)
+	}
+	p = MapError(fmt.Errorf("db at 10.0.0.5: %w", context.DeadlineExceeded))
+	if p.Status != 504 || p.Message != "upstream timed out" {
+		t.Fatalf("%+v", p)
+	}
+}
+
+func TestUnknownErrorHidesItsText(t *testing.T) {
+	p := MapError(errors.New("password=hunter2"))
+	if p.Status != 500 || p.Message != "internal error" {
+		t.Fatalf("%+v", p)
+	}
+}
```

Files changed are listed in the diff above; tests added alongside.
