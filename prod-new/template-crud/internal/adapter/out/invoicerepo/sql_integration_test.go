//go:build integration

package invoicerepo

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"testing"

	_ "github.com/jackc/pgx/v5/stdlib"

	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

// openPG connects to the Postgres named by INTEGRATION_PG_DSN, applies
// migrations/001_invoices.sql and empties the table. An unset DSN FAILS: a
// skipped integration lane would be green while proving nothing.
func openPG(t *testing.T) *sql.DB {
	t.Helper()
	dsn := os.Getenv("INTEGRATION_PG_DSN")
	if dsn == "" {
		t.Fatal("INTEGRATION_PG_DSN is unset: the integration lane needs a real Postgres")
	}
	db, err := sql.Open("pgx", dsn)
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	t.Cleanup(func() { _ = db.Close() })
	ddl, err := os.ReadFile("../../../../migrations/001_invoices.sql")
	if err != nil {
		t.Fatalf("read migration: %v", err)
	}
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, string(ddl)); err != nil {
		t.Fatalf("apply migration: %v", err)
	}
	if _, err := db.ExecContext(ctx, `TRUNCATE invoices`); err != nil {
		t.Fatalf("truncate: %v", err)
	}
	return db
}

// provenance: derived
// verifies: repository-contract (tier-policy: integration_fidelity =
// hermetic_plus_one_real -- the SAME contract the fake and the in-test driver
// pass, over a real Postgres with the migration applied)
func TestSQLContract_RealPostgres(t *testing.T) {
	runRepositoryContract(t, NewSQL(openPG(t)))
}

// provenance: derived
// verifies: optimistic-concurrency (two writers read the same version; the
// first Update wins, the second gets ErrConflict and the row keeps the
// winner's data -- the `AND version = $4` guard, on a real database)
func TestSQL_RealPostgres_OptimisticConcurrency(t *testing.T) {
	ctx := context.Background()
	r := NewSQL(openPG(t))
	inv, _ := domain.NewInvoice("oc", "7")
	if err := r.Create(ctx, inv); err != nil {
		t.Fatalf("create: %v", err)
	}
	a, err := r.Get(ctx, "oc")
	if err != nil {
		t.Fatal(err)
	}
	b, err := r.Get(ctx, "oc")
	if err != nil {
		t.Fatal(err)
	}
	issued, _ := a.Transition(domain.StatusIssued)
	voided, _ := b.Transition(domain.StatusVoid)
	if _, err := r.Update(ctx, issued); err != nil {
		t.Fatalf("first update: %v", err)
	}
	if _, err := r.Update(ctx, voided); !errors.Is(err, domain.ErrConflict) {
		t.Fatalf("second update from the same version: %v, want ErrConflict", err)
	}
	got, err := r.Get(ctx, "oc")
	if err != nil || got.Status != domain.StatusIssued || got.Version != 1 {
		t.Fatalf("row after the lost race: %+v, %v", got, err)
	}
}
