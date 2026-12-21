// Package logscan reads log files line by line.
package logscan

import (
	"io"
	"strings"
)

// Lines returns every line of r. It holds the whole input in memory.
func Lines(r io.Reader) ([]string, error) {
	data, err := io.ReadAll(r)
	if err != nil {
		return nil, err
	}
	s := strings.TrimSuffix(string(data), "\n")
	if s == "" {
		return nil, nil
	}
	return strings.Split(s, "\n"), nil
}
