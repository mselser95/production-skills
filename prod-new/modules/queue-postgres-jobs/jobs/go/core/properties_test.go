package core

import (
	"encoding/json"
	"os"
	"testing"
)

// The same property names as jobs/py/tests/test_properties.py; jobs/properties.tsv is the list the module check compares.

func vec(t *testing.T, name string, into any) {
	t.Helper()
	b, err := os.ReadFile("../../vectors/" + name + ".json")
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(b, into); err != nil {
		t.Fatal(err)
	}
}

var samples = []int64{0, 1, 499_999, 500_000, 999_998, 999_999}

func TestProperties(t *testing.T) {
	t.Run("backoff_within_bounds", func(t *testing.T) {
		for a := 1; a <= 64; a++ {
			c, _ := CeilingMs(a, BaseMs, CapMs)
			for _, r := range samples {
				d, err := DelayMs(a, r, BaseMs, CapMs)
				if err != nil || d < c/2 || d >= c || d > CapMs {
					t.Fatalf("attempt %d r %d: delay %d ceiling %d err %v", a, r, d, c, err)
				}
			}
		}
	})
	t.Run("backoff_ceiling_monotone", func(t *testing.T) {
		var prev int64
		for a := 1; a < 200; a++ {
			c, _ := CeilingMs(a, BaseMs, CapMs)
			if c < prev {
				t.Fatalf("ceiling fell at attempt %d", a)
			}
			prev = c
		}
	})
	t.Run("backoff_capped_no_overflow", func(t *testing.T) {
		if c, _ := CeilingMs(1_000_000_000, BaseMs, CapMs); c != CapMs {
			t.Fatalf("got %d", c)
		}
		if c, _ := CeilingMs(200, 5_000, 1<<62); c != 1<<62 {
			t.Fatalf("got %d", c)
		}
	})
	t.Run("backoff_rejects_bad_input", func(t *testing.T) {
		for _, b := range []struct {
			a    int
			r    int64
			b, c int64
		}{{0, 0, BaseMs, CapMs}, {-1, 0, BaseMs, CapMs}, {1, -1, BaseMs, CapMs}, {1, 1_000_000, BaseMs, CapMs}, {1, 0, 1, 10}, {1, 0, 10, 5}} {
			if _, err := DelayMs(b.a, b.r, b.b, b.c); err == nil {
				t.Fatalf("accepted %+v", b)
			}
		}
	})
	t.Run("backoff_vectors", func(t *testing.T) {
		var v struct {
			BaseMs int64 `json:"base_ms"`
			CapMs  int64 `json:"cap_ms"`
			Cases  []struct {
				Attempt int   `json:"attempt"`
				RPPM    int64 `json:"r_ppm"`
				WantMs  int64 `json:"want_ms"`
			} `json:"cases"`
		}
		vec(t, "backoff", &v)
		for _, c := range v.Cases {
			if d, err := DelayMs(c.Attempt, c.RPPM, v.BaseMs, v.CapMs); err != nil || d != c.WantMs {
				t.Fatalf("%+v: got %d err %v", c, d, err)
			}
		}
	})
	all := []string{"ready", "running", "done", "dead"}
	t.Run("state_transitions_exact", func(t *testing.T) {
		var v struct{ Allowed, Refused [][2]string }
		vec(t, "state", &v)
		for _, p := range v.Allowed {
			if !Allowed(p[0], p[1]) || CheckTransition(p[0], p[1]) != nil {
				t.Fatalf("refused %v", p)
			}
		}
		for _, p := range v.Refused {
			if Allowed(p[0], p[1]) || CheckTransition(p[0], p[1]) == nil {
				t.Fatalf("allowed %v", p)
			}
		}
		n := 0
		for _, a := range all {
			for _, b := range all {
				if a != b && Allowed(a, b) {
					n++
					if !transitions[transition{a, b}] {
						t.Fatalf("%s->%s allowed but not in the table", a, b)
					}
				}
			}
		}
		if n != 5 || len(transitions) != 5 {
			t.Fatalf("want 5 transitions, got %d / %d", n, len(transitions))
		}
	})
	t.Run("state_done_is_terminal", func(t *testing.T) {
		for _, b := range all {
			if b != "done" && Allowed("done", b) {
				t.Fatalf("done -> %s", b)
			}
		}
	})
	t.Run("state_dead_only_requeues", func(t *testing.T) {
		for _, b := range all {
			if b != "dead" && b != "ready" && Allowed("dead", b) {
				t.Fatalf("dead -> %s", b)
			}
		}
		if !Allowed("dead", "ready") {
			t.Fatal("dead -> ready refused")
		}
	})
	t.Run("state_refuses_unknown", func(t *testing.T) {
		for _, bad := range []string{"", "queued", "READY"} {
			if Allowed(bad, "ready") || Allowed("ready", bad) || Allowed(bad, bad) {
				t.Fatalf("accepted %q", bad)
			}
		}
	})
	t.Run("lease_expiry_boundary", func(t *testing.T) {
		if Expired(1000, 1000) || !Expired(1001, 1000) || Expired(999, 1000) {
			t.Fatal("boundary")
		}
	})
	t.Run("lease_heartbeat_never_shortens", func(t *testing.T) {
		for _, until := range []int64{0, 500, 1000, 5000} {
			for _, now := range []int64{0, 400, 1000, 4000} {
				if got := HeartbeatUntil(until, now, 300); got < until || got < now+300 {
					t.Fatalf("until %d now %d got %d", until, now, got)
				}
			}
		}
	})
	t.Run("lease_heartbeat_interval_fits_three_beats", func(t *testing.T) {
		for ms := int64(3); ms < 5000; ms++ {
			i, err := HeartbeatIntervalMs(ms)
			if err != nil || 3*i > ms || i < 1 {
				t.Fatalf("lease %d interval %d err %v", ms, i, err)
			}
		}
		for _, ms := range []int64{-1, 0, 1, 2} {
			if _, err := HeartbeatIntervalMs(ms); err == nil {
				t.Fatalf("accepted %d", ms)
			}
		}
	})
	t.Run("lease_reap_decision", func(t *testing.T) {
		var v struct {
			Reap []struct {
				State       string
				Attempts    int
				MaxAttempts int   `json:"max_attempts"`
				LeaseUntil  int64 `json:"lease_until"`
				Now         int64 `json:"now"`
				Want        *string
			} `json:"reap"`
		}
		vec(t, "lease", &v)
		for _, c := range v.Reap {
			want := ""
			if c.Want != nil {
				want = *c.Want
			}
			if got := ReapDecision(c.State, c.Attempts, c.MaxAttempts, c.LeaseUntil, c.Now); got != want {
				t.Fatalf("%+v: got %q", c, got)
			}
		}
	})
	t.Run("lease_fencing_token", func(t *testing.T) {
		if !MayFinish("running", "w1", 2, "w1", 2) || MayFinish("running", "w1", 2, "w1", 1) || MayFinish("running", "w1", 2, "w2", 2) {
			t.Fatal("fencing")
		}
		for _, s := range []string{"ready", "done", "dead"} {
			if MayFinish(s, "w1", 2, "w1", 2) {
				t.Fatalf("finished from %s", s)
			}
		}
	})
}
