// Package settings holds the gateway's live configuration.
package settings

import (
	"bufio"
	"fmt"
	"io"
	"strconv"
	"strings"
)

// Config is one snapshot of the settings.
type Config struct {
	Addr     string
	MaxConns int
	Features map[string]bool
}

// Parse reads `key = value` lines (blank lines and `#` comments skipped):
// addr, max_conns, and `feature.<name> = true|false`. Unknown keys and malformed lines are errors.
func Parse(r io.Reader) (Config, error) {
	cfg := Config{Features: map[string]bool{}}
	sc := bufio.NewScanner(r)
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			return Config{}, fmt.Errorf("line %d: missing '='", n)
		}
		k, v = strings.TrimSpace(k), strings.TrimSpace(v)
		switch {
		case k == "addr":
			cfg.Addr = v
		case k == "max_conns":
			c, err := strconv.Atoi(v)
			if err != nil {
				return Config{}, fmt.Errorf("line %d: max_conns: %w", n, err)
			}
			cfg.MaxConns = c
		case strings.HasPrefix(k, "feature."):
			b, err := strconv.ParseBool(v)
			if err != nil {
				return Config{}, fmt.Errorf("line %d: %s: %w", n, k, err)
			}
			cfg.Features[strings.TrimPrefix(k, "feature.")] = b
		default:
			return Config{}, fmt.Errorf("line %d: unknown key %q", n, k)
		}
	}
	return cfg, sc.Err()
}

// Holder serves the current Config to the request path.
type Holder struct {
	cfg     Config
	version uint64
}

// Get returns the current config.
func (h *Holder) Get() Config { return h.cfg }

// Version counts reloads.
func (h *Holder) Version() uint64 { return h.version }

// Reload re-reads the settings (SIGHUP).
func (h *Holder) Reload(r io.Reader) error {
	cfg, err := Parse(r)
	if err != nil {
		return err
	}
	h.cfg = cfg
	h.version++
	return nil
}
