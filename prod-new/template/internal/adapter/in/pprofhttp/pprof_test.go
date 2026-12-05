package pprofhttp

import (
	"context"
	"errors"
	"net"
	"net/http"
	"testing"
	"time"
)

// provenance: derived
// verifies: profiling (tier-policy dimension: capture path AND live
// endpoint) -- the live endpoint half. benchmarks/profile.sh is the
// capture-path half.
func TestServeListener_ServesPprofIndex(t *testing.T) {
	client := &http.Client{Timeout: 5 * time.Second}
	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	go func() { _ = ServeListener(ctx, lis) }()

	resp, err := client.Get("http://" + lis.Addr().String() + "/debug/pprof/")
	if err != nil {
		t.Fatalf("get /debug/pprof/: %v", err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}
}

// provenance: derived
// verifies: profiling -- graceful shutdown: cancelling ctx stops the
// listener and ServeListener returns nil (the ctx.Done branch).
func TestServeListener_CancelShutsDownCleanly(t *testing.T) {
	client := &http.Client{Timeout: 5 * time.Second}
	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	addr := lis.Addr().String()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- ServeListener(ctx, lis) }()

	resp, err := client.Get("http://" + addr + "/debug/pprof/cmdline")
	if err != nil {
		t.Fatalf("get /debug/pprof/cmdline: %v", err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}

	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("ServeListener after cancel = %v, want nil", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("ServeListener did not return after ctx cancel")
	}
	if c, err := net.DialTimeout("tcp", addr, time.Second); err == nil {
		_ = c.Close()
		t.Fatal("listener still accepting after shutdown")
	}
}

// provenance: derived
// verifies: profiling -- a Serve failure that is not a deliberate close is
// surfaced, not swallowed (the errCh branch): a listener that is already
// closed makes Serve fail with net.ErrClosed, returned unchanged.
func TestServeListener_ServeErrorIsReturned(t *testing.T) {
	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	if err := lis.Close(); err != nil {
		t.Fatalf("close: %v", err)
	}
	done := make(chan error, 1)
	go func() { done <- ServeListener(context.Background(), lis) }()
	var got error
	select {
	case got = <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("ServeListener did not return for a closed listener")
	}
	if !errors.Is(got, net.ErrClosed) {
		t.Fatalf("ServeListener on closed listener = %v, want net.ErrClosed", got)
	}
}
