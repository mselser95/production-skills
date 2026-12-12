// Package app (CRUD example) orchestrates invoice writes through a repository
// port. It deliberately imports NEITHER internal/adapter NOR internal/platform:
// the port is declared here and satisfied structurally by
// internal/adapter/out/invoicerepo (Postgres) and its in-memory fake.
package app

import (
	"context"
	"errors"
	"fmt"

	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

// The repository's failure vocabulary lives in internal/domain
// (domain.ErrNotFound, ErrAlreadyExists, ErrConflict) so an outbound adapter
// can return it without importing this package (zone rule: adapter/out never
// imports app).

// InvoiceRepository is the persistence port. Create fails
// (domain.ErrAlreadyExists) on a duplicate id; Update writes only if the stored Version equals
// inv.Version and stores Version+1, else domain.ErrConflict; Get returns domain.ErrNotFound.
type InvoiceRepository interface {
	Create(ctx context.Context, inv domain.Invoice) error
	Get(ctx context.Context, id string) (domain.Invoice, error)
	Update(ctx context.Context, inv domain.Invoice) (domain.Invoice, error)
}

// Service is the application layer's use-case surface.
type Service struct{ repo InvoiceRepository }

// NewService requires its repository: a nil port is a wiring bug, not a mode.
func NewService(repo InvoiceRepository) (*Service, error) {
	if repo == nil {
		return nil, errors.New("app: nil InvoiceRepository")
	}
	return &Service{repo: repo}, nil
}

// CreateInvoice validates and persists a new draft invoice.
func (s *Service) CreateInvoice(ctx context.Context, id, amount string) (domain.Invoice, error) {
	inv, err := domain.NewInvoice(id, amount)
	if err != nil {
		return domain.Invoice{}, err
	}
	if err := s.repo.Create(ctx, inv); err != nil {
		return domain.Invoice{}, fmt.Errorf("create %q: %w", id, err)
	}
	return inv, nil
}

// MoveInvoice reads, applies the domain transition, and writes back with the
// optimistic version. A lost race surfaces as ErrConflict for the caller.
func (s *Service) MoveInvoice(ctx context.Context, id string, next domain.Status) (domain.Invoice, error) {
	cur, err := s.repo.Get(ctx, id)
	if err != nil {
		return domain.Invoice{}, fmt.Errorf("move %q: %w", id, err)
	}
	moved, err := cur.Transition(next)
	if err != nil {
		return domain.Invoice{}, err
	}
	out, err := s.repo.Update(ctx, moved)
	if err != nil {
		return domain.Invoice{}, fmt.Errorf("move %q: %w", id, err)
	}
	return out, nil
}

// GetInvoice returns the current row.
func (s *Service) GetInvoice(ctx context.Context, id string) (domain.Invoice, error) {
	return s.repo.Get(ctx, id)
}
