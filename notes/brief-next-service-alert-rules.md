# Brief: service alert rules for the six non-Go service modules (recon, master 1bde13d8)

## 0. The premise is wrong in two ways (read first)
1. **Go ships NO Prometheus rules and NO promtool tests.** `prod-new/template/observability/` holds only `alerts.md` (186 lines of PROSE, six
   `## \`Svc...\`` sections: SvcUnitsConservedViolation, SvcDuplicateEventViolation, SvcReadyzSelfAuditViolation, SvcEventLogNotWritable,
   SvcOTLPExportFailures, SvcGrayFailure; alerts.md:17,37,49,64,76,101), `emitted-metrics.yaml`, `spans.yaml`. `find prod-new -name '*.rules*.yml'`
   finds files ONLY under the 15 infra modules (broker-*, cache-*, db-*). The gap note's "only Go ships rules" (brief-next-template-gaps.md:23,72) is
   itself inconsistent: line 23 says "services ship none". So there is no Go rules file to copy, no `RUNBOOK` mapping, and (good news) nothing here
   touches `prod-new/TEMPLATE-DIGEST` (a hash over the 40 vendored files of `prod-new/template`, "do not hand-edit", scripts/template-digest.sh).
   **If anyone adds rules to Go too, they land in `prod-new/template/` and WILL need a human-acknowledged `template-digest.sh --write` bump.** The six
   service modules are separate trees: no digest. Go's alerts are Go-invariant specific (`svc_units_conserved_violations_total`, outbox...), not portable.
2. The six services do NOT export a uniform request-rate/latency set. Most export only commands + build_info + a balance gauge (section 3).
So the "same alert set with name substitutions" does not exist; the portable core is small. The real template to copy is the INFRA modules
(memcached is the cleanest reference), see section 1.

## 1. The reference pattern (cache-memcached) and every gate that touches rules
- Rules: `prod-new/modules/cache-memcached/memcached/observability/alerts/memcached.rules.yml`. Shape per alert: `alert`, `expr`, `for: 2m`,
  `labels: {severity: page|warning}`, `annotations: {summary, description, runbook: "RUNBOOK.md#<anchor>"}` (anchor relative to `observability/`; the
  heading `## X` -> lowercase, strip `[^a-z0-9 -]`, spaces -> `-`). Summary uses `{{ $labels.instance }}`.
- Test file `memcached.rules.test.yml` beside it, named `<name>.rules.test.yml`. Shape of one case (copy exactly):
  ```
  rule_files:
  - memcached.rules.yml
  evaluation_interval: 1m
  tests:
  - name: down-fires
    interval: 1m
    input_series:
    - series: memcached_up{instance="mc:9150"}
      values: 1 1 1 0x10
    alert_rule_test:
    - eval_time: 10m
      alertname: MemcachedDown
      exp_alerts:
      - exp_labels: {severity: page, instance: mc:9150}   # written in block form there
        exp_annotations: {summary: ..., description: ..., runbook: RUNBOOK.md#memcacheddown}   # ALL annotations, templating resolved
  - name: down-quiet      # "does not fire": same alertname, healthy series, `exp_alerts: []`
  ```
  One firing + one quiet case per alert (comment line 2 of the rules file says so). "Metric absent" is not tested for the plain alerts.
- Image pin: `memcached/observability/image.lock` has `verified_utc = ...` and `prometheus.image = quay.io/prometheus/prometheus`,
  `prometheus.tag = v3.16.0`, `prometheus.digest = sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd` (copy these 3 lines + header).
- **Gate 1, `scripts/module-rules-test.sh`** (CI job `module-rules`, .github/workflows/pr.yaml:~636-695; REAL promtool in docker `--network none`):
  discovery = `find prod-new/modules -path '*/observability/alerts/*.rules.yml'` (any depth, so service modules ARE picked up with no script change);
  fails closed on: rules file with no `<name>.rules.test.yml`; test without rules; ANY other `.yml/.yaml` under `observability/alerts/`; the lock
  (`<unit>/observability/image.lock` else `<unit>/image.lock`, where unit = path before `/observability/alerts`) not carrying EXACTLY one valid
  `prometheus.*` (or `promtool.*`) image+tag+`sha256:<64hex>` digest; `rule_files` not resolving to exactly the own rules file; no test with non-empty
  `alert_rule_test`; no alert; **every alert name must appear as `alertname` with NON-EMPTY `exp_alerts` in at least one case** (a quiet-only alert fails).
  PASS line prints `alerts N / tested N`. Needs PyYAML + docker, neither available to the implementers: CI only. Its path filter
  (`^prod-new/modules/.*/observability/`) already covers the new files. Pre-pull step globs `prod-new/modules/*/*/observability/image.lock`: matches
  `service-X/template/observability/image.lock` but NOT rust's `service-rust/observability/image.lock` (rust still works, just a cold pull inside the
  60 s `MRT_TIMEOUT`; flagged, unverified).
- **Gate 2, per-module check script** (memcached: `scripts/cache-memcached-check.sh:265-301`): rules `UNKNOWN-METRIC` (each metric in an expr must be in
  `required-metrics.txt`), `ANNOTATION` (summary/description/runbook + label severity), `RUNBOOK-ANCHOR` (must start `RUNBOOK.md#`, heading exists),
  `TEST-ORPHAN`, `NO-QUIET-TEST`, `ORPHAN-METRIC`. Selftest `scripts/tests/cache-memcached-selftest.sh` helpers: `reset` (copy module to tmp), `rep file old new`
  (refuses a no-op), `mut RULE "label" file old new` (:76-81; e.g. `mut UNKNOWN-METRIC ... 'expr: memcached_up == 0' 'expr: memcached_bogus_total == 0'`),
  `expect_red RULE` greps `^FAIL RULE:`; a green control first. The service analogue of `required-metrics.txt` is `observability/emitted-metrics.yaml`.
- Registries: no `module.json` field lists rules (service module.json: `"observability/**": "unit"` placement already copies everything under it);
  `benchmarks/suite-inputs.tsv` lists SELFTESTS only (lines 102-105,117; service-python-gates at :78), not rules; no weights/digest for service modules.
- Baseline `benchmarks/mutation-baseline.md` ("generated, do not hand-edit", `scripts/mutation-baseline.sh --write`; only a count that FALLS fails):
  of the seven service suites ONLY `service-python-gates-selftest.sh | 109` (:103) is counted; node/php/ruby/dotnet selftests are in suite-inputs but have no
  baseline row; rust has no check script or selftest at all. Adding cases to python changes 109 -> regenerate via the script, never hand-edit.

## 2. What each service REALLY exports (from `observability/emitted-metrics.yaml` + tests asserting the scrape)
Common to node/python/dotnet/php/ruby: `svc_build_info{revision}` (gauge, value 1), `svc_commands_total{command,outcome}` (counter), `svc_ledger_balance_minor`
(gauge). Asserted by tests as exact scrape lines (so names/labels are trustworthy):
| service | extra series | outcome values | asserted at |
|---|---|---|---|
| node | none | applied, duplicate, rejected, invalid_amount | template/tests/unit/server.test.ts:57, contract/observability.test.ts:89 |
| python | none | applied, duplicate, rejected, invalid_amount | template/tests/unit/test_http_api.py:138; app/ledger_service.py:73,79 |
| dotnet | none (manifest has an extra `help:` field) | applied, duplicate, rejected, invalid | template/tests/Svc.Tests/Http/ObservabilityContractTests.cs:35 |
| php | `svc_http_requests_total{route,status}` (status = full code string e.g. "409"; OTel SDK but a CUSTOM text render, names unchanged: src/Shell/Observability/OtelTelemetry.php:43-44,82,96) | applied, duplicate, rejected, invalid | tests/Contract/ObservabilityTest.php (not read in detail; the http counter has NO exact-line assertion I found) |
| ruby | `svc_http_request_duration_seconds` histogram{route}, seconds, `_bucket{le}` buckets 0.005,0.01,0.025,0.05,0.1,0.25,0.5,1,2.5,5,10,+Inf, `_sum`, `_count` (lib/svc/shell/metrics.rb:31,94); NO http request counter | applied, duplicate, rejected, invalid | template/test/unit/test_metrics.rb:16,40 |
| rust | `svc_events_total{kind,outcome}` (instead of commands_total), `svc_http_requests_total{route,code}` (code = class `2xx|4xx|5xx`), `svc_units_conserved_violations_total`, `svc_balance_units`, `svc_last_applied_unix_seconds`, `svc_http_head_evictions_total`, `svc_telemetry_errors_total`; build_info has extra label `config_digest` | applied, duplicate, rejected | tests/observability_contract.rs, tests/http_e2e.rs:40-43 |
No service exports: an in-flight gauge, process/runtime metrics, a readiness metric, a duration histogram (except ruby), exemplars. No OTel unit suffixes
(everything is hand-named `svc_*`, counters `_total`, enforced by the check scripts, e.g. service-node-check.sh:309-314 `svc_[a-z_]+`).
None of the six has a RUNBOOK, an `observability/alerts/`, or an `image.lock` with prometheus keys (node/dotnet/php/ruby `template/image.lock` are runtime
pins; do NOT add prometheus keys to them, put a NEW `observability/image.lock`, leaving the lock-verify tooling untouched; whether generated-repo tooling
scans `observability/image.lock` is unverified).

## 3. Portability (expressible alerts, only on exported series)
- **A. `SvcCommandsRejectedRatioHigh`** (warning, `for: 15m`): `sum(rate(svc_commands_total{outcome="rejected"}[10m])) / sum(rate(svc_commands_total[10m])) > 0.5
  and sum(rate(svc_commands_total[10m])) > 0.1`. node, python, dotnet, php, ruby: FULL (substitution none). rust: same shape on `svc_events_total`
  (labels kind,outcome). Note manifests say "a rising rejected share is overdraft pressure, not a fault": severity warning only, threshold is a convention.
- **B. `SvcMetricsAbsent`** (page, `for: 5m`): `absent(svc_build_info)`. All six. Caveat for tests: the alert's labels are only `severity`; the firing
  case needs `input_series` for some unrelated series (`up{job="x"} 1x20`) or an empty list; the quiet case gives `svc_build_info{revision="r"} 1x20`.
  Weak signal (scrape target also gone), keep only if the lead wants a liveness alert; otherwise drop.
- **C. HTTP 5xx ratio** (page, `for: 10m`): rust `svc_http_requests_total{code="5xx"}` / total; php `svc_http_requests_total{status=~"5.."}` / total. node, python,
  dotnet, ruby: BLOCKED, no request counter (need `svc_http_requests_total{route,status}` added to the service code AND its manifest AND the contract test).
- **D. Latency** `histogram_quantile(0.99, sum by (le,route)(rate(svc_http_request_duration_seconds_bucket[5m]))) > 1` (warning, `for: 10m`): ruby ONLY. Others
  BLOCKED (no duration histogram; would need one added, seconds, with `+Inf`).
- **E. Rust-only**: `SvcUnitsConservedViolation` (page): `svc_units_conserved_violations_total > 0` (manifest says "Proposed invariant", not ratified;
  fine to alert), `SvcTelemetryErrors` (warning): `increase(svc_telemetry_errors_total[10m]) > 0` (manifest: must stay 0), `SvcHttpHeadEvictions` (warning):
  `rate(svc_http_head_evictions_total[10m]) > 0`.
- Not portable on any: the Go six (invariant/outbox/readyz/OTLP series do not exist in the others); do not alert on `svc_last_applied_unix_seconds` (idle != fault).
Per-service result: node/python/dotnet = PARTIAL (A, B); php = PARTIAL+ (A, B, C); ruby = PARTIAL+ (A, B, D); rust = FULL-ish (A', B, C, E).
Substitution table (Go has none to substitute, so vs the manifest): commands_total->events_total in rust; `outcome` same label everywhere; http label
`status` (php) vs `code` (rust, class form); build_info extra label `config_digest` (rust only; never select on it).

## 4. promtool pitfalls (nobody can run it locally: derive, do not guess)
- Schema is exactly section 1's shape: top-level `rule_files`, `evaluation_interval`, `tests[]` each `name`, `interval`, `input_series[{series,values}]`,
  `alert_rule_test[{eval_time, alertname, exp_alerts}]`. `rule_files` relative to the test file; must name ONLY the sibling rules file.
- `exp_alerts` entries: `exp_labels` must list ALL labels of the alert instance (labels of the expr result + rule `labels`, e.g. `severity`) and
  `exp_annotations` ALL annotations, templating resolved (`{{ $labels.instance }}` becomes the literal; if the expr uses `sum(...)` with no `by`, there are no
  `instance` labels, so do NOT template `$labels.instance`; template only labels the expr keeps). `{{ $value }}` is formatted by promtool; avoid it.
- A rule with `for: D` fires only after the expr is true at consecutive evaluations for D. With `interval: 1m` and the condition true from sample 0, it is pending
  at t=0 and firing at t>=D; choose `eval_time` >= D + 2m and keep series long enough (`x30` = 31 samples covers 30m). Quiet case: `exp_alerts: []`.
- Counters: `0+10x30` = 0,10,20,...,300 (rate 10/min = 0.1667/s); a flat counter `5x30`. `rate()` needs >=2 samples inside the window; `[10m]` at 1m
  interval is fine from eval_time >= 2m. Ratio rules: give BOTH numerator and denominator series with the same label set; division of a missing series
  yields no sample (quiet), which is why the `and sum(rate(total)) > N` guard needs both series in the firing case.
- Histogram: one series per bucket, `svc_http_request_duration_seconds_bucket{route="balance",le="0.1"}` ... through `le="+Inf"`, cumulative counter values
  (e.g. `0+1x30` for every le >= the one you want); `_count` optional for quantile. A missing `+Inf` bucket makes `histogram_quantile` return NaN, not fire.
- Series names containing `:`/braces in `values`: values are space separated; `1 1 1 0x10` is legal; `_` = missing sample, `stale` marks staleness.
- `module-rules-test` demands a firing case per alert; a quiet-only alert fails. The label `instance` is NOT auto-added: only labels you write.
- YAML: quote summaries containing `: `; the repo files use plain scalars + `'...'` for sentences with a colon.

## 5. Per-module task list (disjoint files; every implementer: CI is the only promtool run, so re-derive each case by hand)
Common for node, python, dotnet, php, ruby (unit root `prod-new/modules/service-X/template/`); rust uses root `prod-new/modules/service-rust/`:
1. Add `<root>/observability/alerts/svc.rules.yml` and `svc.rules.test.yml` (names fixed by the gate: `<name>.rules.yml`/`<name>.rules.test.yml`; nothing else may live in that dir).
2. Add `<root>/observability/image.lock` (copy header + 3 `prometheus.*` lines from memcached; set `verified_utc`).
3. Add `<root>/observability/RUNBOOK.md` with one `##` heading per alert; annotation `runbook: "RUNBOOK.md#<anchor>"`.
4. Docs: add a row to the module's README observability line (README table form in the infra modules: "| `observability/` | ... |" memcached README:12).
5. Check script + selftest, mirroring memcached's rules (UNKNOWN-METRIC against `emitted-metrics.yaml`, ANNOTATION, RUNBOOK-ANCHOR, NO-QUIET-TEST, TEST-ORPHAN) and
   one `mut` per new rule + a delete-firing-cases mutation (memcached selftest :82-93). Files: node `scripts/service-node-check.sh`, php `scripts/service-php-check.py` (+ .sh),
   ruby `scripts/service-ruby-check.sh`, dotnet `scripts/service-dotnet-check.sh`; **each is byte-identical to `template/gates/unit-check.*` (node: `cmp` identical)
   so edit BOTH identically**; selftests `scripts/tests/service-<x>-selftest.sh` (node 124 lines, php 378, ruby 318, dotnet 888). python: checks live in repo-root
   `scripts/service-python-gates.sh` (mutant helper `mutant "label" rule file 'sed'`, :36) + `scripts/tests/service-python-gates-selftest.sh` (baseline row 109).
   rust: NO check script or selftest exists; either skip step 5 (gate 1 alone covers it) or ask the lead. Also run PyYAML-free (the check scripts for services use bash/grep or
   python; confirm each selftest's host deps before using YAML; unverified).
6. Baseline: only python's 109 changes (run `scripts/mutation-baseline.sh --write`); other service selftests have no baseline row (don't add).
7. CI exercise: `module-rules` (real promtool, PR path filter hits automatically) and the module's selftest in the assembled suites per suite-inputs (python
   :78, node :102-103, php :104, ruby :105, dotnet :117). Any new selftest file must be added to suite-inputs.tsv only if it is a new file (none planned).
Per module alert set: node/python/dotnet = A,B; php = A,B,C; ruby = A,B,D; rust = A'(events_total),B,C,E. Each gets a firing and a quiet case per alert.

## 6. Not determined
- Whether any generated-repo or assembled-unit gate rejects unknown files under `observability/` or `observability/image.lock` (lock-verify.py, `make verify` shim,
  registration-parity); not read. The first CI run is the test.
- php http counter series exact label values in a real scrape (no assertion found); ruby/dotnet `invalid` outcome label confirmed from code only.
- Whether `scripts/service-*-check.sh` == `template/gates/unit-check.*` identity is enforced by a gate (only confirmed identical for node).
- Whether alerts.md-style prose for Go should be converted to rules (out of scope; would trigger the TEMPLATE-DIGEST bump).
