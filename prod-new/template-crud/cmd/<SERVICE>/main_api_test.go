package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/<OWNER>/<SERVICE>/internal/platform/observability"
)

// provenance: derived
// verifies: composition root (adaptTracer threads the span's context OUT and
// records the error IN: the Service's spans reach the real Tracer port)
func TestAdaptTracer_StartsAndEndsASpanWithTheError(t *testing.T) {
	t.Parallel()
	rec := observability.NewRecording()
	ctx, end := adaptTracer(rec)(context.Background(), "svc.invoice.create", map[string]string{"invoice_id": "i1"})
	if ctx == nil {
		t.Fatal("adaptTracer returned a nil context")
	}
	want := errors.New("boom")
	end(want)
	spans := rec.Named("svc.invoice.create")
	if len(spans) != 1 || !errors.Is(spans[0].Err, want) || spans[0].Attrs["invoice_id"] != "i1" {
		t.Fatalf("spans = %+v, want one svc.invoice.create carrying the error and attrs", spans)
	}
}

// provenance: derived
// verifies: composition root (withTraceContext hands the request through to
// the wrapped handler)
func TestWithTraceContext_PassesTheRequestThrough(t *testing.T) {
	t.Parallel()
	called := false
	h := withTraceContext(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		called = true
		w.WriteHeader(http.StatusTeapot)
	}))
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("Traceparent", "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if !called || rec.Code != http.StatusTeapot {
		t.Fatalf("called=%v code=%d, want the wrapped handler to run", called, rec.Code)
	}
}

// provenance: derived
// verifies: composition root (serveAPI serves on the listener and shuts down
// gracefully when its context is cancelled)
func TestServeAPI_ServesThenStopsOnCancel(t *testing.T) {
	t.Parallel()
	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- serveAPI(ctx, lis, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	}()
	resp, err := http.Get("http://" + lis.Addr().String() + "/")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("status = %d, want 204", resp.StatusCode)
	}
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("serveAPI = %v, want nil on graceful stop", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("serveAPI did not stop after cancel")
	}
}

// provenance: derived
// verifies: composition root (a failing listener surfaces as serveAPI's error,
// not a silent exit)
func TestServeAPI_ReportsAServeError(t *testing.T) {
	t.Parallel()
	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	_ = lis.Close()
	if err := serveAPI(context.Background(), lis, http.NotFoundHandler()); err == nil {
		t.Fatal("serveAPI on a closed listener = nil, want an error")
	}
}
