package config

import "testing"

// provenance: derived
// verifies: config loading (PPROF_ADDR is the explicit pprof exposure opt-in;
// unset means the loopback default applies in the composition root)
func TestLoad_PprofAddr(t *testing.T) {
	c, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if c.PprofAddr != "" {
		t.Fatalf("PprofAddr default = %q, want empty", c.PprofAddr)
	}
	t.Setenv("PPROF_ADDR", " 0.0.0.0:6060 ")
	c, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if c.PprofAddr != "0.0.0.0:6060" {
		t.Fatalf("PprofAddr = %q, want 0.0.0.0:6060", c.PprofAddr)
	}
}
