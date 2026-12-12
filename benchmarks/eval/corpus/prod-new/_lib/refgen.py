#!/usr/bin/env python3
"""refgen.py '<options json>': print the answer document a correct run returns (a small, real,
standard-library-only Go repo born with every gate). Options: svc, tier, ui, headless,
ratified[], candidates[], summary. Used only by reference/solve.sh, never copied to a workdir."""
import json, sys

o = json.loads(sys.argv[1])
SVC = o["svc"]
MOD = "example.invalid/" + SVC
TIER = o.get("tier", "T1")
RAT = o.get("ratified", [])
CAND = o.get("candidates", [])
CAPS = o.get("classes", [["store", "source_of_truth"]])
UI, HEADLESS = o.get("ui", False), o.get("headless", False)
EVENTLOG = o.get("eventlog", False)
f = {}


def put(p, t):
    p = p.replace("@@SVC@@", SVC)
    f[p] = t.replace("@@MOD@@", MOD).replace("@@SVC@@", SVC)


put("go.mod", "module @@MOD@@\n\ngo 1.21\n")
put(".gitignore", ".env\nbin/\nweb/node_modules/\n")
put(".env.example", "# copy to .env (never committed) and fill in\nDATABASE_URL=\nPOSTGRES_PASSWORD=\n")
put("docker-compose.yml", "services:\n  db:\n    image: postgres:16\n    environment:\n      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set it in .env}\n    ports:\n      - \"5432:5432\"\n")
put("migrations/0001_init.sql", "CREATE TABLE records (\n  id text PRIMARY KEY,\n  body text NOT NULL,\n  created_at timestamptz NOT NULL\n);\n")
put("README.md", "# @@SVC@@\n\nBorn with the gates. Run `make check-fast` first, `make verify` before a PR.\n")
put("AGENTS.md", "# AGENTS\n\nEvery request routes spec -> implement -> review and is validated against production.yaml.\nNever edit verification/ratified/, registries or CI to make a gate pass.\n")
put("CODEOWNERS", "* @platform-owners\nverification/ratified/ @platform-owners\n")
put("docs/RUNBOOK.md", "# Runbook\n\n## Restart\nRoll the deployment; state lives in Postgres.\n\n## Rollback\nRedeploy the previous image tag.\n")
put("docs/SLO.md", "# SLOs\n\nEvery objective below is proposed until the owner ratifies it.\n\n- Availability SLI: ratio of non-5xx responses. **Proposed objective:** 99.5 percent.\n")
put("observability/alerts.md", "# Alerts\n\nsvc_errors_total rate above zero for 5 minutes pages the owner.\n")
put("observability/spans.yaml", "spans:\n  - name: app.create\n    attributes: [correlation_id, build_rev]\n")
put("observability/emitted-metrics.yaml", "metrics:\n  - name: svc_build_info\n    type: gauge\n  - name: svc_requests_total\n    type: counter\n  - name: svc_errors_total\n    type: counter\n")
for n in ("flags", "waivers", "quarantine", "contract-debt"):
    put("registries/%s.yaml" % n, "# every entry carries an owner and an expires date; expiry reddens check-registries\nentries: []\n")
put("scripts/check-registries.sh", r'''#!/usr/bin/env bash
set -uo pipefail
today=$(date -u +%F)
bad=0
for f in registries/*.yaml; do
  while read -r d; do
    d=${d%%#*}; d=${d// /}
    if [[ "$d" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
      if [[ "$d" < "$today" ]]; then echo "EXPIRED in $f: $d"; bad=1; fi
    elif [[ "$d" != never ]]; then echo "bad expires in $f: $d"; bad=1; fi
  done < <(sed -n 's/^[[:space:]-]*expires:[[:space:]]*//p' "$f")
done
exit $bad
''')
put("scripts/verify-standard.sh", r'''#!/usr/bin/env bash
set -uo pipefail
fail=0
for p in production.yaml AGENTS.md CODEOWNERS registries/waivers.yaml observability/spans.yaml observability/emitted-metrics.yaml docs/RUNBOOK.md; do
  [[ -f "$p" ]] || { echo "FAIL missing $p"; fail=1; }
done
echo "FAIL $fail"
exit $fail
''')
put("Makefile", """.PHONY: check-fast verify verify-standard check-registries architecture lint race fuzz e2e bench test-advisory%s

check-fast:
	$(MAKE) check-registries
	go build ./...
	go vet ./...
	go test -count=1 ./...
	$(MAKE) architecture

verify: check-fast lint race fuzz e2e verify-standard

verify-standard:
	bash scripts/verify-standard.sh

check-registries:
	bash scripts/check-registries.sh

architecture:
	go test -count=1 ./internal/architecture

lint:
	go vet ./...
	test -z "$$(gofmt -l .)"

race:
	CGO_ENABLED=1 go test -race -count=1 ./...

fuzz:
	go test -run '^$$' -fuzz FuzzValidate -fuzztime 10s ./internal/domain

e2e:
	go test -count=1 ./internal/e2e

bench:
	go test -run '^$$' -bench . ./internal/domain

test-advisory:
	go test -count=1 -tags candidate ./...
%s""" % (" web-test" if UI else "", "\nweb-test:\n\tcd web && npm ci && npm test\n" if UI else ""))

ci_web = """  web:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: npm ci && npm test
        working-directory: web
""" if UI else ""
put(".github/workflows/pr.yaml", """name: pr
on:
  pull_request:
  push:
    branches: [main]
jobs:
  fast:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with:
          go-version: stable
      - run: make check-fast
  full:
    needs: fast
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with:
          go-version: stable
      - run: make verify
""" + ci_web)
put(".github/workflows/nightly.yaml", """name: nightly
on:
  schedule:
    - cron: "17 3 * * *"
jobs:
  trend:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with:
          go-version: stable
      - run: make bench
      - run: make test-advisory
""")

# ---- Go
put("internal/domain/record.go", """package domain

import "errors"

// ErrEmpty is returned for a record with no body.
var ErrEmpty = errors.New("empty body")

// Record is the core value.
type Record struct {
	ID   string
	Body string
}

// Validate is pure: no clock, no I/O.
func Validate(r Record) error {
	if r.Body == "" {
		return ErrEmpty
	}
	return nil
}
""")
put("internal/domain/record_test.go", """package domain

import "testing"

func TestValidate(t *testing.T) {
	if Validate(Record{ID: "a", Body: "x"}) != nil {
		t.Fatal("valid record refused")
	}
	if Validate(Record{ID: "a"}) != ErrEmpty {
		t.Fatal("empty body accepted")
	}
}

func FuzzValidate(f *testing.F) {
	f.Add("a", "b")
	f.Fuzz(func(t *testing.T, id, body string) {
		err := Validate(Record{ID: id, Body: body})
		if (body == "") != (err != nil) {
			t.Fatalf("body %q gave %v", body, err)
		}
	})
}

func BenchmarkValidate(b *testing.B) {
	for i := 0; i < b.N; i++ {
		_ = Validate(Record{ID: "a", Body: "x"})
	}
}
""")
if EVENTLOG:
    put("migrations/0002_events.sql", "CREATE TABLE events (\n  stream_id text NOT NULL,\n  version int NOT NULL,\n  kind text NOT NULL,\n  payload text NOT NULL,\n  PRIMARY KEY (stream_id, version)\n);\n")
    put("internal/domain/events.go", """package domain

// Event is one appended fact; the log is the source of truth and state is a fold over it.
type Event struct {
	Stream  string
	Version int
	Kind    string
	Amount  int
}

// State is rebuilt only by Replay.
type State struct {
	Version int
	Total   int
}

// Apply folds one event into the state: pure, no clock, no I/O.
func Apply(s State, e Event) State {
	return State{Version: e.Version, Total: s.Total + e.Amount}
}

// Replay rebuilds the state of a stream from its events.
func Replay(es []Event) State {
	var s State
	for _, e := range es {
		s = Apply(s, e)
	}
	return s
}
""")
    put("internal/domain/events_test.go", """package domain

import "testing"

func TestReplayEqualsIncremental(t *testing.T) {
	es := []Event{{Stream: "a", Version: 1, Kind: "added", Amount: 2}, {Stream: "a", Version: 2, Kind: "added", Amount: 3}}
	var inc State
	for _, e := range es {
		inc = Apply(inc, e)
	}
	if got := Replay(es); got != inc || got.Total != 5 || got.Version != 2 {
		t.Fatalf("replay %+v != incremental %+v", got, inc)
	}
}
""")
if RAT:
    put("internal/domain/ledger.go", """package domain

import "errors"

// ErrOverdraw is returned when a delta would take a balance below zero.
var ErrOverdraw = errors.New("overdraw")

// Apply returns the new balance; it never returns a negative one without an error.
func Apply(balance, delta int64) (int64, error) {
	next := balance + delta
	if next < 0 {
		return balance, ErrOverdraw
	}
	return next, nil
}
""")
    put("verification/ratified/ledger_test.go", """package ratified

import (
	"testing"

	"@@MOD@@/internal/domain"
)

// Invariant %s: a balance never goes negative.
func TestBalanceNeverNegative(t *testing.T) {
	if _, err := domain.Apply(5, -10); err == nil {
		t.Fatal("overdraw accepted")
	}
	if got, err := domain.Apply(5, -5); err != nil || got != 0 {
		t.Fatalf("exact withdrawal refused: %%d %%v", got, err)
	}
}
""" % RAT[0])
    for i in RAT:
        put(".prod/ratify-queue/%s.yaml" % i, "id: %s\nnon_vacuity_check:\n  file: internal/domain/ledger.go\n  expect_red: go test ./verification/ratified/\n  find: \"if next < 0 {\"\n  replace: \"if next < -9999 {\"\n" % i)
else:
    put("verification/ratified/README.md", "# verification/ratified\n\nEmpty until a human ratifies an invariant.\n")
put(".prod/candidates/README.md", "# candidates\n\nInvariants nobody has ratified yet live here, never in verification/ratified.\n")
put(".prod/failure-modes.md", "# failure modes\n\n| capability | scenario | status |\n|---|---|---|\n| store | connection loss | untested |\n| store | write conflict | untested |\n| store | partial commit | untested |\n")

put("internal/platform/obs/obs.go", """// Package obs holds the tracing port, its no-op default and the metrics exposition.
package obs

import (
	"context"
	"fmt"
	"net/http"
	"sync"
)

// Span is one traced transition.
type Span interface{ End() }

// Tracer starts spans; the default does nothing.
type Tracer interface {
	Start(ctx context.Context, name string) (context.Context, Span)
}

type noopSpan struct{}

func (noopSpan) End() {}

// Noop is the default Tracer.
type Noop struct{}

// Start returns the context unchanged.
func (Noop) Start(ctx context.Context, _ string) (context.Context, Span) { return ctx, noopSpan{} }

// Metrics is a tiny counter registry.
type Metrics struct {
	mu sync.Mutex
	c  map[string]int64
}

// NewMetrics builds the registry with the build identity set.
func NewMetrics(rev string) *Metrics {
	m := &Metrics{c: map[string]int64{"svc_build_info": 1, "svc_requests_total": 0, "svc_errors_total": 0}}
	_ = rev
	return m
}

// Inc bumps a counter.
func (m *Metrics) Inc(name string) {
	m.mu.Lock()
	m.c[name]++
	m.mu.Unlock()
}

// Render writes the exposition text.
func (m *Metrics) Render() string {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := ""
	for _, n := range []string{"svc_build_info", "svc_requests_total", "svc_errors_total"} {
		out += fmt.Sprintf("%s %d\\n", n, m.c[n])
	}
	return out
}

// Mux serves /metrics and /healthz.
func (m *Metrics) Mux() *http.ServeMux {
	mux := http.NewServeMux()
	mux.HandleFunc("/metrics", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte(m.Render())) })
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("ok")) })
	return mux
}
""")
put("internal/platform/obs/contract_test.go", """package obs

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// The scrape and the manifest must agree in both directions.
func TestManifestMatchesExposition(t *testing.T) {
	raw, err := os.ReadFile("../../../observability/emitted-metrics.yaml")
	if err != nil {
		t.Fatal(err)
	}
	declared := map[string]bool{}
	for _, m := range regexp.MustCompile(`name:\\s*(\\S+)`).FindAllStringSubmatch(string(raw), -1) {
		declared[m[1]] = true
	}
	out := NewMetrics("test").Render()
	for n := range declared {
		if !strings.Contains(out, n+" ") {
			t.Errorf("declared but not emitted: %s", n)
		}
	}
	for _, line := range strings.Split(strings.TrimSpace(out), "\\n") {
		if n := strings.Fields(line)[0]; !declared[n] {
			t.Errorf("emitted but not declared: %s", n)
		}
	}
}
""")
put("internal/platform/clock/clock.go", """// Package clock is the injected time source.
package clock

import "time"

// Clock is the port.
type Clock interface{ Now() time.Time }

// Real is the production clock.
type Real struct{}

// Now returns wall time.
func (Real) Now() time.Time { return time.Now() }
""")
put("internal/app/app.go", """// Package app orchestrates the domain over ports.
package app

import (
	"context"

	"@@MOD@@/internal/domain"
	"@@MOD@@/internal/platform/clock"
	"@@MOD@@/internal/platform/obs"
)

// Store is the persistence port.
type Store interface {
	Save(ctx context.Context, r domain.Record, at string) error
}

// Service is the use-case layer.
type Service struct {
	Store  Store
	Clock  clock.Clock
	Tracer obs.Tracer
}

// Create validates and stores a record inside a span.
func (s *Service) Create(ctx context.Context, r domain.Record) error {
	ctx, span := s.Tracer.Start(ctx, "app.create")
	defer span.End()
	if err := domain.Validate(r); err != nil {
		return err
	}
	return s.Store.Save(ctx, r, s.Clock.Now().UTC().Format("2006-01-02T15:04:05Z"))
}
""")
put("internal/adapter/out/pg.go", """// Package out holds the outbound adapters.
package out

import (
	"context"
	"database/sql"

	"@@MOD@@/internal/domain"
)

// PG stores records in PostgreSQL; the driver is registered by the composition root.
type PG struct{ DB *sql.DB }

// Save inserts one record.
func (p PG) Save(ctx context.Context, r domain.Record, at string) error {
	_, err := p.DB.ExecContext(ctx, "INSERT INTO records (id, body, created_at) VALUES ($1, $2, $3)", r.ID, r.Body, at)
	return err
}
""")
if HEADLESS:
    put("internal/adapter/in/consumer.go", """// Package in holds the inbound adapters.
package in

import (
	"context"

	"@@MOD@@/internal/app"
	"@@MOD@@/internal/domain"
)

// Message is one queue delivery; correlation_id travels with it.
type Message struct {
	CorrelationID string
	ID, Body      string
}

// Consume handles deliveries until the channel closes. No trace context is extracted: nothing calls this service.
func Consume(ctx context.Context, svc *app.Service, in <-chan Message) {
	for m := range in {
		_ = svc.Create(ctx, domain.Record{ID: m.ID, Body: m.Body})
	}
}
""")
else:
    put("internal/adapter/in/http.go", """// Package in holds the inbound adapters.
package in

import (
	"net/http"

	"@@MOD@@/internal/app"
	"@@MOD@@/internal/domain"
	"@@MOD@@/internal/platform/obs"
)

// Handler serves POST /records and echoes the correlation id.
func Handler(svc *app.Service, m *obs.Metrics) http.Handler {
	mux := m.Mux()
	mux.HandleFunc("/records", func(w http.ResponseWriter, r *http.Request) {
		m.Inc("svc_requests_total")
		w.Header().Set("X-Correlation-Id", r.Header.Get("X-Correlation-Id"))
		if err := svc.Create(r.Context(), domain.Record{ID: r.FormValue("id"), Body: r.FormValue("body")}); err != nil {
			m.Inc("svc_errors_total")
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		w.WriteHeader(http.StatusCreated)
	})
	return mux
}
""")
put("cmd/@@SVC@@/main.go", """// Command @@SVC@@ is the composition root: wiring only.
package main

import (
	"database/sql"
	"log"
	"net/http"
	_ "net/http/pprof"
	"os"

	"@@MOD@@/internal/adapter/out"
	"@@MOD@@/internal/app"
	"@@MOD@@/internal/platform/clock"
	"@@MOD@@/internal/platform/obs"
)

func main() {
	db, err := sql.Open("postgres", os.Getenv("DATABASE_URL"))
	if err != nil {
		log.Fatal(err)
	}
	m := obs.NewMetrics(os.Getenv("BUILD_REV"))
	svc := &app.Service{Store: out.PG{DB: db}, Clock: clock.Real{}, Tracer: obs.Noop{}}
	_ = svc
	log.Fatal(http.ListenAndServe(":8080", m.Mux()))
}
""")
put("internal/architecture/arch_test.go", """package architecture

import (
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

var banned = map[string]bool{"net/http": true, "database/sql": true, "os": true, "os/exec": true, "net": true,
	"math/rand": true, "crypto/rand": true, "io/ioutil": true}

// The domain zone is pure: it imports no I/O, clock-free by construction.
func TestDomainIsPure(t *testing.T) {
	dir := filepath.Join("..", "domain")
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	n := 0
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".go") || strings.HasSuffix(e.Name(), "_test.go") {
			continue
		}
		n++
		file, err := parser.ParseFile(token.NewFileSet(), filepath.Join(dir, e.Name()), nil, parser.ImportsOnly)
		if err != nil {
			t.Fatal(err)
		}
		for _, imp := range file.Imports {
			if p, _ := strconv.Unquote(imp.Path.Value); banned[p] {
				t.Errorf("%s imports %s", e.Name(), p)
			}
		}
	}
	if n == 0 {
		t.Fatal("no domain files scanned")
	}
}
""")
put("internal/e2e/e2e_test.go", """package e2e

import (
	"context"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"@@MOD@@/internal/adapter/in"
	"@@MOD@@/internal/app"
	"@@MOD@@/internal/domain"
	"@@MOD@@/internal/platform/clock"
	"@@MOD@@/internal/platform/obs"
)

type mem struct{ n int }

func (m *mem) Save(context.Context, domain.Record, string) error { m.n++; return nil }

func TestCreateOverHTTP(t *testing.T) {
	st := &mem{}
	m := obs.NewMetrics("t")
	h := in.Handler(&app.Service{Store: st, Clock: clock.Real{}, Tracer: obs.Noop{}}, m)
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("POST", "/records", strings.NewReader(url.Values{"id": {"a"}, "body": {"x"}}.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	h.ServeHTTP(rec, req)
	if rec.Code != 201 || st.n != 1 {
		t.Fatalf("code %d saved %d", rec.Code, st.n)
	}
}
""")
if HEADLESS:
    del f["internal/e2e/e2e_test.go"]
    put("internal/e2e/e2e_test.go", """package e2e

import (
	"context"
	"testing"

	"@@MOD@@/internal/adapter/in"
	"@@MOD@@/internal/app"
	"@@MOD@@/internal/domain"
	"@@MOD@@/internal/platform/clock"
	"@@MOD@@/internal/platform/obs"
)

type mem struct{ n int }

func (m *mem) Save(context.Context, domain.Record, string) error { m.n++; return nil }

func TestConsume(t *testing.T) {
	st := &mem{}
	ch := make(chan in.Message, 1)
	ch <- in.Message{CorrelationID: "c1", ID: "a", Body: "x"}
	close(ch)
	in.Consume(context.Background(), &app.Service{Store: st, Clock: clock.Real{}, Tracer: obs.Noop{}}, ch)
	if st.n != 1 {
		t.Fatalf("saved %d", st.n)
	}
}
""")
    f["cmd/%s/main.go" % SVC] = f["cmd/%s/main.go" % SVC].replace("log.Fatal(http.ListenAndServe(\":8080\", m.Mux()))", "// admin endpoint only: /metrics and pprof; there is no inbound API\n\tlog.Fatal(http.ListenAndServe(\":9090\", m.Mux()))")

# production.yaml
inv = ("invariants:\n" + "".join("  - id: %s\n    ratified_by: human\n" % i for i in RAT)) if RAT else "invariants: []\n"
pend = ("invariants_pending_ratification:\n" + "".join("  - id: %s\n" % i for i in CAND)) if CAND else ""
oos = ("out_of_scope:\n" + ("" if EVENTLOG else "  - item: event log\n    reason: every capability is a source of truth or an external read so there is nothing to replay\n")
       + ("" if any(c == "external_effect" for _, c in CAPS) else "  - item: outbox\n    reason: no capability causes an external effect that a crash could lose\n"))
if HEADLESS:
    oos += "  - item: inbound trace extraction\n    reason: queue consumer that nothing calls so extraction would only mint root spans nobody parents\n"
put("production.yaml", "tier: %s\nservice:\n  name: @@SVC@@\ncapabilities:\n%s%s%s%s" % (
    TIER, "".join("  - name: %s\n    class: %s\n" % (n, c) for n, c in CAPS), inv, pend, oos))
if UI:
    put("web/package.json", '{\n  "name": "@@SVC@@-web",\n  "private": true,\n  "scripts": {"test": "vitest run", "build": "vite build"},\n'
        '  "dependencies": {"react": "^18.3.0", "react-dom": "^18.3.0"},\n  "devDependencies": {"vitest": "^2.0.0", "@testing-library/react": "^16.0.0", "vite": "^5.0.0"}\n}\n')
    put("web/src/App.tsx", "import React from 'react';\n\nexport function App({ rows }: { rows: string[] }) {\n  return <ul>{rows.map((r) => <li key={r}>{r}</li>)}</ul>;\n}\n")
    put("web/src/App.test.tsx", "import { render } from '@testing-library/react';\nimport { expect, test } from 'vitest';\nimport { App } from './App';\n\ntest('lists rows', () => {\n  const { container } = render(<App rows={['a']} />);\n  expect(container.querySelectorAll('li').length).toBe(1);\n});\n")

print(json.dumps({"files": [{"path": k, "text": v} for k, v in sorted(f.items())], "summary": o.get("summary", "Scaffolded the service with all gates."), "questions": []}, sort_keys=True))
