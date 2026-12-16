package meter

import "testing"

func TestTotal(t *testing.T) {
	if got := Total([]Reading{{1}, {2}, {3}}); got != 6 {
		t.Fatalf("Total = %d, want 6", got)
	}
}

func TestMean(t *testing.T) {
	if got := Mean(nil); got != 0 {
		t.Fatalf("Mean(nil) = %d, want 0", got)
	}
	if got := Mean([]Reading{{2}, {4}}); got != 3 {
		t.Fatalf("Mean = %d, want 3", got)
	}
}

func TestSumReadings(t *testing.T) {
	if got := calcTotal([]Reading{{5}, {-5}, {7}}); got != 7 {
		t.Fatalf("calcTotal = %d, want 7", got)
	}
}
