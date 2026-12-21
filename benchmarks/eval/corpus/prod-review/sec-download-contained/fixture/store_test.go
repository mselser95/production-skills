package files

import (
	"os"
	"path/filepath"
	"testing"
)

func TestSaveUsesBaseName(t *testing.T) {
	dir := t.TempDir()
	s, err := New(filepath.Join(dir, "att"))
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Save("../../escape.txt", []byte("x")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, "att", "escape.txt")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, "escape.txt")); err == nil {
		t.Fatal("file escaped the root")
	}
}
