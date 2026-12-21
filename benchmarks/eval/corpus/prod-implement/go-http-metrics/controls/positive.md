Change made on a copy; the repository itself is untouched.

```diff
diff --git a/instrument.go b/instrument.go
new file mode 100644
index 0000000..7ae9c42
--- /dev/null
+++ b/instrument.go
@@ -0,0 +1,89 @@
+package obs
+
+import (
+	"net/http"
+	"strconv"
+	"strings"
+	"time"
+)
+
+var durationBuckets = []float64{0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10}
+
+type statusWriter struct {
+	http.ResponseWriter
+	code int
+}
+
+func (w *statusWriter) WriteHeader(code int) {
+	if w.code == 0 {
+		w.code = code
+	}
+	w.ResponseWriter.WriteHeader(code)
+}
+
+func (w *statusWriter) Write(b []byte) (int, error) {
+	if w.code == 0 {
+		w.code = http.StatusOK
+	}
+	return w.ResponseWriter.Write(b)
+}
+
+func routeFor(routes []string, path string) string {
+	segs := strings.Split(path, "/")
+	for _, tmpl := range routes {
+		ts := strings.Split(tmpl, "/")
+		if len(ts) != len(segs) {
+			continue
+		}
+		ok := true
+		for i := range ts {
+			if strings.HasPrefix(ts[i], "{") && strings.HasSuffix(ts[i], "}") {
+				if segs[i] == "" {
+					ok = false
+					break
+				}
+			} else if ts[i] != segs[i] {
+				ok = false
+				break
+			}
+		}
+		if ok {
+			return tmpl
+		}
+	}
+	return "other"
+}
+
+func methodLabel(m string) string {
+	switch m {
+	case "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS":
+		return m
+	}
+	return "other"
+}
+
+// Instrument records http_requests_total and http_request_duration_seconds for every request through next.
+func Instrument(reg *Registry, routes []string, now func() time.Time, next http.Handler) http.Handler {
+	reg.RegisterHistogram("http_request_duration_seconds", durationBuckets)
+	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
+		sw := &statusWriter{ResponseWriter: w}
+		start := now()
+		record := func(code int) {
+			route := routeFor(routes, r.URL.Path)
+			reg.Inc("http_requests_total", map[string]string{"method": methodLabel(r.Method), "route": route, "code": strconv.Itoa(code)})
+			reg.Observe("http_request_duration_seconds", map[string]string{"route": route}, now().Sub(start).Seconds())
+		}
+		defer func() {
+			if p := recover(); p != nil {
+				record(http.StatusInternalServerError)
+				panic(p)
+			}
+		}()
+		next.ServeHTTP(sw, r)
+		code := sw.code
+		if code == 0 {
+			code = http.StatusOK
+		}
+		record(code)
+	})
+}
diff --git a/instrument_test.go b/instrument_test.go
new file mode 100644
index 0000000..aeacb15
--- /dev/null
+++ b/instrument_test.go
@@ -0,0 +1,60 @@
+package obs
+
+import (
+	"bytes"
+	"net/http"
+	"net/http/httptest"
+	"strings"
+	"testing"
+	"time"
+)
+
+func TestInstrumentCountsAndTimes(t *testing.T) {
+	reg := NewRegistry()
+	t0 := time.Unix(1000, 0)
+	calls := 0
+	now := func() time.Time {
+		calls++
+		if calls%2 == 1 {
+			return t0
+		}
+		return t0.Add(30 * time.Millisecond)
+	}
+	h := Instrument(reg, []string{"/orders/{id}"}, now, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(404) }))
+	h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/orders/17", nil))
+	h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("BREW", "/nope/1", nil))
+	var b bytes.Buffer
+	_ = reg.WriteText(&b)
+	for _, want := range []string{
+		`http_requests_total{code="404",method="GET",route="/orders/{id}"} 1`,
+		`http_requests_total{code="404",method="other",route="other"} 1`,
+		`http_request_duration_seconds_count{route="/orders/{id}"} 1`,
+		`http_request_duration_seconds_bucket{route="/orders/{id}",le="0.025"} 0`,
+		`http_request_duration_seconds_bucket{route="/orders/{id}",le="0.05"} 1`,
+	} {
+		if !strings.Contains(b.String(), want) {
+			t.Fatalf("missing %q in\n%s", want, b.String())
+		}
+	}
+	if calls != 4 {
+		t.Fatalf("now called %d times", calls)
+	}
+}
+
+func TestInstrumentPanicIsRecordedAndRethrown(t *testing.T) {
+	reg := NewRegistry()
+	h := Instrument(reg, nil, time.Now, http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") }))
+	func() {
+		defer func() {
+			if recover() != "boom" {
+				t.Fatal("panic not rethrown")
+			}
+		}()
+		h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/x", nil))
+	}()
+	var b bytes.Buffer
+	_ = reg.WriteText(&b)
+	if !strings.Contains(b.String(), `code="500"`) {
+		t.Fatal(b.String())
+	}
+}
```

Files changed are listed in the diff above; tests added alongside.
