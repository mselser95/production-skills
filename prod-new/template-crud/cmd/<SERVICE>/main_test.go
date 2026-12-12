package main

import (
	"errors"
	"strings"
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

// provenance: derived
// verifies: run() binds the API through listenAPI: a non-loopback bind without
// auth is refused (errAPIAuthRequired) before anything is served, and a
// loopback bind without auth proceeds past the bind (next failure is the
// database ping, not the refusal). Ephemeral ports only.
func TestRun_APIBindGoesThroughListenAPI(t *testing.T) {
	for _, tc := range []struct {
		name, addr string
		want       error
		wantMsg    string
	}{
		{"wildcard v4 refused", "0.0.0.0:0", errAPIAuthRequired, ""},
		{"wildcard v6 refused", "[::]:0", errAPIAuthRequired, ""},
		{"loopback proceeds", "127.0.0.1:0", nil, "ping database"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			// Syntactically valid, unreachable: it is never dialled when the
			// bind is refused, and fails at ping (not at the bind) otherwise.
			t.Setenv(databaseURLEnv, "postgres://u:p@127.0.0.1:1/db?connect_timeout=1")
			t.Setenv("HEALTH_PORT", "0")
			t.Setenv(apiAddrEnv, tc.addr)
			t.Setenv(apiTokensEnv, "")
			t.Setenv(apiTokensFileEnv, "")
			err := run(t.Context())
			if tc.want != nil && !errors.Is(err, tc.want) {
				t.Fatalf("run() = %v, want %v", err, tc.want)
			}
			if tc.wantMsg != "" && (err == nil || !strings.Contains(err.Error(), tc.wantMsg) || errors.Is(err, errAPIAuthRequired)) {
				t.Fatalf("run() = %v, want a %q failure past the bind", err, tc.wantMsg)
			}
		})
	}
}
