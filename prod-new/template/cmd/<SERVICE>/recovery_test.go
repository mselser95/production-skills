package main

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/domain"
	"github.com/<OWNER>/<SERVICE>/internal/platform/eventlog"
)

// provenance: derived
// verifies: a refused recovery has its OWN exit code, distinct from clean (0)
// and failed-to-start (1), and so does the positive guard in run().
func TestExitCodeFor_RefusedRecoveryIsDistinct(t *testing.T) {
	t.Parallel()
	refused := fmt.Errorf("boot: %w", &eventlog.RecoveryRefusedError{Cause: &eventlog.RecoveryError{Index: 2, ID: "c-9", Fault: eventlog.FaultMalformed}})
	if got := exitCodeFor(refused); got != exitRecoveryRefused {
		t.Fatalf("exitCodeFor(refused) = %d, want %d", got, exitRecoveryRefused)
	}
	if got := exitCodeFor(errRecoveryNotReady); got != exitRecoveryRefused {
		t.Fatalf("exitCodeFor(not ready) = %d, want %d", got, exitRecoveryRefused)
	}
	if got := exitCodeFor(errors.New("listen tcp: address in use")); got != exitFailedToStart {
		t.Fatalf("exitCodeFor(other) = %d, want %d", got, exitFailedToStart)
	}
	if exitRecoveryRefused == 0 || exitRecoveryRefused == exitFailedToStart {
		t.Fatalf("exitRecoveryRefused = %d must differ from 0 and %d", exitRecoveryRefused, exitFailedToStart)
	}
}

type recordingOutbox struct{ journaled []string }

func (recordingOutbox) KnowsIdentity(string) bool { return false }
func (o *recordingOutbox) JournalDerived(identity string, _ domain.Effect) (string, error) {
	o.journaled = append(o.journaled, identity)
	return identity, nil
}

// provenance: derived
// verifies: the boot-time outbox rebuild is the second fold of the log and
// refuses the same corruption recovery does (a withdrawal the rules refuse),
// as a RecoveryRefusedError naming index and id, rather than skipping it.
func TestRebuildOutboxFromLog_RefusesACorruptEntry(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "eventlog.jsonl")
	data := `{"schema_version":3,"kind":"event","id":"a","type":"deposited","amount":"5"}` + "\n" +
		`{"schema_version":3,"kind":"event","id":"b-7","type":"withdrawn","amount":"987654.321"}` + "\n"
	if err := os.WriteFile(path, []byte(data), 0o600); err != nil {
		t.Fatal(err)
	}
	outbox := &recordingOutbox{}
	_, err := rebuildOutboxFromLog(path, outbox)
	var refused *eventlog.RecoveryRefusedError
	if !errors.As(err, &refused) || exitCodeFor(err) != exitRecoveryRefused {
		t.Fatalf("err = %v, want a RecoveryRefusedError (exit %d)", err, exitRecoveryRefused)
	}
	if msg := err.Error(); !strings.Contains(msg, "entry 1") || !strings.Contains(msg, "b-7") || strings.Contains(msg, "987654") {
		t.Fatalf("message %q must name entry 1 and b-7 and no amount", msg)
	}
}

// asMain makes the test binary stand in for the service binary: re-executed
// with SVC_TEST_AS_MAIN=1 it runs the REAL main(), exit code and stderr and all.
func TestMain(m *testing.M) {
	if os.Getenv("SVC_TEST_AS_MAIN") == "1" {
		main()
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func runMain(t *testing.T, eventLog string) (code int, stderr string, dir string) {
	t.Helper()
	dir = t.TempDir()
	cmd := exec.Command(os.Args[0])
	cmd.Env = append(os.Environ(),
		"SVC_TEST_AS_MAIN=1",
		"EVENTLOG_PATH="+eventLog,
		"OUTBOX_LOG_PATH="+filepath.Join(dir, "outbox.jsonl"),
		"CHECKPOINT_PATH="+filepath.Join(dir, "checkpoints.json"),
		"HEALTH_PORT=0",
	)
	var errBuf bytes.Buffer
	cmd.Stderr = &errBuf
	err := cmd.Run()
	var ee *exec.ExitError
	switch {
	case err == nil:
		code = 0
	case errors.As(err, &ee):
		code = ee.ExitCode()
	default:
		t.Fatalf("run: %v", err)
	}
	return code, errBuf.String(), dir
}

// provenance: derived
// verifies: through the REAL main(): a corrupt journal ends the process with
// the distinct exit code and exactly ONE stderr line naming entry and id and
// no amount, and nothing was served (no outbox/checkpoint file was even
// created, so boot stopped before any state change past recovery).
func TestMain_RefusedRecoveryExitsDistinctWithOneStderrLine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "eventlog.jsonl")
	data := `{"schema_version":3,"kind":"event","id":"a","type":"deposited","amount":"5"}` + "\n" +
		`{"schema_version":3,"kind":"event","id":"c-9","type":"transferred","amount":"987654321"}` + "\n"
	if err := os.WriteFile(path, []byte(data), 0o600); err != nil {
		t.Fatal(err)
	}
	code, stderr, dir := runMain(t, path)
	if code != exitRecoveryRefused {
		t.Fatalf("exit code = %d, want %d; stderr: %q", code, exitRecoveryRefused, stderr)
	}
	if strings.Count(stderr, "\n") != 1 || !strings.HasSuffix(stderr, "\n") ||
		!strings.HasPrefix(stderr, "recovery refused: ") ||
		!strings.Contains(stderr, "entry 1") || !strings.Contains(stderr, "c-9") || strings.Contains(stderr, "987654321") {
		t.Fatalf("stderr must be ONE recovery-refused line naming entry 1 and c-9 and no amount, got %q", stderr)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 0 {
		t.Fatalf("a refused recovery must stop before the outbox/checkpoints are touched, found %d file(s) in %s", len(entries), dir)
	}
}
