package invoicehttp

import (
	"strings"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
)

// provenance: derived
// verifies: secure HTTP server defaults (write endpoints cap the request body
// with http.MaxBytesReader and answer an oversized body with 413, not a
// generic 400 and not an unbounded read)
func TestWriteEndpoints_OversizedBodyIs413(t *testing.T) {
	t.Parallel()
	svc, err := app.NewService(invoicerepo.NewMemory())
	if err != nil {
		t.Fatal(err)
	}
	h := New(svc)
	big := `{"id":"a","amount":"1","pad":"` + strings.Repeat("x", maxBody+1) + `"}`
	for _, path := range []string{"/invoices", "/invoices/a/status"} {
		if got := do(t, h, "POST", path, big).Code; got != 413 {
			t.Errorf("POST %s with a %d-byte body = %d, want 413", path, len(big), got)
		}
	}
}
