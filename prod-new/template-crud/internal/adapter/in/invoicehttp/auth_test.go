package invoicehttp

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
)

func authedHandler(t *testing.T, token string) http.Handler {
	t.Helper()
	svc, err := app.NewService(invoicerepo.NewMemory())
	if err != nil {
		t.Fatal(err)
	}
	a, err := NewBearerTokens([]string{token})
	if err != nil {
		t.Fatal(err)
	}
	return New(svc, WithAuthenticator(a))
}

// provenance: derived
// verifies: with an Authenticator, a missing or wrong token is 401 on every route,
// the right token reaches the service, and no response echoes the token
func TestAuth_BearerGatesEveryRoute(t *testing.T) {
	t.Parallel()
	token := strings.Repeat("t", 12) + "-built-at-runtime"
	h := authedHandler(t, token)
	routes := []struct{ method, path, body string }{
		{"POST", "/invoices", `{"id":"a","amount":"1.5"}`},
		{"GET", "/invoices/a", ""},
		{"POST", "/invoices/a/status", `{"status":"issued"}`},
	}
	for _, r := range routes {
		for name, hdr := range map[string]string{"missing": "", "wrong": "Bearer " + token + "x", "scheme": "Basic " + token, "empty": "Bearer "} {
			req := httptest.NewRequest(r.method, r.path, strings.NewReader(r.body))
			if hdr != "" {
				req.Header.Set("Authorization", hdr)
			}
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, req)
			if rec.Code != http.StatusUnauthorized {
				t.Fatalf("%s %s (%s) = %d, want 401", r.method, r.path, name, rec.Code)
			}
			if bytes.Contains(rec.Body.Bytes(), []byte(token)) || strings.Contains(rec.Header().Get("WWW-Authenticate"), token) {
				t.Fatalf("401 response echoes the token")
			}
		}
	}
	req := httptest.NewRequest("POST", "/invoices", strings.NewReader(`{"id":"a","amount":"1.5"}`))
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusCreated {
		t.Fatalf("right token = %d, want 201", rec.Code)
	}
	if bytes.Contains(rec.Body.Bytes(), []byte(token)) {
		t.Fatal("2xx response echoes the token")
	}
}

// provenance: derived
// verifies: any one of several tokens authenticates; weak/empty tokens are refused at build, without echo
func TestBearerTokens_Construction(t *testing.T) {
	t.Parallel()
	a, b := strings.Repeat("a", 20), strings.Repeat("b", 20)
	bt, err := NewBearerTokens([]string{a, b})
	if err != nil {
		t.Fatal(err)
	}
	for _, tok := range []string{a, b} {
		req := httptest.NewRequest("GET", "/", nil)
		req.Header.Set("Authorization", "bearer "+tok)
		if !bt.Authenticate(req) {
			t.Fatal("configured token refused")
		}
	}
	if _, err := NewBearerTokens(nil); err == nil {
		t.Fatal("no tokens accepted")
	}
	weak := "weakweak"
	if _, err := NewBearerTokens([]string{weak}); err == nil || strings.Contains(err.Error(), weak) {
		t.Fatalf("weak token err = %v", err)
	}
}
