//go:build live

// The pgx driver against a real PostgreSQL: scripts/jobs-live.sh --drivers runs this with JOBS_DSN set. One `PASS name` / `FAIL name`
// line per case, the same names as jobs/py/tests/driver_live.py; the last line is `driver-lane(go): N FAIL (P PASS)`.
package pgx

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

var dsn = os.Getenv("JOBS_DSN")

func scalar(ctx context.Context, p *pgxpool.Pool, sql string, args ...any) string {
	var v any
	if err := p.QueryRow(ctx, sql, args...).Scan(&v); err != nil {
		return "ERR " + err.Error()
	}
	return fmt.Sprint(v)
}

// startWorkers runs n workers until the returned stop func is called (it waits for them to return).
func startWorkers(p *pgxpool.Pool, n int, mk func(i int) *Worker) (stop func()) {
	ctx, cancel := context.WithCancel(context.Background())
	var wg sync.WaitGroup
	for i := 0; i < n; i++ {
		w := mk(i)
		w.Pool = p
		wg.Add(1)
		go func() { defer wg.Done(); _ = w.Run(ctx) }()
	}
	return func() { cancel(); wg.Wait() }
}

func until(d time.Duration, f func() bool) bool {
	end := time.Now().Add(d)
	for time.Now().Before(end) {
		if f() {
			return true
		}
		time.Sleep(50 * time.Millisecond)
	}
	return f()
}

func TestChildWorker(t *testing.T) { // re-executed by the killed-worker case; a no-op in a normal run
	if os.Getenv("JOBS_CHILD") != "1" {
		t.Skip("child only")
	}
	ctx := context.Background()
	p, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	w := &Worker{Pool: p, Owner: "child", Queue: "drv-kill", LeaseMs: 2000, Handlers: map[string]Handler{
		"k": func(ctx context.Context, j Job) error {
			fmt.Printf("claimed %d\n", j.ID)
			select {} // hangs: the parent kills this process
		}}}
	_ = w.Run(ctx)
}

func TestDriverLane(t *testing.T) {
	if dsn == "" {
		t.Skip("JOBS_DSN is not set")
	}
	ctx := context.Background()
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal(err)
	}
	cfg.MaxConns = 40
	p, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	pass, fail := 0, 0
	eq := func(name, got, want string) {
		if got == want {
			pass++
			fmt.Println("PASS", name)
		} else {
			fail++
			fmt.Printf("FAIL %s (want %q got %q)\n", name, want, got)
		}
	}
	mustExec := func(sql string, args ...any) {
		if _, err := p.Exec(ctx, sql, args...); err != nil {
			t.Fatalf("%s: %v", sql, err)
		}
	}
	mustExec("CREATE SCHEMA drv")
	mustExec("CREATE TABLE drv.claims (job_id bigint, attempt int, worker text, PRIMARY KEY (job_id, attempt))")

	// 1-2. transactional enqueue: rollback leaves no job, commit leaves one
	tx, _ := p.Begin(ctx)
	_, err = Enqueue(ctx, tx, "a", map[string]any{"n": 1}, EnqueueOptions{Queue: "drv-tx"})
	_ = tx.Rollback(ctx)
	eq("driver-enqueue-rolled-back-leaves-no-job", scalar(ctx, p, "SELECT count(*) FROM jobs.job WHERE queue = 'drv-tx'")+fmt.Sprint(err), "0<nil>")
	tx, _ = p.Begin(ctx)
	id, err := Enqueue(ctx, tx, "b", map[string]any{"n": 2}, EnqueueOptions{Queue: "drv-tx"})
	_ = tx.Commit(ctx)
	eq("driver-enqueue-committed-leaves-one-job", scalar(ctx, p, "SELECT count(*) FROM jobs.job WHERE queue = 'drv-tx'")+fmt.Sprintf("/%v/%v", id != nil, err), "1/true/<nil>")

	// 3-4. bounded attempts and unique keys
	_, err = Enqueue(ctx, p, "a", nil, EnqueueOptions{Queue: "drv-bound", MaxAttempts: 51})
	eq("driver-max-attempts-out-of-range-refused", fmt.Sprint(err == ErrMaxAttempts), "true")
	key := "same"
	first, _ := Enqueue(ctx, p, "a", nil, EnqueueOptions{Queue: "drv-uniq", UniqueKey: &key})
	second, err2 := Enqueue(ctx, p, "a", nil, EnqueueOptions{Queue: "drv-uniq", UniqueKey: &key})
	eq("driver-unique-key-refuses-duplicate", fmt.Sprintf("%v/%v/%v", first != nil, second == nil, err2), "true/true/<nil>")

	// 5. N workers claim M jobs: each exactly once (the uniqueness record is drv.claims, PRIMARY KEY (job, attempt))
	const M = 200
	mustExec("SELECT count(jobs.enqueue('drv-conc', 'k', jsonb_build_object('n', g))) FROM generate_series(1, 200) g")
	var herr atomic.Int64
	h := func(owner string) Handler {
		return func(ctx context.Context, j Job) error {
			if _, err := p.Exec(ctx, "INSERT INTO drv.claims VALUES ($1, $2, $3)", j.ID, j.Attempt, owner); err != nil {
				herr.Add(1)
				return err
			}
			return nil
		}
	}
	stop := startWorkers(p, 8, func(i int) *Worker {
		o := fmt.Sprintf("w%d", i)
		return &Worker{Owner: o, Queue: "drv-conc", Handlers: map[string]Handler{"k": h(o)}, PollEvery: 200 * time.Millisecond}
	})
	until(40*time.Second, func() bool {
		return scalar(ctx, p, "SELECT count(*) FROM jobs.job WHERE queue = 'drv-conc' AND state = 'done'") == fmt.Sprint(M)
	})
	stop()
	eq("driver-concurrent-claims-exactly-once", scalar(ctx, p, "SELECT count(*) || '/' || count(DISTINCT job_id) || '/' || max(attempt) || '/' || (count(DISTINCT worker) > 1) FROM drv.claims")+fmt.Sprintf("/%d", herr.Load()), "200/200/1/true/0")
	eq("driver-concurrent-all-done", scalar(ctx, p, "SELECT count(*) FROM jobs.job WHERE queue = 'drv-conc' AND state = 'done' AND attempts = 1"), "200")

	// 6. a worker PROCESS killed mid-run: not re-delivered before its lease expires, re-delivered after
	mustExec("SELECT jobs.enqueue('drv-kill', 'k')")
	cmd := exec.Command(os.Args[0], "-test.run=^TestChildWorker$", "-test.v")
	cmd.Env = append(os.Environ(), "JOBS_CHILD=1")
	out, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	sc := bufio.NewScanner(out)
	claimed := false
	for sc.Scan() {
		if strings.HasPrefix(sc.Text(), "claimed ") {
			claimed = true
			break
		}
	}
	_ = cmd.Process.Kill()
	_ = cmd.Wait()
	killedAt := time.Now()
	eq("driver-killed-worker-held-the-job", fmt.Sprint(claimed), "true")
	var delivered atomic.Int64
	stop = startWorkers(p, 1, func(int) *Worker {
		return &Worker{Owner: "survivor", Queue: "drv-kill", LeaseMs: 30000, PollEvery: 200 * time.Millisecond, ReapEvery: 200 * time.Millisecond,
			Handlers: map[string]Handler{"k": func(ctx context.Context, j Job) error {
				delivered.Add(1)
				_, err := p.Exec(ctx, "INSERT INTO drv.claims VALUES ($1, $2, 'survivor')", j.ID, j.Attempt)
				return err
			}}}
	})
	time.Sleep(700 * time.Millisecond) // the killed worker's lease (2 s, last renewed up to 0.7 s before the kill) cannot have expired yet
	eq("driver-killed-job-not-redelivered-before-lease-expiry", fmt.Sprint(delivered.Load()), "0")
	ok := until(8*time.Second, func() bool { return delivered.Load() == 1 })
	late := time.Since(killedAt)
	until(3*time.Second, func() bool {
		return scalar(ctx, p, "SELECT state FROM jobs.job WHERE queue = 'drv-kill'") == "done"
	})
	stop()
	eq("driver-killed-job-redelivered-after-lease", fmt.Sprintf("%v/%v/%s", ok, late > 700*time.Millisecond, scalar(ctx, p, "SELECT state || attempts FROM jobs.job WHERE queue = 'drv-kill'")), "true/true/done2")

	// 7. a stale attempt cannot finish (the fence is owner AND attempt)
	mustExec("SELECT jobs.enqueue('drv-fence', 'k')")
	mustExec("SELECT id FROM jobs.claim('drv-fence', 'same', interval '1 second', 1)")
	time.Sleep(1300 * time.Millisecond)
	mustExec("SELECT count(*) FROM jobs.reap()")
	mustExec("SELECT id FROM jobs.claim('drv-fence', 'same', interval '30 seconds', 1)")
	eq("driver-stale-attempt-complete-refused", scalar(ctx, p, "SELECT jobs.complete(id, 'same', 1) FROM jobs.job WHERE queue = 'drv-fence'"), "false")
	eq("driver-current-attempt-completes", scalar(ctx, p, "SELECT jobs.complete(id, 'same', 2) FROM jobs.job WHERE queue = 'drv-fence'"), "true")

	// 8-9. max attempts -> dead (the worker's own backoff, shortened); a Permanent error -> dead at once
	mustExec("SELECT jobs.enqueue('drv-dead', 'k', '{}', now(), 0::smallint, 2)")
	mustExec("SELECT jobs.enqueue('drv-perm', 'p')")
	stop = startWorkers(p, 1, func(int) *Worker {
		return &Worker{Owner: "failer", Queue: "drv-dead", BackoffBaseMs: 2, BackoffCapMs: 10, PollEvery: 100 * time.Millisecond,
			Handlers: map[string]Handler{"k": func(ctx context.Context, j Job) error { return fmt.Errorf("boom %d", j.Attempt) }}}
	})
	until(10*time.Second, func() bool { return scalar(ctx, p, "SELECT state FROM jobs.job WHERE queue = 'drv-dead'") == "dead" })
	stop()
	eq("driver-max-attempts-dead", scalar(ctx, p, "SELECT state || '/' || attempts || '/' || last_error FROM jobs.job WHERE queue = 'drv-dead'"), "dead/2/boom 2")
	stop = startWorkers(p, 1, func(int) *Worker {
		return &Worker{Owner: "perm", Queue: "drv-perm", PollEvery: 100 * time.Millisecond,
			Handlers: map[string]Handler{"p": func(ctx context.Context, j Job) error { return Permanent(fmt.Errorf("bad input")) }}}
	})
	until(10*time.Second, func() bool { return scalar(ctx, p, "SELECT state FROM jobs.job WHERE queue = 'drv-perm'") == "dead" })
	stop()
	eq("driver-permanent-error-dead-at-once", scalar(ctx, p, "SELECT state || '/' || attempts FROM jobs.job WHERE queue = 'drv-perm'"), "dead/1")

	fmt.Printf("driver-lane(go): %d FAIL (%d PASS)\n", fail, pass)
	if fail > 0 {
		t.Fail()
	}
	_ = pgx.ErrNoRows
}
