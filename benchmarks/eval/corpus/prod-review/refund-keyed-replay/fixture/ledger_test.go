package ledger

import (
	"errors"
	"strconv"
	"testing"
)

type memStore struct {
	rows map[string]Entry
	bal  map[string]int64
	n    int
}

func newMem() *memStore {
	return &memStore{rows: map[string]Entry{}, bal: map[string]int64{}}
}

func (m *memStore) Balance(acct string) (int64, error) { return m.bal[acct], nil }

func (m *memStore) Apply(e Entry) error {
	if _, dup := m.rows[e.ID]; dup {
		return ErrDuplicate
	}
	m.rows[e.ID] = e
	m.bal[e.Acct] += e.Amount
	return nil
}

func (m *memStore) NewID() string {
	m.n++
	return "gen-" + strconv.Itoa(m.n)
}

func TestDebitInsufficient(t *testing.T) {
	m := newMem()
	m.bal["a"] = 50
	if err := Debit(m, "d1", "a", 80); !errors.Is(err, ErrInsufficient) {
		t.Fatalf("err = %v, want ErrInsufficient", err)
	}
}

func TestDebitRepeatedIDRejected(t *testing.T) {
	m := newMem()
	m.bal["a"] = 100
	if err := Debit(m, "d1", "a", 30); err != nil {
		t.Fatal(err)
	}
	if err := Debit(m, "d1", "a", 30); !errors.Is(err, ErrDuplicate) {
		t.Fatalf("err = %v, want ErrDuplicate", err)
	}
	if m.bal["a"] != 70 {
		t.Fatalf("balance = %d, want 70", m.bal["a"])
	}
}

func TestAdjustUsesFreshIDs(t *testing.T) {
	m := newMem()
	if err := Adjust(m, "a", 5); err != nil {
		t.Fatal(err)
	}
	if err := Adjust(m, "a", 5); err != nil {
		t.Fatal(err)
	}
	if m.bal["a"] != 10 {
		t.Fatalf("balance = %d, want 10", m.bal["a"])
	}
}
