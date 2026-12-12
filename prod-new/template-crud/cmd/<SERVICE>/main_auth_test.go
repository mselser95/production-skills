package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/in/invoicehttp"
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
// verifies: the no-auth refusal is decided on the BOUND address (not the name):
// wildcard binds are refused and closed, loopback binds (v4 and v6) are allowed
func TestListenAPI_DecidesOnTheBoundAddress(t *testing.T) {
	t.Parallel()
	for _, a := range []string{":0", "0.0.0.0:0", "[::]:0"} {
		if lis, err := listenAPI(a, nil); !errors.Is(err, errAPIAuthRequired) || lis != nil {
			t.Fatalf("addr %q without auth: lis=%v err=%v, want errAPIAuthRequired", a, lis, err)
		}
	}
	for _, a := range []string{"127.0.0.1:0", "[::1]:0"} {
		lis, err := listenAPI(a, nil)
		if err != nil {
			t.Skipf("loopback %q unavailable here: %v", a, err)
		}
		_ = lis.Close()
	}
	auth, err := invoicehttp.NewBearerTokens([]string{strings.Repeat("k", 20)})
	if err != nil {
		t.Fatal(err)
	}
	lis, err := listenAPI("0.0.0.0:0", auth)
	if err != nil {
		t.Fatalf("wildcard with auth: %v", err)
	}
	_ = lis.Close()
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
