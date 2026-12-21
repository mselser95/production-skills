package settings

import (
	"strings"
	"testing"
)

func TestParse(t *testing.T) {
	cfg, err := Parse(strings.NewReader("# c\naddr = :80\nmax_conns = 10\nfeature.x = true\n"))
	if err != nil || cfg.Addr != ":80" || cfg.MaxConns != 10 || !cfg.Features["x"] {
		t.Fatalf("%+v %v", cfg, err)
	}
	if _, err := Parse(strings.NewReader("bogus = 1\n")); err == nil {
		t.Fatal("unknown key accepted")
	}
}

func TestReloadGood(t *testing.T) {
	var h Holder
	if err := h.Reload(strings.NewReader("addr = :81\nmax_conns = 5\n")); err != nil {
		t.Fatal(err)
	}
	if h.Get().Addr != ":81" {
		t.Fatalf("%+v", h.Get())
	}
}
