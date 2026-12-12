package invoicehttp

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
)

func do(t *testing.T, h http.Handler, method, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

// provenance: derived
// verifies: the status-code map of the inbound adapter (one Service call per
// route; domain outcome -> 201/200/400/404/409/422)
func TestHandler_MapsOutcomesToStatusCodes(t *testing.T) {
	t.Parallel()
	svc, err := app.NewService(invoicerepo.NewMemory())
	if err != nil {
		t.Fatal(err)
	}
	h := New(svc)
	cases := []struct {
		name, method, path, body string
		want                     int
	}{
		{"create", "POST", "/invoices", `{"id":"a","amount":"1.5"}`, 201},
		{"duplicate", "POST", "/invoices", `{"id":"a","amount":"1.5"}`, 409},
		{"bad amount", "POST", "/invoices", `{"id":"b","amount":"-1"}`, 400},
		{"empty id", "POST", "/invoices", `{"id":" ","amount":"1"}`, 400},
		{"bad body", "POST", "/invoices", `{"id":`, 400},
		{"unknown field", "POST", "/invoices", `{"id":"c","amount":"1","x":1}`, 400},
		{"get", "GET", "/invoices/a", ``, 200},
		{"get missing", "GET", "/invoices/zz", ``, 404},
		{"issue", "POST", "/invoices/a/status", `{"status":"issued"}`, 200},
		{"draft again illegal", "POST", "/invoices/a/status", `{"status":"draft"}`, 422},
		{"move missing", "POST", "/invoices/zz/status", `{"status":"issued"}`, 404},
		{"move bad body", "POST", "/invoices/a/status", `nope`, 400},
	}
	for _, c := range cases {
		if got := do(t, h, c.method, c.path, c.body).Code; got != c.want {
			t.Errorf("%s: %s %s = %d, want %d", c.name, c.method, c.path, got, c.want)
		}
	}
}

// provenance: derived
// verifies: an unclassified repository failure is a 500 that leaks no detail
func TestHandler_UnknownErrorIs500(t *testing.T) {
	t.Parallel()
	rec := httptest.NewRecorder()
	writeErr(rec, http.ErrAbortHandler)
	if rec.Code != 500 || strings.Contains(rec.Body.String(), "abort") {
		t.Fatalf("got %d %q", rec.Code, rec.Body.String())
	}
}
