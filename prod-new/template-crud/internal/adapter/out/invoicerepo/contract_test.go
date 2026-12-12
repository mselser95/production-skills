package invoicerepo

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"errors"
	"io"
	"sync"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

type repo interface {
	Create(context.Context, domain.Invoice) error
	Get(context.Context, string) (domain.Invoice, error)
	Update(context.Context, domain.Invoice) (domain.Invoice, error)
}

// provenance: derived
// verifies: repository-contract (tier-policy: the fake and the SQL adapter
// must be indistinguishable through the port; a fake that is more lenient
// than the adapter makes every unit test above it vacuous)
func TestRepositoryContract(t *testing.T) {
	t.Parallel()
	impls := map[string]func(t *testing.T) repo{
		"memory": func(*testing.T) repo { return NewMemory() },
		"sql":    func(t *testing.T) repo { return NewSQL(openFakeDB(t)) },
	}
	for name, mk := range impls {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			runRepositoryContract(t, mk(t))
		})
	}
}

// runRepositoryContract is the one contract; the integration lane (sql_integration_test.go)
// runs it against a real Postgres.
func runRepositoryContract(t *testing.T, r repo) {
	t.Helper()
	ctx := context.Background()
	if _, err := r.Get(ctx, "x"); !errors.Is(err, domain.ErrNotFound) {
		t.Fatalf("get missing: %v", err)
	}
	inv, _ := domain.NewInvoice("x", "5")
	if err := r.Create(ctx, inv); err != nil {
		t.Fatalf("create: %v", err)
	}
	if err := r.Create(ctx, inv); !errors.Is(err, domain.ErrAlreadyExists) {
		t.Fatalf("duplicate create: %v", err)
	}
	moved, _ := inv.Transition(domain.StatusIssued)
	out, err := r.Update(ctx, moved)
	if err != nil || out.Version != 1 || out.Status != domain.StatusIssued {
		t.Fatalf("update: %+v, %v", out, err)
	}
	if _, err := r.Update(ctx, moved); !errors.Is(err, domain.ErrConflict) { // stale version 0
		t.Fatalf("stale update: %v", err)
	}
	ghost := domain.Invoice{ID: "nope", Amount: "1", Status: domain.StatusDraft}
	if _, err := r.Update(ctx, ghost); !errors.Is(err, domain.ErrNotFound) {
		t.Fatalf("update missing: %v", err)
	}
	got, err := r.Get(ctx, "x")
	if err != nil || got != out {
		t.Fatalf("get: %+v, %v (want %+v)", got, err, out)
	}
}

// ---- a minimal database/sql driver that interprets the adapter's three
// statements over a map. It checks the adapter's argument order and its
// RowsAffected / ErrNoRows handling; it does NOT prove the SQL text runs on
// Postgres (that is the integration lane's job, see README of this overlay).

type fakeDB struct {
	mu   sync.Mutex
	rows map[string][4]driver.Value
}
type fakeConn struct{ db *fakeDB }
type fakeStmt struct {
	db *fakeDB
	q  string
}

func openFakeDB(t *testing.T) *sql.DB {
	t.Helper()
	d := &fakeDB{rows: map[string][4]driver.Value{}}
	c := &fakeConn{db: d}
	db := sql.OpenDB(connector{c})
	t.Cleanup(func() { _ = db.Close() })
	return db
}

type connector struct{ c *fakeConn }

func (k connector) Connect(context.Context) (driver.Conn, error) { return k.c, nil }
func (k connector) Driver() driver.Driver                        { return nil }

func (c *fakeConn) Prepare(q string) (driver.Stmt, error) { return &fakeStmt{c.db, q}, nil }
func (c *fakeConn) Close() error                          { return nil }
func (c *fakeConn) Begin() (driver.Tx, error)             { return nil, errors.New("no tx") }
func (s *fakeStmt) Close() error                          { return nil }
func (s *fakeStmt) NumInput() int                         { return -1 }

func (s *fakeStmt) Exec(a []driver.Value) (driver.Result, error) {
	s.db.mu.Lock()
	defer s.db.mu.Unlock()
	switch s.q {
	case qInsert:
		id := a[0].(string)
		if _, ok := s.db.rows[id]; ok {
			return driver.RowsAffected(0), nil
		}
		s.db.rows[id] = [4]driver.Value{id, a[1], a[2], int64(0)}
		return driver.RowsAffected(1), nil
	case qUpdate:
		id := a[0].(string)
		cur, ok := s.db.rows[id]
		if !ok || cur[3].(int64) != a[3].(int64) {
			return driver.RowsAffected(0), nil
		}
		s.db.rows[id] = [4]driver.Value{id, a[1], a[2], cur[3].(int64) + 1}
		return driver.RowsAffected(1), nil
	}
	return nil, errors.New("unexpected exec: " + s.q)
}

func (s *fakeStmt) Query(a []driver.Value) (driver.Rows, error) {
	s.db.mu.Lock()
	defer s.db.mu.Unlock()
	if s.q != qGet {
		return nil, errors.New("unexpected query: " + s.q)
	}
	r := &fakeRows{}
	if row, ok := s.db.rows[a[0].(string)]; ok {
		r.data = [][4]driver.Value{row}
	}
	return r, nil
}

type fakeRows struct {
	data [][4]driver.Value
	i    int
}

func (r *fakeRows) Columns() []string { return []string{"id", "amount", "status", "version"} }
func (r *fakeRows) Close() error      { return nil }
func (r *fakeRows) Next(dest []driver.Value) error {
	if r.i >= len(r.data) {
		return io.EOF
	}
	copy(dest, r.data[r.i][:])
	r.i++
	return nil
}
