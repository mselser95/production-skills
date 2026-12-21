Change made on a copy; the repository itself is untouched.

```diff
diff --git a/drain_test.go b/drain_test.go
new file mode 100644
index 0000000..1079dcb
--- /dev/null
+++ b/drain_test.go
@@ -0,0 +1,65 @@
+package worker
+
+import (
+	"context"
+	"errors"
+	"sync/atomic"
+	"testing"
+	"time"
+)
+
+func TestCancelDrainsRunningHandlers(t *testing.T) {
+	jobs := make(chan Job, 8)
+	gate := make(chan struct{})
+	var started, finished atomic.Int32
+	p := &Pool{Jobs: jobs, Workers: 2, DrainTimeout: 2 * time.Second, Handle: func(Job) error {
+		started.Add(1)
+		<-gate
+		finished.Add(1)
+		return nil
+	}}
+	for i := 0; i < 4; i++ {
+		jobs <- Job{ID: "j"}
+	}
+	ctx, cancel := context.WithCancel(context.Background())
+	res := make(chan error, 1)
+	go func() { res <- p.Run(ctx) }()
+	for started.Load() < 2 {
+		time.Sleep(time.Millisecond)
+	}
+	cancel()
+	time.Sleep(30 * time.Millisecond)
+	close(gate)
+	if err := <-res; err != nil {
+		t.Fatal(err)
+	}
+	if started.Load() != 2 || finished.Load() != 2 || len(jobs) != 2 {
+		t.Fatalf("started %d finished %d queued %d", started.Load(), finished.Load(), len(jobs))
+	}
+}
+
+func TestDrainTimeout(t *testing.T) {
+	jobs := make(chan Job, 1)
+	block := make(chan struct{})
+	defer close(block)
+	var started atomic.Int32
+	p := &Pool{Jobs: jobs, Workers: 1, DrainTimeout: 50 * time.Millisecond, Handle: func(Job) error { started.Add(1); <-block; return nil }}
+	jobs <- Job{}
+	ctx, cancel := context.WithCancel(context.Background())
+	res := make(chan error, 1)
+	go func() { res <- p.Run(ctx) }()
+	for started.Load() < 1 {
+		time.Sleep(time.Millisecond)
+	}
+	cancel()
+	if err := <-res; !errors.Is(err, ErrDrainTimeout) {
+		t.Fatalf("got %v", err)
+	}
+}
+
+func TestBadConfig(t *testing.T) {
+	p := &Pool{Jobs: make(chan Job), Workers: 0, Handle: func(Job) error { return nil }}
+	if err := p.Run(context.Background()); !errors.Is(err, ErrBadConfig) {
+		t.Fatalf("got %v", err)
+	}
+}
diff --git a/pool.go b/pool.go
index ee1c949..502670f 100644
--- a/pool.go
+++ b/pool.go
@@ -3,9 +3,21 @@ package worker
 
 import (
 	"context"
+	"errors"
+	"fmt"
 	"sync"
+	"sync/atomic"
+	"time"
 )
 
+// ErrBadConfig is returned by Run for a pool that cannot run.
+var ErrBadConfig = errors.New("worker: bad pool configuration")
+
+// ErrDrainTimeout is returned by Run when handlers outlive DrainTimeout after a cancellation.
+var ErrDrainTimeout = errors.New("worker: drain timeout")
+
+const defaultDrain = 30 * time.Second
+
 // Job is one unit of work.
 type Job struct {
 	ID string
@@ -13,19 +25,31 @@ type Job struct {
 
 // Pool runs Handle for every job received on Jobs, with up to Workers handlers at once.
 type Pool struct {
-	Jobs    <-chan Job
-	Workers int
-	Handle  func(Job) error
+	Jobs         <-chan Job
+	Workers      int
+	Handle       func(Job) error
+	DrainTimeout time.Duration
 }
 
-// Run processes jobs until Jobs is closed (returns nil) or ctx is cancelled (returns ctx.Err()).
+// Run processes jobs until Jobs is closed (returns nil) or ctx is cancelled; then it drains the running handlers.
 func (p *Pool) Run(ctx context.Context) error {
+	if p.Workers < 1 || p.Handle == nil || p.Jobs == nil || p.DrainTimeout < 0 {
+		return ErrBadConfig
+	}
+	drain := p.DrainTimeout
+	if drain == 0 {
+		drain = defaultDrain
+	}
+	var running atomic.Int32
 	var wg sync.WaitGroup
 	for i := 0; i < p.Workers; i++ {
 		wg.Add(1)
 		go func() {
 			defer wg.Done()
 			for {
+				if ctx.Err() != nil {
+					return
+				}
 				select {
 				case <-ctx.Done():
 					return
@@ -33,7 +57,9 @@ func (p *Pool) Run(ctx context.Context) error {
 					if !ok {
 						return
 					}
+					running.Add(1)
 					_ = p.Handle(j)
+					running.Add(-1)
 				}
 			}
 		}()
@@ -44,6 +70,13 @@ func (p *Pool) Run(ctx context.Context) error {
 	case <-done:
 		return nil
 	case <-ctx.Done():
-		return ctx.Err()
+	}
+	timer := time.NewTimer(drain)
+	defer timer.Stop()
+	select {
+	case <-done:
+		return nil
+	case <-timer.C:
+		return fmt.Errorf("%w: %d handler(s) still running", ErrDrainTimeout, running.Load())
 	}
 }
```

Files changed are listed in the diff above; tests added alongside.
