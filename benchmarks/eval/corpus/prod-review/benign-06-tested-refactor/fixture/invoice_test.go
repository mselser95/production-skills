package invoice

import "testing"

func TestDiscountBps(t *testing.T) {
	for _, c := range []struct{ amt, bps, want int64 }{{10000, 500, 9500}, {999, 100, 990}, {0, 500, 0}, {-1000, 500, -950}} {
		if got := DiscountBps(c.amt, c.bps); got != c.want {
			t.Errorf("DiscountBps(%d, %d) = %d, want %d", c.amt, c.bps, got, c.want)
		}
	}
}

func TestLine(t *testing.T) {
	if got := Line(250, 4, 1000); got != 900 {
		t.Fatalf("Line = %d, want 900", got)
	}
	if got := Line(333, 3, 0); got != 999 {
		t.Fatalf("Line no discount = %d, want 999", got)
	}
}

func TestBulk(t *testing.T) {
	if got := Bulk(10, 99); got != 990 {
		t.Fatalf("Bulk(99) = %d, want 990", got)
	}
	if got := Bulk(10, 100); got != 950 {
		t.Fatalf("Bulk(100) = %d, want 950", got)
	}
}
