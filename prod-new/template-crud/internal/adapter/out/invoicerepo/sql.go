package invoicerepo

import (
	"context"
	"database/sql"
	"errors"

	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

// SQL is the Postgres adapter over database/sql: the composition root opens
// the *sql.DB with the pgx stdlib driver (a dependency of the root, not of
// this package, so the template's go.mod stays dependency-free here).
// Schema: migrations/001_invoices.sql.
type SQL struct{ db *sql.DB }

func NewSQL(db *sql.DB) *SQL { return &SQL{db: db} }

const (
	qInsert = `INSERT INTO invoices (id, amount, status, version) VALUES ($1, $2, $3, 0) ON CONFLICT (id) DO NOTHING`
	qGet    = `SELECT id, amount, status, version FROM invoices WHERE id = $1`
	qUpdate = `UPDATE invoices SET amount = $2, status = $3, version = version + 1 WHERE id = $1 AND version = $4`
)

func (r *SQL) Create(ctx context.Context, inv domain.Invoice) error {
	res, err := r.db.ExecContext(ctx, qInsert, inv.ID, inv.Amount, string(inv.Status))
	if err != nil {
		return err
	}
	n, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if n == 0 {
		return domain.ErrAlreadyExists
	}
	return nil
}

func (r *SQL) Get(ctx context.Context, id string) (domain.Invoice, error) {
	var inv domain.Invoice
	var status string
	err := r.db.QueryRowContext(ctx, qGet, id).Scan(&inv.ID, &inv.Amount, &status, &inv.Version)
	if errors.Is(err, sql.ErrNoRows) {
		return domain.Invoice{}, domain.ErrNotFound
	}
	if err != nil {
		return domain.Invoice{}, err
	}
	inv.Status = domain.Status(status)
	return inv, nil
}

func (r *SQL) Update(ctx context.Context, inv domain.Invoice) (domain.Invoice, error) {
	res, err := r.db.ExecContext(ctx, qUpdate, inv.ID, inv.Amount, string(inv.Status), inv.Version)
	if err != nil {
		return domain.Invoice{}, err
	}
	n, err := res.RowsAffected()
	if err != nil {
		return domain.Invoice{}, err
	}
	if n == 0 {
		// Zero rows is either a lost race or a missing row; tell them apart.
		if _, gerr := r.Get(ctx, inv.ID); gerr != nil {
			return domain.Invoice{}, gerr
		}
		return domain.Invoice{}, domain.ErrConflict
	}
	inv.Version++
	return inv, nil
}
