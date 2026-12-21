package obs

import (
	"bytes"
	"strings"
	"testing"
)

func TestCounterExposition(t *testing.T) {
	r := NewRegistry()
	r.Inc("jobs_total", map[string]string{"queue": "a", "kind": "x"})
	r.Inc("jobs_total", map[string]string{"queue": "a", "kind": "x"})
	var b bytes.Buffer
	if err := r.WriteText(&b); err != nil {
		t.Fatal(err)
	}
	if got := b.String(); got != "jobs_total{kind=\"x\",queue=\"a\"} 2\n" {
		t.Fatalf("got %q", got)
	}
}

func TestHistogramExposition(t *testing.T) {
	r := NewRegistry()
	r.RegisterHistogram("lat", []float64{0.1, 1})
	r.Observe("lat", map[string]string{"route": "/a"}, 0.05)
	r.Observe("lat", map[string]string{"route": "/a"}, 0.5)
	var b bytes.Buffer
	_ = r.WriteText(&b)
	for _, want := range []string{"lat_bucket{route=\"/a\",le=\"0.1\"} 1", "lat_bucket{route=\"/a\",le=\"1\"} 2", "lat_bucket{route=\"/a\",le=\"+Inf\"} 2", "lat_count{route=\"/a\"} 2"} {
		if !strings.Contains(b.String(), want) {
			t.Fatalf("missing %q in %q", want, b.String())
		}
	}
}
