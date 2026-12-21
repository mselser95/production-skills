package migrate

import (
	"path/filepath"
	"sort"
	"strings"
)

// Files lists the .sql migrations of dir in apply order (by file name).
func Files(dir string) ([]string, error) {
	names, err := filepath.Glob(filepath.Join(dir, "*.sql"))
	if err != nil {
		return nil, err
	}
	sort.Strings(names)
	return names, nil
}

// NoTransaction reports whether a migration asks to run outside a transaction
// (its first line is "-- migrate:no-transaction"), as CREATE INDEX CONCURRENTLY needs.
func NoTransaction(sql string) bool {
	first, _, _ := strings.Cut(sql, "\n")
	return strings.TrimSpace(first) == "-- migrate:no-transaction"
}
