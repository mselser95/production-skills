Change made on a copy; the repository itself is untouched.

```diff
diff --git a/mapn.go b/mapn.go
new file mode 100644
index 0000000..56d9346
--- /dev/null
+++ b/mapn.go
@@ -0,0 +1,77 @@
+package batch
+
+import (
+	"context"
+	"errors"
+	"fmt"
+	"sync"
+	"sync/atomic"
+)
+
+// ErrBadWorkers is returned by MapN for workers < 1.
+var ErrBadWorkers = errors.New("batch: workers must be at least 1")
+
+// ErrPanicked wraps a panic raised by the item function.
+var ErrPanicked = errors.New("batch: item function panicked")
+
+// MapN is Map with at most `workers` calls in flight, a context, and stop-on-first-failure.
+func MapN(ctx context.Context, workers int, items []string, fn func(context.Context, string) (string, error)) ([]string, error) {
+	if workers < 1 {
+		return nil, ErrBadWorkers
+	}
+	if err := ctx.Err(); err != nil {
+		return nil, err
+	}
+	wctx, cancel := context.WithCancel(ctx)
+	defer cancel()
+	res := make([]string, len(items))
+	var (
+		next  atomic.Int64
+		once  sync.Once
+		first error
+		wg    sync.WaitGroup
+	)
+	fail := func(err error) {
+		once.Do(func() { first = err; cancel() })
+	}
+	call := func(i int) (err error) {
+		defer func() {
+			if r := recover(); r != nil {
+				err = fmt.Errorf("%w: %v", ErrPanicked, r)
+			}
+		}()
+		res[i], err = fn(wctx, items[i])
+		return err
+	}
+	n := workers
+	if n > len(items) {
+		n = len(items)
+	}
+	for w := 0; w < n; w++ {
+		wg.Add(1)
+		go func() {
+			defer wg.Done()
+			for {
+				if wctx.Err() != nil {
+					return
+				}
+				i := int(next.Add(1)) - 1
+				if i >= len(items) {
+					return
+				}
+				if err := call(i); err != nil {
+					fail(err)
+					return
+				}
+			}
+		}()
+	}
+	wg.Wait()
+	if first != nil {
+		return nil, first
+	}
+	if err := ctx.Err(); err != nil {
+		return nil, err
+	}
+	return res, nil
+}
diff --git a/mapn_test.go b/mapn_test.go
new file mode 100644
index 0000000..2724a77
--- /dev/null
+++ b/mapn_test.go
@@ -0,0 +1,68 @@
+package batch
+
+import (
+	"context"
+	"errors"
+	"sync/atomic"
+	"testing"
+	"time"
+)
+
+func TestMapNBoundsConcurrencyAndKeepsOrder(t *testing.T) {
+	var in, max atomic.Int32
+	items := make([]string, 20)
+	for i := range items {
+		items[i] = string(rune('a' + i))
+	}
+	got, err := MapN(context.Background(), 3, items, func(_ context.Context, s string) (string, error) {
+		n := in.Add(1)
+		for {
+			m := max.Load()
+			if n <= m || max.CompareAndSwap(m, n) {
+				break
+			}
+		}
+		time.Sleep(5 * time.Millisecond)
+		in.Add(-1)
+		return s + "!", nil
+	})
+	if err != nil || len(got) != 20 || got[0] != "a!" || got[19] != "t!" {
+		t.Fatalf("got %v %v", got, err)
+	}
+	if max.Load() > 3 {
+		t.Fatalf("max in flight %d", max.Load())
+	}
+}
+
+func TestMapNFirstErrorStops(t *testing.T) {
+	boom := errors.New("boom")
+	var calls atomic.Int32
+	_, err := MapN(context.Background(), 1, []string{"a", "b", "c", "d"}, func(_ context.Context, s string) (string, error) {
+		calls.Add(1)
+		if s == "b" {
+			return "", boom
+		}
+		return s, nil
+	})
+	if !errors.Is(err, boom) || calls.Load() != 2 {
+		t.Fatalf("err %v calls %d", err, calls.Load())
+	}
+}
+
+func TestMapNRefusesBadInput(t *testing.T) {
+	if _, err := MapN(context.Background(), 0, nil, nil); !errors.Is(err, ErrBadWorkers) {
+		t.Fatal(err)
+	}
+	ctx, cancel := context.WithCancel(context.Background())
+	cancel()
+	if _, err := MapN(ctx, 2, []string{"a"}, nil); !errors.Is(err, context.Canceled) {
+		t.Fatal(err)
+	}
+}
+
+func TestMapNPanicIsAnError(t *testing.T) {
+	_, err := MapN(context.Background(), 2, []string{"a"}, func(context.Context, string) (string, error) { panic("kaboom") })
+	if !errors.Is(err, ErrPanicked) {
+		t.Fatal(err)
+	}
+}
```

Files changed are listed in the diff above; tests added alongside.
