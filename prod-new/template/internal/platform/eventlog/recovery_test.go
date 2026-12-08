package eventlog

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

// journal writes the given lines (one JSON record each) as an event log and
// returns its path. Hand-written, because the live path (Ledger -> Append)
// can never produce a corrupt entry: every control below is INJECTED.
func journal(t *testing.T, lines ...string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "eventlog.jsonl")
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatalf("write journal: %v", err)
	}
	return path
}

func ev(id, typ, amount string) string {
	return `{"schema_version":3,"kind":"event","id":"` + id + `","type":"` + typ + `","amount":"` + amount + `"}`
}

// wantRefused asserts a recovery failed with a *RecoveryError at index/id, its
// message carries both and NONE of the secrets, and no partial state came back.
func wantRefused(t *testing.T, path string, index int, id string, fault Fault, secrets ...string) {
	t.Helper()
	state, stats, err := Recover(path)
	var re *RecoveryError
	if !errors.As(err, &re) {
		t.Fatalf("Recover err = %v (state %+v), want a *RecoveryError", err, state)
	}
	if re.Index != index || re.ID != id || re.Fault != fault {
		t.Fatalf("RecoveryError = %+v, want index %d id %q fault %q", re, index, id, fault)
	}
	msg := err.Error()
	if strings.ContainsAny(msg, "\r\n") || !strings.Contains(msg, "entry "+strconv.Itoa(index)) || !strings.Contains(msg, id) {
		t.Fatalf("message %q must be ONE line naming entry %d and id %q", msg, index, id)
	}
	for _, s := range secrets {
		if strings.Contains(msg, s) {
			t.Fatalf("message %q leaks %q", msg, s)
		}
	}
	if len(state.Applied) != 0 || state.Balance != "" || state.Version != 0 || stats.EventsReplayed != 0 {
		t.Fatalf("a failed recovery must return no partial state, got %+v %+v", state, stats)
	}
}

// provenance: derived
// verifies: a REFUSED entry (a withdrawal the balance cannot cover) fails recovery
// naming index and id and never the amount, where it used to be skipped and
// counted as replayed.
func TestRecover_RefusedEntryFailsRecovery(t *testing.T) {
	t.Parallel()
	path := journal(t, ev("a", "deposited", "5"), ev("b", "withdrawn", "987654.321"))
	wantRefused(t, path, 1, "b", FaultRefused, "987654")
}

// provenance: derived
// verifies: a MALFORMED amount fails recovery by index and id, never the amount.
func TestRecover_MalformedAmountFailsRecovery(t *testing.T) {
	t.Parallel()
	path := journal(t, ev("a", "deposited", "5"), ev("c-9", "deposited", "12x3456"))
	wantRefused(t, path, 1, "c-9", FaultMalformed, "12x3456")
}

// provenance: derived
// verifies: an UNKNOWN event kind is an error -- there is no default branch that
// swallows it.
func TestRecover_UnknownKindFailsRecovery(t *testing.T) {
	t.Parallel()
	path := journal(t, ev("a", "deposited", "5"), ev("b", "deposited", "7"), ev("c-9", "transferred", "987654321"))
	wantRefused(t, path, 2, "c-9", FaultMalformed, "987654321")
}

// provenance: derived
// verifies: a DUPLICATE id fails recovery whether or not the content differs
// (same content, and a different amount under the same id).
func TestRecover_DuplicateIDFailsRecovery(t *testing.T) {
	t.Parallel()
	same := journal(t, ev("a", "deposited", "5"), ev("a", "deposited", "5"))
	wantRefused(t, same, 1, "a", FaultRepeated)
	different := journal(t, ev("a", "deposited", "5"), ev("a", "deposited", "777777"))
	wantRefused(t, different, 1, "a", FaultRepeated, "777777")
}

// provenance: derived
// verifies: a duplicate of an id that a SNAPSHOT already holds is corruption in
// the tail too (the applied-id set is unbounded, nothing is trimmed).
func TestRecover_TailRepeatingASnapshottedIDFailsRecovery(t *testing.T) {
	t.Parallel()
	snap := `{"schema_version":3,"kind":"snapshot","state":{"Balance":"5","Applied":{"a":true},"Version":1}}`
	path := journal(t, ev("a", "deposited", "5"), snap, ev("a", "deposited", "5"))
	wantRefused(t, path, 2, "a", FaultRepeated)
}

// provenance: derived
// verifies: EVERY entry is replayed -- the count equals the log's, and the
// state is the fold of all of them (the old fold counted skipped entries too).
func TestRecover_EveryEntryIsReplayed(t *testing.T) {
	t.Parallel()
	path := journal(t, ev("a", "deposited", "10"), ev("b", "withdrawn", "3"), ev("c", "deposited", "5.5"))
	state, stats, err := Recover(path)
	if err != nil {
		t.Fatalf("Recover: %v", err)
	}
	if stats.EventsReplayed != 3 || state.Version != 3 || len(state.Applied) != 3 || state.Balance != "12.50000000" {
		t.Fatalf("state %+v stats %+v, want all 3 entries applied, balance 12.50000000", state, stats)
	}
}

// provenance: derived
// verifies: an id that is not valid text still yields ONE line (quoted, bounded).
func TestRecoveryError_IDIsQuotedAndBounded(t *testing.T) {
	t.Parallel()
	e := &RecoveryError{Index: 4, ID: "evil\nsecond line " + strings.Repeat("x", 500), Fault: FaultMalformed}
	msg := e.Error()
	if strings.ContainsAny(msg, "\r\n") || len(msg) > 300 || !strings.Contains(msg, "entry 4") {
		t.Fatalf("message %q (len %d) must be one bounded line", msg, len(msg))
	}
}

// provenance: derived
// verifies: the admission check is an ALLOW-LIST: an effect type recovery has
// never heard of, and an empty/multiple effect list, are faults, not accepted.
type strangeEffect struct{ domain.EffectDeposited }

func TestAdmissionFault_IsAnAllowList(t *testing.T) {
	t.Parallel()
	ok := []domain.Effect{domain.EffectDeposited{EventID: "a"}}
	if f := admissionFault(ok); f != "" {
		t.Fatalf("a single deposit is admitted, got fault %q", f)
	}
	for name, effects := range map[string][]domain.Effect{
		"none":     nil,
		"two":      {domain.EffectDeposited{}, domain.EffectWithdrawn{}},
		"unlisted": {strangeEffect{}},
	} {
		if admissionFault(effects) != FaultUnknown {
			t.Errorf("%s: want FaultUnknown, got %q", name, admissionFault(effects))
		}
	}
	if CheckAdmitted(3, domain.Event{ID: "z"}, nil) == nil {
		t.Fatal("CheckAdmitted must refuse an entry with no admitted effect")
	}
	if CheckAdmitted(3, domain.Event{ID: "z"}, ok) != nil {
		t.Fatal("CheckAdmitted must accept a single deposit")
	}
}

// provenance: derived
// verifies: recovery runs ONCE. The precondition is checked before the log is
// read: a second call is refused whether the first succeeded or failed, is not
// retried after a failure, and does not disturb the first outcome.
func TestRecovery_RunsOnceAndNeverRetries(t *testing.T) {
	t.Parallel()
	good := journal(t, ev("a", "deposited", "5"))
	var r Recovery
	if _, _, err := r.Run(good); err != nil || !r.Ready() {
		t.Fatalf("first Run err=%v ready=%v, want success", err, r.Ready())
	}
	if _, _, err := r.Run(good); !errors.Is(err, ErrRecoveryAlreadyRan) {
		t.Fatalf("second Run err = %v, want ErrRecoveryAlreadyRan", err)
	}
	if !r.Ready() {
		t.Fatal("a refused second call must not disturb a good recovery")
	}

	var f Recovery
	if _, _, err := f.Run(journal(t, ev("a", "withdrawn", "5"))); err == nil || f.Ready() {
		t.Fatalf("a corrupt journal: err=%v ready=%v, want failure and not ready", err, f.Ready())
	}
	// "retry" against a journal that would now succeed: still refused, still not ready.
	if _, _, err := f.Run(good); !errors.Is(err, ErrRecoveryAlreadyRan) || f.Ready() {
		t.Fatalf("a failed recovery is never retried: err=%v ready=%v", err, f.Ready())
	}
}

// provenance: derived
// verifies: Ready is a POSITIVE guard -- false for a nil Recovery, a Recovery
// that never ran, and one whose log cannot be read.
func TestRecovery_ReadyIsPositive(t *testing.T) {
	t.Parallel()
	var nilRecovery *Recovery
	if nilRecovery.Ready() {
		t.Fatal("a nil Recovery must not be ready")
	}
	var fresh Recovery
	if fresh.Ready() {
		t.Fatal("a Recovery that never ran must not be ready")
	}
	var bad Recovery
	if _, _, err := bad.Run(journal(t, `{"schema_version":3,"kind":"event"`)); err == nil || bad.Ready() {
		t.Fatalf("an undecodable journal: err=%v ready=%v, want failure and not ready", err, bad.Ready())
	}
}

// provenance: derived
// verifies: a failure is wrapped as ONE stderr line starting "recovery refused: "
// with the entry's index and id and no amount; the cause is still reachable.
func TestRecovery_FailureIsOneRefusedLineWithTheCauseReachable(t *testing.T) {
	t.Parallel()
	var r Recovery
	_, _, err := r.Run(journal(t, ev("a", "deposited", "5"), ev("c-9", "transferred", "987654321")))
	var refused *RecoveryRefusedError
	var re *RecoveryError
	if !errors.As(err, &refused) || !errors.As(err, &re) {
		t.Fatalf("err = %v, want RecoveryRefusedError wrapping RecoveryError", err)
	}
	msg := err.Error()
	if !strings.HasPrefix(msg, "recovery refused: ") || strings.ContainsAny(msg, "\r\n") ||
		!strings.Contains(msg, "entry 1") || !strings.Contains(msg, "c-9") || strings.Contains(msg, "987654321") {
		t.Fatalf("message %q", msg)
	}
}

// provenance: derived
// verifies: concurrent Run calls recover exactly once (-race clean).
func TestRecovery_ConcurrentRunsRecoverOnce(t *testing.T) {
	t.Parallel()
	path := journal(t, ev("a", "deposited", "5"))
	var r Recovery
	var wg sync.WaitGroup
	var mu sync.Mutex
	succeeded := 0
	for i := 0; i < 16; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, _, err := r.Run(path); err == nil {
				mu.Lock()
				succeeded++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if succeeded != 1 || !r.Ready() {
		t.Fatalf("%d of 16 concurrent Runs succeeded (ready=%v), want exactly 1", succeeded, r.Ready())
	}
}
