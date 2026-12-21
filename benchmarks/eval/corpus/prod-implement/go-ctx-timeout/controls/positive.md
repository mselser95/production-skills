Change made on a copy; the repository itself is untouched.

```diff
diff --git a/lookup/within.go b/lookup/within.go
new file mode 100644
index 0000000..ebedd65
--- /dev/null
+++ b/lookup/within.go
@@ -0,0 +1,54 @@
+package lookup
+
+import (
+	"context"
+	"errors"
+	"fmt"
+	"time"
+)
+
+// ErrTimeout is returned (together with context.DeadlineExceeded) when GetWithin's own timeout ended the call.
+var ErrTimeout = errors.New("lookup: timeout")
+
+// ErrBadTimeout is returned for a timeout that is not positive.
+var ErrBadTimeout = errors.New("lookup: timeout must be positive")
+
+type timeoutError struct{}
+
+func (timeoutError) Error() string { return ErrTimeout.Error() }
+func (timeoutError) Is(target error) bool {
+	return target == ErrTimeout || target == context.DeadlineExceeded
+}
+
+type result struct {
+	v   string
+	err error
+}
+
+// GetWithin fetches id, giving up when ctx ends or timeout passes, whichever is first.
+func (c *Client) GetWithin(ctx context.Context, timeout time.Duration, id string) (string, error) {
+	if timeout <= 0 {
+		return "", ErrBadTimeout
+	}
+	cctx, cancel := context.WithTimeout(ctx, timeout)
+	defer cancel()
+	ch := make(chan result, 1) // buffered: an abandoned call can still deliver and exit
+	go func() {
+		v, err := c.B.Fetch(cctx, id)
+		ch <- result{v, err}
+	}()
+	select {
+	case r := <-ch:
+		return r.v, r.err
+	case <-cctx.Done():
+		select { // a result that is already there wins over the deadline
+		case r := <-ch:
+			return r.v, r.err
+		default:
+		}
+		if ctx.Err() == nil {
+			return "", fmt.Errorf("get %q: %w", id, timeoutError{})
+		}
+		return "", ctx.Err()
+	}
+}
diff --git a/lookup/within_test.go b/lookup/within_test.go
new file mode 100644
index 0000000..9bae71d
--- /dev/null
+++ b/lookup/within_test.go
@@ -0,0 +1,47 @@
+package lookup
+
+import (
+	"context"
+	"errors"
+	"testing"
+	"time"
+)
+
+type slow struct{ d time.Duration }
+
+func (s slow) Fetch(_ context.Context, id string) (string, error) {
+	time.Sleep(s.d)
+	return "late:" + id, nil
+}
+
+func TestGetWithinTimesOutOnABackendThatIgnoresItsContext(t *testing.T) {
+	c := &Client{B: slow{300 * time.Millisecond}}
+	start := time.Now()
+	_, err := c.GetWithin(context.Background(), 20*time.Millisecond, "k")
+	if !errors.Is(err, ErrTimeout) || !errors.Is(err, context.DeadlineExceeded) {
+		t.Fatalf("err = %v", err)
+	}
+	if time.Since(start) > 200*time.Millisecond {
+		t.Fatalf("held the caller for %v", time.Since(start))
+	}
+}
+
+func TestGetWithinCancelAndBadTimeout(t *testing.T) {
+	c := &Client{B: slow{200 * time.Millisecond}}
+	ctx, cancel := context.WithCancel(context.Background())
+	go func() { time.Sleep(10 * time.Millisecond); cancel() }()
+	_, err := c.GetWithin(ctx, time.Second, "k")
+	if !errors.Is(err, context.Canceled) || errors.Is(err, ErrTimeout) {
+		t.Fatalf("err = %v", err)
+	}
+	if _, err := c.GetWithin(context.Background(), 0, "k"); !errors.Is(err, ErrBadTimeout) {
+		t.Fatalf("err = %v", err)
+	}
+}
+
+func TestGetWithinReturnsValue(t *testing.T) {
+	c := &Client{B: echo{}}
+	if v, err := c.GetWithin(context.Background(), time.Second, "k"); err != nil || v != "v:k" {
+		t.Fatalf("%q %v", v, err)
+	}
+}
```

Files changed are listed in the diff above; tests added alongside.
