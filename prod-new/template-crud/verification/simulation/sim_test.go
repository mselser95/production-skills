// Package simulation (CRUD example): deterministic seeded random-operation runs
// of the REAL Service over the in-memory repository, checked step by step
// against an independent model. There is no event log here, so the equivalent
// of a fault schedule is a seeded operation schedule that includes duplicate
// creates, illegal transitions, unknown ids and stale (conflicting) updates.
// Same seed, same run: TestSimulation_SeedReproduces proves it.
package simulation

import (
	"context"
	"errors"
	"fmt"
	"math/rand"
	"os"
	"strconv"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

// modelLegal is the model's own statement of the lifecycle, deliberately NOT
// read from domain's table.
var modelLegal = map[string][]string{
	"draft":  {"issued", "void"},
	"issued": {"paid", "void"},
}

func legal(from, to string) bool {
	for _, a := range modelLegal[from] {
		if a == to {
			return true
		}
	}
	return false
}

type mrow struct {
	amount, status string
	version        int64
}

// run executes n operations from seed and returns a trace digest.
func run(t *testing.T, seed int64, n int) string {
	t.Helper()
	ctx := context.Background()
	repo := invoicerepo.NewMemory()
	svc, err := app.NewService(repo)
	if err != nil {
		t.Fatal(err)
	}
	rng := rand.New(rand.NewSource(seed))
	model := map[string]*mrow{}
	ids := []string{"a", "b", "c", "d", "e", "f", "g", "h"}
	amounts := []string{"0", "1", "12.5", "0.00000001", "-1", "1e3", "", "1.123456789"}
	statuses := []string{"draft", "issued", "paid", "void", "bogus"}
	trace := ""
	for i := 0; i < n; i++ {
		id := ids[rng.Intn(len(ids))]
		switch rng.Intn(4) {
		case 0: // create
			amt := amounts[rng.Intn(len(amounts))]
			_, err := svc.CreateInvoice(ctx, id, amt)
			_, exists := model[id]
			valid := domain.ValidateAmount(amt) == nil
			switch {
			case !valid:
				if err == nil {
					t.Fatalf("seed %d op %d: invalid amount %q accepted", seed, i, amt)
				}
			case exists:
				if !errors.Is(err, domain.ErrAlreadyExists) {
					t.Fatalf("seed %d op %d: duplicate create err = %v", seed, i, err)
				}
			default:
				if err != nil {
					t.Fatalf("seed %d op %d: create err = %v", seed, i, err)
				}
				model[id] = &mrow{amount: amt, status: "draft"}
			}
			trace += fmt.Sprintf("c%s%v;", id, err == nil)
		case 1: // move
			to := statuses[rng.Intn(len(statuses))]
			_, err := svc.MoveInvoice(ctx, id, domain.Status(to))
			m, ok := model[id]
			switch {
			case !ok:
				if !errors.Is(err, domain.ErrNotFound) {
					t.Fatalf("seed %d op %d: move missing err = %v", seed, i, err)
				}
			case !legal(m.status, to):
				if !errors.Is(err, domain.ErrIllegalTransition) {
					t.Fatalf("seed %d op %d: %s->%s err = %v, want illegal", seed, i, m.status, to, err)
				}
			default:
				if err != nil {
					t.Fatalf("seed %d op %d: legal %s->%s err = %v", seed, i, m.status, to, err)
				}
				m.status, m.version = to, m.version+1
			}
			trace += fmt.Sprintf("m%s%s%v;", id, to, err == nil)
		case 2: // stale update straight at the port: must conflict and change nothing
			m, ok := model[id]
			if !ok || m.version == 0 {
				continue
			}
			_, err := repo.Update(ctx, domain.Invoice{ID: id, Amount: m.amount, Status: domain.StatusVoid, Version: m.version - 1})
			if !errors.Is(err, domain.ErrConflict) {
				t.Fatalf("seed %d op %d: stale update err = %v, want conflict", seed, i, err)
			}
			trace += "s" + id + ";"
		case 3: // read and compare to the model
			got, err := svc.GetInvoice(ctx, id)
			m, ok := model[id]
			if !ok {
				if !errors.Is(err, domain.ErrNotFound) {
					t.Fatalf("seed %d op %d: get missing err = %v", seed, i, err)
				}
				continue
			}
			if err != nil || got.Amount != m.amount || string(got.Status) != m.status || got.Version != m.version {
				t.Fatalf("seed %d op %d: get %s = %+v, %v; model %+v", seed, i, id, got, err, *m)
			}
			trace += fmt.Sprintf("g%s%s%d;", id, got.Status, got.Version)
		}
	}
	// Final sweep: every row in the model equals the store; terminal rows stayed terminal.
	for id, m := range model {
		got, err := svc.GetInvoice(ctx, id)
		if err != nil || string(got.Status) != m.status || got.Version != m.version {
			t.Fatalf("seed %d final %s: %+v, %v; model %+v", seed, id, got, err, *m)
		}
	}
	return trace
}

func seeds() []int64 {
	if s := os.Getenv("SIM_SEED"); s != "" {
		v, err := strconv.ParseInt(s, 10, 64)
		if err == nil {
			return []int64{v}
		}
	}
	return []int64{1, 2, 3, 42, 1337, 20261212}
}

// provenance: derived
// verifies: for every seed, Service+Memory agree with the independent model on
// every create/move/stale-update/read, including refusals
func TestSimulation_SeededFaultSchedule(t *testing.T) {
	for _, s := range seeds() {
		if tr := run(t, s, 2000); tr == "" {
			t.Fatalf("seed %d produced an empty trace (vacuous run)", s)
		}
	}
}

// provenance: derived
// verifies: determinism: the same seed yields the identical trace
func TestSimulation_SeedReproduces(t *testing.T) {
	a, b := run(t, 7, 1500), run(t, 7, 1500)
	if a != b || a == run(t, 8, 1500) {
		t.Fatal("same seed must reproduce and different seeds must differ")
	}
}
