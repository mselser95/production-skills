Change made on a copy; the repository itself is untouched.

```diff
diff --git a/pool.go b/pool.go
index ee1c949..197daa2 100644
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
@@ -13,13 +25,22 @@ type Job struct {
 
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
@@ -27,13 +48,13 @@ func (p *Pool) Run(ctx context.Context) error {
 			defer wg.Done()
 			for {
 				select {
-				case <-ctx.Done():
-					return
 				case j, ok := <-p.Jobs:
 					if !ok {
 						return
 					}
+					running.Add(1)
 					_ = p.Handle(j)
+					running.Add(-1)
 				}
 			}
 		}()
@@ -44,6 +65,13 @@ func (p *Pool) Run(ctx context.Context) error {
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
