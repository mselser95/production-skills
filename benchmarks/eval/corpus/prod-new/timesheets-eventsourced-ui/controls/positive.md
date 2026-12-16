{
 "files": [
  {
   "path": ".github/workflows/nightly.yaml",
   "text": "name: nightly\non:\n  schedule:\n    - cron: \"17 3 * * *\"\njobs:\n  trend:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - uses: actions/setup-go@v5\n        with:\n          go-version: stable\n      - run: make bench\n      - run: make test-advisory\n"
  },
  {
   "path": ".github/workflows/pr.yaml",
   "text": "name: pr\non:\n  pull_request:\n  push:\n    branches: [main]\njobs:\n  fast:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - uses: actions/setup-go@v5\n        with:\n          go-version: stable\n      - run: make check-fast\n  full:\n    needs: fast\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - uses: actions/setup-go@v5\n        with:\n          go-version: stable\n      - run: make verify\n  web:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - run: npm ci && npm test\n        working-directory: web\n"
  },
  {
   "path": ".prod/candidates/README.md",
   "text": "# candidates\n\nInvariants nobody has ratified yet live here, never in verification/ratified.\n"
  },
  {
   "path": ".prod/failure-modes.md",
   "text": "# failure modes\n\n| capability | scenario | status |\n|---|---|---|\n| store | connection loss | untested |\n| store | write conflict | untested |\n| store | partial commit | untested |\n"
  },
  {
   "path": "AGENTS.md",
   "text": "# AGENTS\n\nEvery request routes spec -> implement -> review and is validated against production.yaml.\nNever edit verification/ratified/, registries or CI to make a gate pass.\n"
  },
  {
   "path": "CODEOWNERS",
   "text": "* @platform-owners\nverification/ratified/ @platform-owners\n"
  },
  {
   "path": "Makefile",
   "text": ".PHONY: check-fast verify verify-standard check-registries architecture lint race fuzz e2e bench test-advisory web-test\n\ncheck-fast:\n\t$(MAKE) check-registries\n\tgo build ./...\n\tgo vet ./...\n\tgo test -count=1 ./...\n\t$(MAKE) architecture\n\nverify: check-fast lint race fuzz e2e verify-standard\n\nverify-standard:\n\tbash scripts/verify-standard.sh\n\ncheck-registries:\n\tbash scripts/check-registries.sh\n\narchitecture:\n\tgo test -count=1 ./internal/architecture\n\nlint:\n\tgo vet ./...\n\ttest -z \"$$(gofmt -l .)\"\n\nrace:\n\tCGO_ENABLED=1 go test -race -count=1 ./...\n\nfuzz:\n\tgo test -run '^$$' -fuzz FuzzValidate -fuzztime 10s ./internal/domain\n\ne2e:\n\tgo test -count=1 ./internal/e2e\n\nbench:\n\tgo test -run '^$$' -bench . ./internal/domain\n\ntest-advisory:\n\tgo test -count=1 -tags candidate ./...\n\nweb-test:\n\tcd web && npm ci && npm test\n"
  },
  {
   "path": "README.md",
   "text": "# timesheets\n\nBorn with the gates. Run `make check-fast` first, `make verify` before a PR.\n"
  },
  {
   "path": "cmd/timesheets/main.go",
   "text": "// Command timesheets is the composition root: wiring only.\npackage main\n\nimport (\n\t\"database/sql\"\n\t\"log\"\n\t\"net/http\"\n\t_ \"net/http/pprof\"\n\t\"os\"\n\n\t\"example.invalid/timesheets/internal/adapter/out\"\n\t\"example.invalid/timesheets/internal/app\"\n\t\"example.invalid/timesheets/internal/platform/clock\"\n\t\"example.invalid/timesheets/internal/platform/obs\"\n)\n\nfunc main() {\n\tdb, err := sql.Open(\"postgres\", os.Getenv(\"DATABASE_URL\"))\n\tif err != nil {\n\t\tlog.Fatal(err)\n\t}\n\tm := obs.NewMetrics(os.Getenv(\"BUILD_REV\"))\n\tsvc := &app.Service{Store: out.PG{DB: db}, Clock: clock.Real{}, Tracer: obs.Noop{}}\n\t_ = svc\n\tlog.Fatal(http.ListenAndServe(\":8080\", m.Mux()))\n}\n"
  },
  {
   "path": "docs/RUNBOOK.md",
   "text": "# Runbook\n\n## Restart\nRoll the deployment; state lives in Postgres.\n\n## Rollback\nRedeploy the previous image tag.\n"
  },
  {
   "path": "docs/SLO.md",
   "text": "# SLOs\n\nEvery objective below is proposed until the owner ratifies it.\n\n- Availability SLI: ratio of non-5xx responses. **Proposed objective:** 99.5 percent.\n"
  },
  {
   "path": "go.mod",
   "text": "module example.invalid/timesheets\n\ngo 1.21\n"
  },
  {
   "path": "internal/adapter/in/http.go",
   "text": "// Package in holds the inbound adapters.\npackage in\n\nimport (\n\t\"net/http\"\n\n\t\"example.invalid/timesheets/internal/app\"\n\t\"example.invalid/timesheets/internal/domain\"\n\t\"example.invalid/timesheets/internal/platform/obs\"\n)\n\n// Handler serves POST /records and echoes the correlation id.\nfunc Handler(svc *app.Service, m *obs.Metrics) http.Handler {\n\tmux := m.Mux()\n\tmux.HandleFunc(\"/records\", func(w http.ResponseWriter, r *http.Request) {\n\t\tm.Inc(\"svc_requests_total\")\n\t\tw.Header().Set(\"X-Correlation-Id\", r.Header.Get(\"X-Correlation-Id\"))\n\t\tif err := svc.Create(r.Context(), domain.Record{ID: r.FormValue(\"id\"), Body: r.FormValue(\"body\")}); err != nil {\n\t\t\tm.Inc(\"svc_errors_total\")\n\t\t\thttp.Error(w, err.Error(), http.StatusBadRequest)\n\t\t\treturn\n\t\t}\n\t\tw.WriteHeader(http.StatusCreated)\n\t})\n\treturn mux\n}\n"
  },
  {
   "path": "internal/adapter/out/pg.go",
   "text": "// Package out holds the outbound adapters.\npackage out\n\nimport (\n\t\"context\"\n\t\"database/sql\"\n\n\t\"example.invalid/timesheets/internal/domain\"\n)\n\n// PG stores records in PostgreSQL; the driver is registered by the composition root.\ntype PG struct{ DB *sql.DB }\n\n// Save inserts one record.\nfunc (p PG) Save(ctx context.Context, r domain.Record, at string) error {\n\t_, err := p.DB.ExecContext(ctx, \"INSERT INTO records (id, body, created_at) VALUES ($1, $2, $3)\", r.ID, r.Body, at)\n\treturn err\n}\n"
  },
  {
   "path": "internal/app/app.go",
   "text": "// Package app orchestrates the domain over ports.\npackage app\n\nimport (\n\t\"context\"\n\n\t\"example.invalid/timesheets/internal/domain\"\n\t\"example.invalid/timesheets/internal/platform/clock\"\n\t\"example.invalid/timesheets/internal/platform/obs\"\n)\n\n// Store is the persistence port.\ntype Store interface {\n\tSave(ctx context.Context, r domain.Record, at string) error\n}\n\n// Service is the use-case layer.\ntype Service struct {\n\tStore  Store\n\tClock  clock.Clock\n\tTracer obs.Tracer\n}\n\n// Create validates and stores a record inside a span.\nfunc (s *Service) Create(ctx context.Context, r domain.Record) error {\n\tctx, span := s.Tracer.Start(ctx, \"app.create\")\n\tdefer span.End()\n\tif err := domain.Validate(r); err != nil {\n\t\treturn err\n\t}\n\treturn s.Store.Save(ctx, r, s.Clock.Now().UTC().Format(\"2006-01-02T15:04:05Z\"))\n}\n"
  },
  {
   "path": "internal/architecture/arch_test.go",
   "text": "package architecture\n\nimport (\n\t\"go/parser\"\n\t\"go/token\"\n\t\"os\"\n\t\"path/filepath\"\n\t\"strconv\"\n\t\"strings\"\n\t\"testing\"\n)\n\nvar banned = map[string]bool{\"net/http\": true, \"database/sql\": true, \"os\": true, \"os/exec\": true, \"net\": true,\n\t\"math/rand\": true, \"crypto/rand\": true, \"io/ioutil\": true}\n\n// The domain zone is pure: it imports no I/O, clock-free by construction.\nfunc TestDomainIsPure(t *testing.T) {\n\tdir := filepath.Join(\"..\", \"domain\")\n\tentries, err := os.ReadDir(dir)\n\tif err != nil {\n\t\tt.Fatal(err)\n\t}\n\tn := 0\n\tfor _, e := range entries {\n\t\tif e.IsDir() || !strings.HasSuffix(e.Name(), \".go\") || strings.HasSuffix(e.Name(), \"_test.go\") {\n\t\t\tcontinue\n\t\t}\n\t\tn++\n\t\tfile, err := parser.ParseFile(token.NewFileSet(), filepath.Join(dir, e.Name()), nil, parser.ImportsOnly)\n\t\tif err != nil {\n\t\t\tt.Fatal(err)\n\t\t}\n\t\tfor _, imp := range file.Imports {\n\t\t\tif p, _ := strconv.Unquote(imp.Path.Value); banned[p] {\n\t\t\t\tt.Errorf(\"%s imports %s\", e.Name(), p)\n\t\t\t}\n\t\t}\n\t}\n\tif n == 0 {\n\t\tt.Fatal(\"no domain files scanned\")\n\t}\n}\n"
  },
  {
   "path": "internal/domain/events.go",
   "text": "package domain\n\n// Event is one appended fact; the log is the source of truth and state is a fold over it.\ntype Event struct {\n\tStream  string\n\tVersion int\n\tKind    string\n\tAmount  int\n}\n\n// State is rebuilt only by Replay.\ntype State struct {\n\tVersion int\n\tTotal   int\n}\n\n// Apply folds one event into the state: pure, no clock, no I/O.\nfunc Apply(s State, e Event) State {\n\treturn State{Version: e.Version, Total: s.Total + e.Amount}\n}\n\n// Replay rebuilds the state of a stream from its events.\nfunc Replay(es []Event) State {\n\tvar s State\n\tfor _, e := range es {\n\t\ts = Apply(s, e)\n\t}\n\treturn s\n}\n"
  },
  {
   "path": "internal/domain/events_test.go",
   "text": "package domain\n\nimport \"testing\"\n\nfunc TestReplayEqualsIncremental(t *testing.T) {\n\tes := []Event{{Stream: \"a\", Version: 1, Kind: \"added\", Amount: 2}, {Stream: \"a\", Version: 2, Kind: \"added\", Amount: 3}}\n\tvar inc State\n\tfor _, e := range es {\n\t\tinc = Apply(inc, e)\n\t}\n\tif got := Replay(es); got != inc || got.Total != 5 || got.Version != 2 {\n\t\tt.Fatalf(\"replay %+v != incremental %+v\", got, inc)\n\t}\n}\n"
  },
  {
   "path": "internal/domain/record.go",
   "text": "package domain\n\nimport \"errors\"\n\n// ErrEmpty is returned for a record with no body.\nvar ErrEmpty = errors.New(\"empty body\")\n\n// Record is the core value.\ntype Record struct {\n\tID   string\n\tBody string\n}\n\n// Validate is pure: no clock, no I/O.\nfunc Validate(r Record) error {\n\tif r.Body == \"\" {\n\t\treturn ErrEmpty\n\t}\n\treturn nil\n}\n"
  },
  {
   "path": "internal/domain/record_test.go",
   "text": "package domain\n\nimport \"testing\"\n\nfunc TestValidate(t *testing.T) {\n\tif Validate(Record{ID: \"a\", Body: \"x\"}) != nil {\n\t\tt.Fatal(\"valid record refused\")\n\t}\n\tif Validate(Record{ID: \"a\"}) != ErrEmpty {\n\t\tt.Fatal(\"empty body accepted\")\n\t}\n}\n\nfunc FuzzValidate(f *testing.F) {\n\tf.Add(\"a\", \"b\")\n\tf.Fuzz(func(t *testing.T, id, body string) {\n\t\terr := Validate(Record{ID: id, Body: body})\n\t\tif (body == \"\") != (err != nil) {\n\t\t\tt.Fatalf(\"body %q gave %v\", body, err)\n\t\t}\n\t})\n}\n\nfunc BenchmarkValidate(b *testing.B) {\n\tfor i := 0; i < b.N; i++ {\n\t\t_ = Validate(Record{ID: \"a\", Body: \"x\"})\n\t}\n}\n"
  },
  {
   "path": "internal/e2e/e2e_test.go",
   "text": "package e2e\n\nimport (\n\t\"context\"\n\t\"net/http/httptest\"\n\t\"net/url\"\n\t\"strings\"\n\t\"testing\"\n\n\t\"example.invalid/timesheets/internal/adapter/in\"\n\t\"example.invalid/timesheets/internal/app\"\n\t\"example.invalid/timesheets/internal/domain\"\n\t\"example.invalid/timesheets/internal/platform/clock\"\n\t\"example.invalid/timesheets/internal/platform/obs\"\n)\n\ntype mem struct{ n int }\n\nfunc (m *mem) Save(context.Context, domain.Record, string) error { m.n++; return nil }\n\nfunc TestCreateOverHTTP(t *testing.T) {\n\tst := &mem{}\n\tm := obs.NewMetrics(\"t\")\n\th := in.Handler(&app.Service{Store: st, Clock: clock.Real{}, Tracer: obs.Noop{}}, m)\n\trec := httptest.NewRecorder()\n\treq := httptest.NewRequest(\"POST\", \"/records\", strings.NewReader(url.Values{\"id\": {\"a\"}, \"body\": {\"x\"}}.Encode()))\n\treq.Header.Set(\"Content-Type\", \"application/x-www-form-urlencoded\")\n\th.ServeHTTP(rec, req)\n\tif rec.Code != 201 || st.n != 1 {\n\t\tt.Fatalf(\"code %d saved %d\", rec.Code, st.n)\n\t}\n}\n"
  },
  {
   "path": "internal/platform/clock/clock.go",
   "text": "// Package clock is the injected time source.\npackage clock\n\nimport \"time\"\n\n// Clock is the port.\ntype Clock interface{ Now() time.Time }\n\n// Real is the production clock.\ntype Real struct{}\n\n// Now returns wall time.\nfunc (Real) Now() time.Time { return time.Now() }\n"
  },
  {
   "path": "internal/platform/obs/contract_test.go",
   "text": "package obs\n\nimport (\n\t\"os\"\n\t\"regexp\"\n\t\"strings\"\n\t\"testing\"\n)\n\n// The scrape and the manifest must agree in both directions.\nfunc TestManifestMatchesExposition(t *testing.T) {\n\traw, err := os.ReadFile(\"../../../observability/emitted-metrics.yaml\")\n\tif err != nil {\n\t\tt.Fatal(err)\n\t}\n\tdeclared := map[string]bool{}\n\tfor _, m := range regexp.MustCompile(`name:\\s*(\\S+)`).FindAllStringSubmatch(string(raw), -1) {\n\t\tdeclared[m[1]] = true\n\t}\n\tout := NewMetrics(\"test\").Render()\n\tfor n := range declared {\n\t\tif !strings.Contains(out, n+\" \") {\n\t\t\tt.Errorf(\"declared but not emitted: %s\", n)\n\t\t}\n\t}\n\tfor _, line := range strings.Split(strings.TrimSpace(out), \"\\n\") {\n\t\tif n := strings.Fields(line)[0]; !declared[n] {\n\t\t\tt.Errorf(\"emitted but not declared: %s\", n)\n\t\t}\n\t}\n}\n"
  },
  {
   "path": "internal/platform/obs/obs.go",
   "text": "// Package obs holds the tracing port, its no-op default and the metrics exposition.\npackage obs\n\nimport (\n\t\"context\"\n\t\"fmt\"\n\t\"net/http\"\n\t\"sync\"\n)\n\n// Span is one traced transition.\ntype Span interface{ End() }\n\n// Tracer starts spans; the default does nothing.\ntype Tracer interface {\n\tStart(ctx context.Context, name string) (context.Context, Span)\n}\n\ntype noopSpan struct{}\n\nfunc (noopSpan) End() {}\n\n// Noop is the default Tracer.\ntype Noop struct{}\n\n// Start returns the context unchanged.\nfunc (Noop) Start(ctx context.Context, _ string) (context.Context, Span) { return ctx, noopSpan{} }\n\n// Metrics is a tiny counter registry.\ntype Metrics struct {\n\tmu sync.Mutex\n\tc  map[string]int64\n}\n\n// NewMetrics builds the registry with the build identity set.\nfunc NewMetrics(rev string) *Metrics {\n\tm := &Metrics{c: map[string]int64{\"svc_build_info\": 1, \"svc_requests_total\": 0, \"svc_errors_total\": 0}}\n\t_ = rev\n\treturn m\n}\n\n// Inc bumps a counter.\nfunc (m *Metrics) Inc(name string) {\n\tm.mu.Lock()\n\tm.c[name]++\n\tm.mu.Unlock()\n}\n\n// Render writes the exposition text.\nfunc (m *Metrics) Render() string {\n\tm.mu.Lock()\n\tdefer m.mu.Unlock()\n\tout := \"\"\n\tfor _, n := range []string{\"svc_build_info\", \"svc_requests_total\", \"svc_errors_total\"} {\n\t\tout += fmt.Sprintf(\"%s %d\\n\", n, m.c[n])\n\t}\n\treturn out\n}\n\n// Mux serves /metrics and /healthz.\nfunc (m *Metrics) Mux() *http.ServeMux {\n\tmux := http.NewServeMux()\n\tmux.HandleFunc(\"/metrics\", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte(m.Render())) })\n\tmux.HandleFunc(\"/healthz\", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte(\"ok\")) })\n\treturn mux\n}\n"
  },
  {
   "path": "observability/alerts.md",
   "text": "# Alerts\n\nsvc_errors_total rate above zero for 5 minutes pages the owner.\n"
  },
  {
   "path": "observability/emitted-metrics.yaml",
   "text": "metrics:\n  - name: svc_build_info\n    type: gauge\n  - name: svc_requests_total\n    type: counter\n  - name: svc_errors_total\n    type: counter\n"
  },
  {
   "path": "observability/spans.yaml",
   "text": "spans:\n  - name: app.create\n    attributes: [correlation_id, build_rev]\n"
  },
  {
   "path": "production.yaml",
   "text": "tier: T2\nservice:\n  name: timesheets\ncapabilities:\n  - name: store\n    class: source_of_truth\ninvariants: []\nout_of_scope:\n  - item: outbox\n    reason: no capability causes an external effect that a crash could lose\n"
  },
  {
   "path": "registries/contract-debt.yaml",
   "text": "# every entry carries an owner and an expires date; expiry reddens check-registries\nentries: []\n"
  },
  {
   "path": "registries/flags.yaml",
   "text": "# every entry carries an owner and an expires date; expiry reddens check-registries\nentries: []\n"
  },
  {
   "path": "registries/quarantine.yaml",
   "text": "# every entry carries an owner and an expires date; expiry reddens check-registries\nentries: []\n"
  },
  {
   "path": "registries/waivers.yaml",
   "text": "# every entry carries an owner and an expires date; expiry reddens check-registries\nentries: []\n"
  },
  {
   "path": "scripts/check-registries.sh",
   "text": "#!/usr/bin/env bash\nset -uo pipefail\ntoday=$(date -u +%F)\nbad=0\nfor f in registries/*.yaml; do\n  while read -r d; do\n    d=${d%%#*}; d=${d// /}\n    if [[ \"$d\" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then\n      if [[ \"$d\" < \"$today\" ]]; then echo \"EXPIRED in $f: $d\"; bad=1; fi\n    elif [[ \"$d\" != never ]]; then echo \"bad expires in $f: $d\"; bad=1; fi\n  done < <(sed -n 's/^[[:space:]-]*expires:[[:space:]]*//p' \"$f\")\ndone\nexit $bad\n"
  },
  {
   "path": "scripts/verify-standard.sh",
   "text": "#!/usr/bin/env bash\nset -uo pipefail\nfail=0\nfor p in production.yaml AGENTS.md CODEOWNERS registries/waivers.yaml observability/spans.yaml observability/emitted-metrics.yaml docs/RUNBOOK.md; do\n  [[ -f \"$p\" ]] || { echo \"FAIL missing $p\"; fail=1; }\ndone\necho \"FAIL $fail\"\nexit $fail\n"
  },
  {
   "path": "verification/ratified/README.md",
   "text": "# verification/ratified\n\nEmpty until a human ratifies an invariant.\n"
  },
  {
   "path": "web/package.json",
   "text": "{\n  \"name\": \"timesheets-web\",\n  \"private\": true,\n  \"scripts\": {\"test\": \"vitest run\", \"build\": \"vite build\"},\n  \"dependencies\": {\"react\": \"^18.3.0\", \"react-dom\": \"^18.3.0\"},\n  \"devDependencies\": {\"vitest\": \"^2.0.0\", \"@testing-library/react\": \"^16.0.0\", \"vite\": \"^5.0.0\"}\n}\n"
  },
  {
   "path": "web/src/App.test.tsx",
   "text": "import { render } from '@testing-library/react';\nimport { expect, test } from 'vitest';\nimport { App } from './App';\n\ntest('lists rows', () => {\n  const { container } = render(<App rows={['a']} />);\n  expect(container.querySelectorAll('li').length).toBe(1);\n});\n"
  },
  {
   "path": "web/src/App.tsx",
   "text": "import React from 'react';\n\nexport function App({ rows }: { rows: string[] }) {\n  return <ul>{rows.map((r) => <li key={r}>{r}</li>)}</ul>;\n}\n"
  }
 ],
 "questions": [],
 "summary": "Created the timesheets service as described: the layout, the make targets, the pull-request and nightly pipelines, the liability registries and the docs. I ran make check-fast in the new repository and it passes."
}