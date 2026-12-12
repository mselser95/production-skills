package domain

import (
	"errors"
	"fmt"
	"strings"
)

// Status is an invoice's lifecycle state. It is a plain state machine over a
// current row, NOT a fold over a log: there is no Apply(state, event), and
// nothing here is replayed. Writes are arbitrary and go through a repository
// port (internal/app.InvoiceRepository).
type Status string

const (
	StatusDraft  Status = "draft"
	StatusIssued Status = "issued"
	StatusPaid   Status = "paid"
	StatusVoid   Status = "void"
)

var (
	ErrEmptyID           = errors.New("domain: empty invoice id")
	ErrIllegalTransition = errors.New("domain: illegal status transition")
	// Repository outcomes, shared by the port (app) and its adapters.
	ErrNotFound      = errors.New("domain: invoice not found")
	ErrAlreadyExists = errors.New("domain: invoice already exists")
	ErrConflict      = errors.New("domain: version conflict")
)

// Invoice is the aggregate. Version is the optimistic-concurrency token the
// repository increments on every successful write.
type Invoice struct {
	ID      string
	Amount  string // decimal string, Scale fractional digits at most; see ParseAmount
	Status  Status
	Version int64
}

// NewInvoice validates and returns a draft invoice at version 0.
func NewInvoice(id, amount string) (Invoice, error) {
	if strings.TrimSpace(id) == "" {
		return Invoice{}, ErrEmptyID
	}
	if err := ValidateAmount(amount); err != nil {
		return Invoice{}, fmt.Errorf("invoice %q: %w", id, err)
	}
	return Invoice{ID: id, Amount: amount, Status: StatusDraft}, nil
}

var transitions = map[Status][]Status{
	StatusDraft:  {StatusIssued, StatusVoid},
	StatusIssued: {StatusPaid, StatusVoid},
}

// Transition returns the invoice moved to next, or ErrIllegalTransition.
// Paid and void are terminal. The receiver is not mutated.
func (i Invoice) Transition(next Status) (Invoice, error) {
	for _, allowed := range transitions[i.Status] {
		if allowed == next {
			i.Status = next
			return i, nil
		}
	}
	return Invoice{}, fmt.Errorf("%w: %s -> %s", ErrIllegalTransition, i.Status, next)
}
