package migrate

import (
	"os"
	"path/filepath"
	"testing"
)

func TestFilesSorted(t *testing.T) {
	dir := t.TempDir()
	for _, n := range []string{"0002_b.sql", "0001_a.sql", "notes.txt"} {
		if err := os.WriteFile(filepath.Join(dir, n), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	got, err := Files(dir)
	if err != nil || len(got) != 2 || filepath.Base(got[0]) != "0001_a.sql" {
		t.Fatalf("got %v, %v", got, err)
	}
}

func TestNoTransaction(t *testing.T) {
	if !NoTransaction("-- migrate:no-transaction\nSELECT 1;") {
		t.Fatal("directive not seen")
	}
	if NoTransaction("SELECT 1;\n-- migrate:no-transaction") {
		t.Fatal("directive only counts on the first line")
	}
}
