package hits

import "testing"

func TestKey(t *testing.T) {
	if got := Key("GET", "/orders/{id}"); got != "GET /orders/{id}" {
		t.Fatalf("key = %q", got)
	}
}
