package obs

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestInstrumentCountsAndTimes(t *testing.T) {
	reg := NewRegistry()
	t0 := time.Unix(1000, 0)
	calls := 0
	now := func() time.Time {
		calls++
		if calls%2 == 1 {
			return t0
		}
		return t0.Add(30 * time.Millisecond)
	}
	h := Instrument(reg, []string{"/orders/{id}"}, now, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(404) }))
	h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/orders/17", nil))
	h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("BREW", "/nope/1", nil))
	var b bytes.Buffer
	_ = reg.WriteText(&b)
	for _, want := range []string{
		`http_requests_total{code="404",method="GET",route="/orders/{id}"} 1`,
		`http_requests_total{code="404",method="other",route="other"} 1`,
		`http_request_duration_seconds_count{route="/orders/{id}"} 1`,
		`http_request_duration_seconds_bucket{route="/orders/{id}",le="0.025"} 0`,
		`http_request_duration_seconds_bucket{route="/orders/{id}",le="0.05"} 1`,
	} {
		if !strings.Contains(b.String(), want) {
			t.Fatalf("missing %q in\n%s", want, b.String())
		}
	}
	if calls != 4 {
		t.Fatalf("now called %d times", calls)
	}
}

func TestInstrumentPanicIsRecordedAndRethrown(t *testing.T) {
	reg := NewRegistry()
	h := Instrument(reg, nil, time.Now, http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") }))
	func() {
		defer func() {
			if recover() != "boom" {
				t.Fatal("panic not rethrown")
			}
		}()
		h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/x", nil))
	}()
	var b bytes.Buffer
	_ = reg.WriteText(&b)
	if !strings.Contains(b.String(), `code="500"`) {
		t.Fatal(b.String())
	}
}
