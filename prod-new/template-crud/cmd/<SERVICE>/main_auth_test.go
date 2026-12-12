package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// provenance: derived
// verifies: the invoice API binds loopback by default, and a non-loopback bind
// without a bearer token is refused (secure-by-default write surface)
func TestResolveAPI_DefaultsToLoopback(t *testing.T) {
	t.Parallel()
	addr, auth, err := resolveAPI(8080, "", "", "")
	if err != nil || addr != "127.0.0.1:8080" || auth != nil {
		t.Fatalf("resolveAPI default = %q, %v, %v; want 127.0.0.1:8080, nil auth", addr, auth, err)
	}
}

// provenance: derived
// verifies: non-loopback bind without credentials is refused; with one it is allowed
func TestResolveAPI_NonLoopbackNeedsAuth(t *testing.T) {
	t.Parallel()
	tok := strings.Repeat("k", 20)
	for _, a := range []string{":8080", "0.0.0.0:8080", "[::]:8080", "10.1.2.3:8080", "example.com:80", "garbage"} {
		if _, _, err := resolveAPI(8080, a, "", ""); !errors.Is(err, errAPIAuthRequired) {
			t.Fatalf("addr %q without auth: err = %v, want errAPIAuthRequired", a, err)
		}
		if _, auth, err := resolveAPI(8080, a, tok, ""); err != nil || auth == nil {
			t.Fatalf("addr %q with a token: err = %v auth = %v, want accepted", a, err, auth)
		}
	}
	for _, a := range []string{"127.0.0.1:1", "localhost:1", "[::1]:1"} {
		if _, _, err := resolveAPI(8080, a, "", ""); err != nil {
			t.Fatalf("loopback %q: %v", a, err)
		}
	}
}

// provenance: derived
// verifies: token sources: file works, a bad token fails without echoing it
func TestResolveAPI_TokenSourcesNeverEchoTokens(t *testing.T) {
	t.Parallel()
	good := strings.Repeat("g", 24)
	f := filepath.Join(t.TempDir(), "tokens")
	if err := os.WriteFile(f, []byte(good+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, auth, err := resolveAPI(1, ":1", "", f); err != nil || auth == nil {
		t.Fatalf("file tokens: %v %v", auth, err)
	}
	short := "shortsecret"
	_, _, err := resolveAPI(1, ":1", short, "")
	if err == nil || strings.Contains(err.Error(), short) {
		t.Fatalf("short token err = %v; want an error without the token", err)
	}
	_, _, err = resolveAPI(1, ":1", "", filepath.Join(t.TempDir(), "missing"))
	if err == nil {
		t.Fatal("missing token file accepted")
	}
}

// provenance: derived
// verifies: run() refuses a non-loopback API without auth BEFORE touching the database
func TestRun_RefusesNonLoopbackWithoutAuth(t *testing.T) {
	t.Setenv(apiAddrEnv, "0.0.0.0:0")
	t.Setenv(apiTokensEnv, "")
	t.Setenv(apiTokensFileEnv, "")
	t.Setenv(databaseURLEnv, "")
	t.Setenv("HEALTH_PORT", "0")
	if err := run(t.Context()); !errors.Is(err, errAPIAuthRequired) {
		t.Fatalf("run() = %v, want errAPIAuthRequired", err)
	}
}
