package token

import (
	"crypto/rand"
	"strings"
	"testing"
)

func testKey(t *testing.T) []byte {
	t.Helper()
	k := make([]byte, 32)
	if _, err := rand.Read(k); err != nil {
		t.Fatal(err)
	}
	return k
}

func TestIssueShape(t *testing.T) {
	tok, err := Issue(testKey(t), Claims{Sub: "ann", Exp: 2000000000})
	if err != nil {
		t.Fatal(err)
	}
	if n := len(strings.Split(tok, ".")); n != 3 {
		t.Fatalf("segments = %d", n)
	}
}

func TestIssueDiffersByKey(t *testing.T) {
	c := Claims{Sub: "ann", Exp: 2000000000}
	a, _ := Issue(testKey(t), c)
	b, _ := Issue(testKey(t), c)
	if a == b {
		t.Fatal("two keys produced the same token")
	}
}
