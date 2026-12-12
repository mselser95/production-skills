package app_test

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

// fixtureOp is regressions/<slug>/ops.json's per-entry shape: one call into
// the REAL write path (app.Service -> repository port -> fake), with the
// outcome the call must have.
type fixtureOp struct {
	Op     string `json:"op"` // create | move
	ID     string `json:"id"`
	Amount string `json:"amount"`
	To     string `json:"to"`
	Expect string `json:"expect"` // ok | already_exists | illegal_transition | not_found
	Note   string `json:"note"`
}

// provenance: derived
// verifies: recovery/replay (tier-policy: CRUD flavour of the regressions/
// corpus -- there is no log to replay, so the corpus is a recorded SEQUENCE
// OF WRITES driven through the real path app.Service -> InvoiceRepository,
// asserting each call's outcome and the final stored rows)
//
// Discovers every regressions/<yyyy-mm-dd>-<slug>/ directory automatically
// and fails if none is found, so the corpus cannot shrink to zero.
func TestReplayCorpus(t *testing.T) {
	root := regressionsRoot(t)
	entries, err := os.ReadDir(root)
	if err != nil {
		t.Fatalf("read %s: %v", root, err)
	}
	found := 0
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		found++
		dir := filepath.Join(root, e.Name())
		t.Run(e.Name(), func(t *testing.T) { runFixture(t, dir) })
	}
	if found == 0 {
		t.Fatalf("no fixture directories under %s -- the replay corpus has shrunk to zero", root)
	}
}

func runFixture(t *testing.T, dir string) {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(dir, "ops.json"))
	if err != nil {
		t.Fatal(err)
	}
	var ops []fixtureOp
	if err := json.Unmarshal(raw, &ops); err != nil || len(ops) == 0 {
		t.Fatalf("ops.json: %v (%d ops)", err, len(ops))
	}
	repo := invoicerepo.NewMemory()
	svc, err := app.NewService(repo)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	for i, op := range ops {
		var callErr error
		switch op.Op {
		case "create":
			_, callErr = svc.CreateInvoice(ctx, op.ID, op.Amount)
		case "move":
			_, callErr = svc.MoveInvoice(ctx, op.ID, domain.Status(op.To))
		default:
			t.Fatalf("step %d: unknown op %q", i, op.Op)
		}
		if got := outcome(callErr); got != op.Expect {
			t.Fatalf("step %d (%s): outcome %q (%v), want %q", i, op.Note, got, callErr, op.Expect)
		}
	}
	for id, want := range expectedFinal(t, filepath.Join(dir, "fixture.yaml")) {
		got, err := svc.GetInvoice(ctx, id)
		if err != nil || string(got.Status)+"@"+got.Amount != want {
			t.Fatalf("final %s = %+v (%v), want %s", id, got, err, want)
		}
	}
}

func outcome(err error) string {
	switch {
	case err == nil:
		return "ok"
	case errors.Is(err, domain.ErrAlreadyExists):
		return "already_exists"
	case errors.Is(err, domain.ErrIllegalTransition):
		return "illegal_transition"
	case errors.Is(err, domain.ErrNotFound):
		return "not_found"
	}
	return "other: " + err.Error()
}

// expectedFinal scans fixture.yaml lines `expect_final_<id>: "<status>@<amount>"`
// (no YAML dependency, same discipline as the event-sourced harness).
func expectedFinal(t *testing.T, path string) map[string]string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, line := range strings.Split(string(data), "\n") {
		if rest, ok := strings.CutPrefix(strings.TrimSpace(line), "expect_final_"); ok {
			k, v, _ := strings.Cut(rest, ":")
			out[k] = strings.Trim(strings.TrimSpace(v), `"`)
		}
	}
	if len(out) == 0 {
		t.Fatalf("%s has no expect_final_<id>: line", path)
	}
	return out
}

func regressionsRoot(t *testing.T) string {
	t.Helper()
	_, f, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot locate this test file")
	}
	return filepath.Clean(filepath.Join(filepath.Dir(f), "..", "..", "regressions"))
}
