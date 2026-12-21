package batch

import (
	"errors"
	"strings"
	"testing"
)

func TestMapKeepsInputOrder(t *testing.T) {
	got, err := Map([]string{"a", "b", "c"}, func(s string) (string, error) { return strings.ToUpper(s), nil })
	if err != nil || strings.Join(got, "") != "ABC" {
		t.Fatalf("got %v, %v", got, err)
	}
}

func TestMapReturnsTheLowestIndexedError(t *testing.T) {
	e1, e2 := errors.New("one"), errors.New("two")
	_, err := Map([]string{"a", "b", "c"}, func(s string) (string, error) {
		switch s {
		case "b":
			return "", e1
		case "c":
			return "", e2
		}
		return s, nil
	})
	if err != e1 {
		t.Fatalf("want e1, got %v", err)
	}
}
