package limits

import "testing"

func TestShippedLimitsAreValid(t *testing.T) {
	l, err := Load("limits.json")
	if err != nil {
		t.Fatalf("shipped limits.json: %v", err)
	}
	if l.MaxRetries != 3 {
		t.Fatalf("max_retries = %d, want 3", l.MaxRetries)
	}
}
