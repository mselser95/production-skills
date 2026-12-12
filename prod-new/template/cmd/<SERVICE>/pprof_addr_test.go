package main

import "testing"

// provenance: derived
// verifies: pprof is not network-reachable by default (heap/goroutine dumps
// and CPU profiles): the default binds loopback, PPROF_ADDR is the explicit
// opt-in, and health keeps the all-interfaces binding kubelet probes need
func TestPprofAddr_LoopbackByDefaultOptInHonoured(t *testing.T) {
	if got := pprofAddr(6060, ""); got != "127.0.0.1:6060" {
		t.Fatalf("pprofAddr default = %q, want 127.0.0.1:6060", got)
	}
	if got := pprofAddr(6060, "0.0.0.0:7070"); got != "0.0.0.0:7070" {
		t.Fatalf("pprofAddr opt-in = %q, want 0.0.0.0:7070", got)
	}
	if got := portAddr(8080); got != ":8080" {
		t.Fatalf("health portAddr(8080) = %q, want :8080 (probes hit the pod IP)", got)
	}
}
