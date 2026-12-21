package logscan

import (
	"errors"
	"strings"
	"testing"
	"testing/iotest"
)

func collect(t *testing.T, in string, max int) ([]string, Stats, error) {
	t.Helper()
	var got []string
	st, err := Scan(iotest.OneByteReader(strings.NewReader(in)), max, func(l string) error { got = append(got, l); return nil })
	return got, st, err
}

func TestScanTerminatorsAndLimit(t *testing.T) {
	got, st, err := collect(t, "a\r\n\n12345678\r\n123456789\nlast", 8)
	if err != nil || strings.Join(got, "|") != "a||12345678|last" || st.Lines != 4 || st.TooLong != 1 {
		t.Fatalf("%q %+v %v", got, st, err)
	}
}

func TestScanBadMaxAndFnError(t *testing.T) {
	if _, err := Scan(strings.NewReader("a\n"), 0, nil); !errors.Is(err, ErrBadMax) {
		t.Fatal(err)
	}
	stop := errors.New("stop")
	st, err := Scan(strings.NewReader("a\nb\n"), 4, func(string) error { return stop })
	if !errors.Is(err, stop) || st.Lines != 1 {
		t.Fatalf("%+v %v", st, err)
	}
}
