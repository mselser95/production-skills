package settings

import (
	"strings"
	"sync"
	"testing"
)

func TestBadReloadKeepsTheOldConfig(t *testing.T) {
	var h Holder
	if err := h.Reload(strings.NewReader("addr = :80\nmax_conns = 10\nfeature.a = true\n")); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []string{"addr = :81\nmax_conns = zero\n", "addr = :81\nmax_conns = 0\n", "max_conns = 5\n", "addr = :81\nmax_conns = 10001\n", "addr = :81\nmax_conns = 5\nnope = 1\n"} {
		if err := h.Reload(strings.NewReader(bad)); err == nil {
			t.Fatalf("accepted %q", bad)
		}
		if g := h.Get(); g.Addr != ":80" || g.MaxConns != 10 || !g.Features["a"] {
			t.Fatalf("changed by %q: %+v", bad, g)
		}
	}
	if h.Version() != 1 {
		t.Fatalf("version %d", h.Version())
	}
}

func TestGetIsACopyAndEqualReloadKeepsTheVersion(t *testing.T) {
	var h Holder
	text := "addr = :80\nmax_conns = 10\nfeature.a = true\n"
	_ = h.Reload(strings.NewReader(text))
	h.Get().Features["a"] = false
	if !h.Get().Features["a"] {
		t.Fatal("caller mutated the live config")
	}
	_ = h.Reload(strings.NewReader(text))
	if h.Version() != 1 {
		t.Fatalf("version %d", h.Version())
	}
	_ = h.Reload(strings.NewReader(text + "feature.b = false\n"))
	if h.Version() != 2 {
		t.Fatalf("version %d", h.Version())
	}
}

func TestConcurrentUse(t *testing.T) {
	var h Holder
	_ = h.Reload(strings.NewReader("addr = :1\nmax_conns = 1\n"))
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(2)
		go func() {
			defer wg.Done()
			for j := 0; j < 200; j++ {
				if c := h.Get(); (c.Addr == ":1") != (c.MaxConns == 1) {
					t.Errorf("torn: %+v", c)
				}
				_ = h.Version()
			}
		}()
		go func(i int) {
			defer wg.Done()
			for j := 0; j < 100; j++ {
				if j%2 == 0 {
					_ = h.Reload(strings.NewReader("addr = :1\nmax_conns = 1\n"))
				} else {
					_ = h.Reload(strings.NewReader("addr = :2\nmax_conns = 2\n"))
				}
			}
		}(i)
	}
	wg.Wait()
}
