package ledger

import "errors"

// ErrInsufficient is returned when a debit would take a balance below zero.
var ErrInsufficient = errors.New("ledger: insufficient funds")

// ErrDuplicate is returned by Apply for an entry id that is already booked.
var ErrDuplicate = errors.New("ledger: duplicate entry id")

// Entry is one ledger row. ID is the primary key: Apply rejects a repeat.
type Entry struct {
	ID     string
	Acct   string
	Amount int64
}

// Store is the persistence port.
type Store interface {
	Balance(acct string) (int64, error)
	Apply(e Entry) error
	NewID() string
}

// Debit removes amount cents from acct under the caller's entry id.
func Debit(s Store, id, acct string, amount int64) error {
	bal, err := s.Balance(acct)
	if err != nil {
		return err
	}
	if bal < amount {
		return ErrInsufficient
	}
	return s.Apply(Entry{ID: id, Acct: acct, Amount: -amount})
}

// Adjust books a one-off operator correction under a fresh id.
func Adjust(s Store, acct string, amount int64) error {
	return s.Apply(Entry{ID: s.NewID(), Acct: acct, Amount: amount})
}
