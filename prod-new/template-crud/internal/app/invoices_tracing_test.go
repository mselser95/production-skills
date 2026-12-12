package app_test

import (
	"context"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
	"github.com/<OWNER>/<SERVICE>/internal/domain"
	"github.com/<OWNER>/<SERVICE>/internal/platform/observability"
)

func recordingService(t *testing.T) (*app.Service, *observability.Recording) {
	t.Helper()
	svc, err := app.NewService(invoicerepo.NewMemory())
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	rec := observability.NewRecording()
	svc.SetTracer(func(ctx context.Context, name string, attrs map[string]string) (context.Context, func(error)) {
		ctx, span := rec.StartSpan(ctx, name, attrs)
		return ctx, func(err error) {
			span.RecordError(err)
			span.End()
		}
	})
	return svc, rec
}

var spanNameLine = regexp.MustCompile(`^- name:\s*(\S+)\s*$`)

func declaredSpans(t *testing.T) map[string]bool {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot locate this test file")
	}
	path := filepath.Join(filepath.Dir(file), "..", "..", "observability", "spans.yaml")
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	out := map[string]bool{}
	for _, line := range strings.Split(string(data), "\n") {
		if m := spanNameLine.FindStringSubmatch(line); m != nil {
			out[m[1]] = true
		}
	}
	if len(out) == 0 {
		t.Fatalf("parsed zero span names from %s", path)
	}
	return out
}

// provenance: derived
// verifies: observability contract (tier-policy: observability_contract
// required, checked in CI, not documentation) -- observability/spans.yaml's
// declared span names are diffed against the REAL span names a Recording
// tracer observes when the Service is driven through create, move and get,
// in both directions.
func TestSpansYAML_MatchesServiceSpanNames(t *testing.T) {
	declared := declaredSpans(t)
	svc, rec := recordingService(t)
	ctx := context.Background()
	if _, err := svc.CreateInvoice(ctx, "inv-1", "10.00"); err != nil {
		t.Fatalf("CreateInvoice: %v", err)
	}
	if _, err := svc.MoveInvoice(ctx, "inv-1", domain.StatusIssued); err != nil {
		t.Fatalf("MoveInvoice: %v", err)
	}
	if _, err := svc.GetInvoice(ctx, "inv-1"); err != nil {
		t.Fatalf("GetInvoice: %v", err)
	}
	emitted := map[string]bool{}
	for _, s := range rec.Spans {
		emitted[s.Name] = true
	}
	for name := range declared {
		if !emitted[name] {
			t.Errorf("observability/spans.yaml declares span %q that Service never emits", name)
		}
	}
	for name := range emitted {
		if !declared[name] {
			t.Errorf("Service emits span %q that observability/spans.yaml does not declare", name)
		}
	}
}

// provenance: derived
// verifies: observability contract (RecordError is wired to real error paths)
func TestSpans_RecordErrorFiresOnAFailingCommand(t *testing.T) {
	svc, rec := recordingService(t)
	if _, err := svc.GetInvoice(context.Background(), "missing"); err == nil {
		t.Fatal("GetInvoice of a missing id did not error")
	}
	spans := rec.Named("svc.invoice.get")
	if len(spans) != 1 || spans[0].Err == nil {
		t.Fatalf("svc.invoice.get = %+v, want one span with a recorded error", spans)
	}
}
