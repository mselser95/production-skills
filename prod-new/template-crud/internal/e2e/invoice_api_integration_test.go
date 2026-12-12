//go:build integration

// Package e2e (CRUD example) drives the invoice HTTP API over a REAL TCP
// listener against a REAL Postgres (INTEGRATION_PG_DSN; unset FAILS, never
// skips). `make e2e` runs it.
package e2e

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"

	_ "github.com/jackc/pgx/v5/stdlib"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/in/invoicehttp"
	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
)

type inv struct {
	ID      string `json:"id"`
	Amount  string `json:"amount"`
	Status  string `json:"status"`
	Version int64  `json:"version"`
}

func openPG(t *testing.T) *sql.DB {
	t.Helper()
	dsn := os.Getenv("INTEGRATION_PG_DSN")
	if dsn == "" {
		t.Fatal("INTEGRATION_PG_DSN is unset: the e2e lane needs a real Postgres")
	}
	db, err := sql.Open("pgx", dsn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	ddl, err := os.ReadFile("../../migrations/001_invoices.sql")
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, string(ddl)); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `TRUNCATE invoices`); err != nil {
		t.Fatal(err)
	}
	return db
}

func call(t *testing.T, base, method, path, body string, out *inv) int {
	t.Helper()
	req, err := http.NewRequest(method, base+path, bytes.NewBufferString(body))
	if err != nil {
		t.Fatal(err)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = resp.Body.Close() }()
	if out != nil && resp.StatusCode < 300 {
		if err := json.NewDecoder(resp.Body).Decode(out); err != nil {
			t.Fatal(err)
		}
	}
	return resp.StatusCode
}

// provenance: derived
// verifies: the invoice API end to end over real TCP and real Postgres: create,
// read, legal transitions persist (version increments, row visible to a second
// service built over a fresh pool = survives a "restart"), illegal and
// duplicate writes are refused with no row change
func TestInvoiceAPI_RealPostgresAndRealTCP_LifecycleSurvivesARestart(t *testing.T) {
	db := openPG(t)
	build := func(db *sql.DB) *httptest.Server {
		svc, err := app.NewService(invoicerepo.NewSQL(db))
		if err != nil {
			t.Fatal(err)
		}
		return httptest.NewServer(invoicehttp.New(svc))
	}
	srv := build(db)
	var got inv
	if c := call(t, srv.URL, "POST", "/invoices", `{"id":"inv-1","amount":"12.50"}`, &got); c != 201 || got.Status != "draft" || got.Version != 0 {
		t.Fatalf("create = %d %+v", c, got)
	}
	if c := call(t, srv.URL, "POST", "/invoices", `{"id":"inv-1","amount":"99"}`, nil); c != 409 {
		t.Fatalf("duplicate create = %d, want 409", c)
	}
	if c := call(t, srv.URL, "POST", "/invoices/inv-1/status", `{"status":"paid"}`, nil); c != 422 {
		t.Fatalf("draft->paid = %d, want 422", c)
	}
	if c := call(t, srv.URL, "POST", "/invoices/inv-1/status", `{"status":"issued"}`, &got); c != 200 || got.Status != "issued" || got.Version != 1 {
		t.Fatalf("issue = %d %+v", c, got)
	}
	if c := call(t, srv.URL, "POST", "/invoices/inv-1/status", `{"status":"paid"}`, &got); c != 200 || got.Version != 2 {
		t.Fatalf("pay = %d %+v", c, got)
	}
	if c := call(t, srv.URL, "POST", "/invoices/inv-1/status", `{"status":"void"}`, nil); c != 422 {
		t.Fatalf("paid->void = %d, want 422 (terminal)", c)
	}
	srv.Close()

	// "restart": a new server over a new pool; the state is whatever Postgres holds.
	db2, err := sql.Open("pgx", os.Getenv("INTEGRATION_PG_DSN"))
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = db2.Close() }()
	srv2 := build(db2)
	defer srv2.Close()
	if c := call(t, srv2.URL, "GET", "/invoices/inv-1", "", &got); c != 200 || got != (inv{ID: "inv-1", Amount: "12.50", Status: "paid", Version: 2}) {
		t.Fatalf("after restart = %d %+v", c, got)
	}
	if c := call(t, srv2.URL, "GET", "/invoices/nope", "", nil); c != 404 {
		t.Fatalf("missing = %d, want 404", c)
	}
	var n int
	if err := db2.QueryRow(`SELECT count(*) FROM invoices`).Scan(&n); err != nil || n != 1 {
		t.Fatalf("rows = %d, %v; want exactly 1 (refused writes left no row)", n, err)
	}
}
