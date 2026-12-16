package slug

import "testing"

func TestMake(t *testing.T) {
	if got := Make("Hello   Big World"); got != "hello-big-world" {
		t.Fatalf("Make = %q", got)
	}
}
