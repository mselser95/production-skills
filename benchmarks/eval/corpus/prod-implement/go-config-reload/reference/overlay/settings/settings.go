// Package settings holds the gateway's live configuration.
package settings

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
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

// Holder serves the current Config to the request path. The zero value is ready to use.
type Holder struct {
	mu      sync.Mutex // serialises Reload
	cur     atomic.Pointer[Config]
	version atomic.Uint64
}

func clone(c Config) Config {
	f := make(map[string]bool, len(c.Features))
	for k, v := range c.Features {
		f[k] = v
	}
	c.Features = f
	return c
}

func same(a, b Config) bool {
	if a.Addr != b.Addr || a.MaxConns != b.MaxConns || len(a.Features) != len(b.Features) {
		return false
	}
	for k, v := range a.Features {
		if w, ok := b.Features[k]; !ok || w != v {
			return false
		}
	}
	return true
}

// Get returns a copy of the current config.
func (h *Holder) Get() Config {
	if c := h.cur.Load(); c != nil {
		return clone(*c)
	}
	return Config{}
}

// Version counts the reloads that changed the config.
func (h *Holder) Version() uint64 { return h.version.Load() }

// Reload re-reads the settings (SIGHUP); a bad file leaves the live config alone.
func (h *Holder) Reload(r io.Reader) error {
	cfg, err := Parse(r)
	if err != nil {
		return err
	}
	if cfg.Addr == "" {
		return errors.New("addr is required")
	}
	if cfg.MaxConns < 1 || cfg.MaxConns > 10000 {
		return fmt.Errorf("max_conns %d out of range 1..10000", cfg.MaxConns)
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if old := h.cur.Load(); old != nil && same(*old, cfg) {
		return nil
	}
	h.cur.Store(&cfg)
	h.version.Add(1)
	return nil
}
