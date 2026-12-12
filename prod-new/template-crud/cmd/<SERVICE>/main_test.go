package main

import (
	"errors"
	"testing"
)

// provenance: derived
// verifies: composition root (portAddr's ephemeral-vs-fixed port selection;
// the rest of main() is process glue, exercised against a real Postgres by
// the integration lane rather than padded here)
func TestPortAddr(t *testing.T) {
	if got := portAddr(0); got != "127.0.0.1:0" {
		t.Fatalf("portAddr(0) = %q, want 127.0.0.1:0", got)
	}
	if got := portAddr(9090); got != ":9090" {
		t.Fatalf("portAddr(9090) = %q, want :9090", got)
	}
}

// provenance: derived
// verifies: every boot error exits with the failed-to-start code (a CRUD
// service has no journal whose refusal needs a distinct code)
func TestExitCodeFor(t *testing.T) {
	if got := exitCodeFor(errNoDatabaseURL); got != exitFailedToStart {
		t.Fatalf("exitCodeFor(errNoDatabaseURL) = %d, want %d", got, exitFailedToStart)
	}
	if got := exitCodeFor(errors.New("x")); got != exitFailedToStart {
		t.Fatalf("exitCodeFor(other) = %d, want %d", got, exitFailedToStart)
	}
}

// provenance: derived
// verifies: run refuses to start without DATABASE_URL (a missing connection
// string is a start-up fault, never a silent in-memory fallback)
func TestRun_RefusesWithoutDatabaseURL(t *testing.T) {
	t.Setenv(databaseURLEnv, "")
	t.Setenv("HEALTH_PORT", "0")
	err := run(t.Context())
	if !errors.Is(err, errNoDatabaseURL) {
		t.Fatalf("run() = %v, want errNoDatabaseURL", err)
	}
}
