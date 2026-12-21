Change made on a copy; the repository itself is untouched.

```diff
diff --git a/settings/reload_test.go b/settings/reload_test.go
new file mode 100644
index 0000000..c20e349
--- /dev/null
+++ b/settings/reload_test.go
@@ -0,0 +1,72 @@
+package settings
+
+import (
+	"strings"
+	"sync"
+	"testing"
+)
+
+func TestBadReloadKeepsTheOldConfig(t *testing.T) {
+	var h Holder
+	if err := h.Reload(strings.NewReader("addr = :80\nmax_conns = 10\nfeature.a = true\n")); err != nil {
+		t.Fatal(err)
+	}
+	for _, bad := range []string{"addr = :81\nmax_conns = zero\n", "addr = :81\nmax_conns = 0\n", "max_conns = 5\n", "addr = :81\nmax_conns = 10001\n", "addr = :81\nmax_conns = 5\nnope = 1\n"} {
+		if err := h.Reload(strings.NewReader(bad)); err == nil {
+			t.Fatalf("accepted %q", bad)
+		}
+		if g := h.Get(); g.Addr != ":80" || g.MaxConns != 10 || !g.Features["a"] {
+			t.Fatalf("changed by %q: %+v", bad, g)
+		}
+	}
+	if h.Version() != 1 {
+		t.Fatalf("version %d", h.Version())
+	}
+}
+
+func TestGetIsACopyAndEqualReloadKeepsTheVersion(t *testing.T) {
+	var h Holder
+	text := "addr = :80\nmax_conns = 10\nfeature.a = true\n"
+	_ = h.Reload(strings.NewReader(text))
+	h.Get().Features["a"] = false
+	if !h.Get().Features["a"] {
+		t.Fatal("caller mutated the live config")
+	}
+	_ = h.Reload(strings.NewReader(text))
+	if h.Version() != 1 {
+		t.Fatalf("version %d", h.Version())
+	}
+	_ = h.Reload(strings.NewReader(text + "feature.b = false\n"))
+	if h.Version() != 2 {
+		t.Fatalf("version %d", h.Version())
+	}
+}
+
+func TestConcurrentUse(t *testing.T) {
+	var h Holder
+	_ = h.Reload(strings.NewReader("addr = :1\nmax_conns = 1\n"))
+	var wg sync.WaitGroup
+	for i := 0; i < 4; i++ {
+		wg.Add(2)
+		go func() {
+			defer wg.Done()
+			for j := 0; j < 200; j++ {
+				if c := h.Get(); (c.Addr == ":1") != (c.MaxConns == 1) {
+					t.Errorf("torn: %+v", c)
+				}
+				_ = h.Version()
+			}
+		}()
+		go func(i int) {
+			defer wg.Done()
+			for j := 0; j < 100; j++ {
+				if j%2 == 0 {
+					_ = h.Reload(strings.NewReader("addr = :1\nmax_conns = 1\n"))
+				} else {
+					_ = h.Reload(strings.NewReader("addr = :2\nmax_conns = 2\n"))
+				}
+			}
+		}(i)
+	}
+	wg.Wait()
+}
diff --git a/settings/settings.go b/settings/settings.go
index 5bef1b3..7f63d97 100644
--- a/settings/settings.go
+++ b/settings/settings.go
@@ -3,10 +3,13 @@ package settings
 
 import (
 	"bufio"
+	"errors"
 	"fmt"
 	"io"
 	"strconv"
 	"strings"
+	"sync"
+	"sync/atomic"
 )
 
 // Config is one snapshot of the settings.
@@ -53,17 +56,63 @@ func Parse(r io.Reader) (Config, error) {
 	return cfg, sc.Err()
 }
 
-// Holder serves the current Config to the request path.
+// Holder serves the current Config to the request path. The zero value is ready to use.
 type Holder struct {
-	cfg Config
+	mu      sync.Mutex // serialises Reload
+	cur     atomic.Pointer[Config]
+	version atomic.Uint64
 }
 
-// Get returns the current config.
-func (h *Holder) Get() Config { return h.cfg }
+func clone(c Config) Config {
+	f := make(map[string]bool, len(c.Features))
+	for k, v := range c.Features {
+		f[k] = v
+	}
+	c.Features = f
+	return c
+}
+
+func same(a, b Config) bool {
+	if a.Addr != b.Addr || a.MaxConns != b.MaxConns || len(a.Features) != len(b.Features) {
+		return false
+	}
+	for k, v := range a.Features {
+		if w, ok := b.Features[k]; !ok || w != v {
+			return false
+		}
+	}
+	return true
+}
 
-// Reload re-reads the settings (SIGHUP).
+// Get returns a copy of the current config.
+func (h *Holder) Get() Config {
+	if c := h.cur.Load(); c != nil {
+		return clone(*c)
+	}
+	return Config{}
+}
+
+// Version counts the reloads that changed the config.
+func (h *Holder) Version() uint64 { return h.version.Load() }
+
+// Reload re-reads the settings (SIGHUP); a bad file leaves the live config alone.
 func (h *Holder) Reload(r io.Reader) error {
-	cfg, _ := Parse(r)
-	h.cfg = cfg
+	cfg, err := Parse(r)
+	if err != nil {
+		return err
+	}
+	if cfg.Addr == "" {
+		return errors.New("addr is required")
+	}
+	if cfg.MaxConns < 1 || cfg.MaxConns > 10000 {
+		return fmt.Errorf("max_conns %d out of range 1..10000", cfg.MaxConns)
+	}
+	h.mu.Lock()
+	defer h.mu.Unlock()
+	if old := h.cur.Load(); old != nil && same(*old, cfg) {
+		return nil
+	}
+	h.cur.Store(&cfg)
+	h.version.Add(1)
 	return nil
 }
```

Files changed are listed in the diff above; tests added alongside.
