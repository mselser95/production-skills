// Package app (CRUD example) orchestrates invoice writes through a repository
// port. It deliberately imports NEITHER internal/adapter NOR internal/platform:
// the port is declared here and satisfied structurally by
// internal/adapter/out/invoicerepo (Postgres) and its in-memory fake.
package app

import (
	"context"
	"errors"
	"fmt"
	"sync"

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

// SpanFunc is the narrow tracing port the Service needs, satisfied
// structurally by internal/platform/observability.Tracer.StartSpan (adapted at
// the composition root) without importing that package. The context is threaded
// in BOTH directions: inbound so the span is a child of the caller's, outbound
// so the repository call runs inside it. A Service without SetTracer uses a
// no-op, so tracing is additive.
type SpanFunc func(ctx context.Context, name string, attrs map[string]string) (context.Context, func(err error))

func noopSpan(ctx context.Context, _ string, _ map[string]string) (context.Context, func(error)) {
	return ctx, func(error) {}
}

// Span names this Service emits; observability/spans.yaml declares exactly
// these (TestSpansYAML_MatchesServiceSpanNames diffs them both ways).
const (
	spanCreate = "svc.invoice.create"
	spanMove   = "svc.invoice.move"
	spanGet    = "svc.invoice.get"
)

// Service is the application layer's use-case surface.
type Service struct {
	repo InvoiceRepository

	mu        sync.RWMutex
	spanStart SpanFunc
}

// SetTracer wires a real tracing backend; nil restores the no-op.
func (s *Service) SetTracer(fn SpanFunc) {
	if fn == nil {
		fn = noopSpan
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.spanStart = fn
}

func (s *Service) span(ctx context.Context, name, id string) (context.Context, func(error)) {
	s.mu.RLock()
	fn := s.spanStart
	s.mu.RUnlock()
	return fn(ctx, name, map[string]string{"invoice_id": id})
}

// NewService requires its repository: a nil port is a wiring bug, not a mode.
func NewService(repo InvoiceRepository) (*Service, error) {
	if repo == nil {
		return nil, errors.New("app: nil InvoiceRepository")
	}
	return &Service{repo: repo, spanStart: noopSpan}, nil
}

// CreateInvoice validates and persists a new draft invoice.
func (s *Service) CreateInvoice(ctx context.Context, id, amount string) (_ domain.Invoice, err error) {
	ctx, end := s.span(ctx, spanCreate, id)
	defer func() { end(err) }()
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
func (s *Service) MoveInvoice(ctx context.Context, id string, next domain.Status) (_ domain.Invoice, err error) {
	ctx, end := s.span(ctx, spanMove, id)
	defer func() { end(err) }()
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
func (s *Service) GetInvoice(ctx context.Context, id string) (_ domain.Invoice, err error) {
	ctx, end := s.span(ctx, spanGet, id)
	defer func() { end(err) }()
	return s.repo.Get(ctx, id)
}
