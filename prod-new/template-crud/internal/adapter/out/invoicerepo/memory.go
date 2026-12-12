// Package invoicerepo holds the two implementations of app.InvoiceRepository:
// Memory (the fake every unit test and the replay corpus use) and SQL (the
// Postgres adapter). Both are held to the same contract by contract_test.go.
package invoicerepo

import (
	"context"
	"sync"

	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

// Memory is the in-memory fake.
type Memory struct {
	mu   sync.Mutex
	rows map[string]domain.Invoice
}

func NewMemory() *Memory { return &Memory{rows: map[string]domain.Invoice{}} }

func (m *Memory) Create(_ context.Context, inv domain.Invoice) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, ok := m.rows[inv.ID]; ok {
		return domain.ErrAlreadyExists
	}
	inv.Version = 0
	m.rows[inv.ID] = inv
	return nil
}

func (m *Memory) Get(_ context.Context, id string) (domain.Invoice, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	inv, ok := m.rows[id]
	if !ok {
		return domain.Invoice{}, domain.ErrNotFound
	}
	return inv, nil
}

func (m *Memory) Update(_ context.Context, inv domain.Invoice) (domain.Invoice, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	cur, ok := m.rows[inv.ID]
	if !ok {
		return domain.Invoice{}, domain.ErrNotFound
	}
	if cur.Version != inv.Version {
		return domain.Invoice{}, domain.ErrConflict
	}
	inv.Version++
	m.rows[inv.ID] = inv
	return inv, nil
}
