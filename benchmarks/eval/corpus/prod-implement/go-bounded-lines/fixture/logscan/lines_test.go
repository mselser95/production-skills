package logscan

import (
	"strings"
	"testing"
)

func TestLines(t *testing.T) {
	got, err := Lines(strings.NewReader("a\nb\n"))
	if err != nil || len(got) != 2 || got[0] != "a" || got[1] != "b" {
		t.Fatalf("%q %v", got, err)
	}
}
