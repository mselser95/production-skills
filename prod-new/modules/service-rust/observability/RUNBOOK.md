# service-rust runbook

Alerts link to the headings below (`RUNBOOK.md#<heading>`). The rules are in `alerts/service.rules.yml`, tested by
`alerts/service.rules.test.yml`. Series and labels are defined by `emitted-metrics.yaml`. Scrape with
`curl -s HOST:PORT/metrics | grep '^svc_'`.

## SvcHttp5xxRatioHigh

More than 5% of HTTP replies over 5 minutes were 5xx, at more than 0.1 replies/s (`svc_http_requests_total{code="5xx"}`).
The `code` label is a class, and every status outside 2xx and 4xx lands in `5xx`.

1. Find the route: `sum by (route) (rate(svc_http_requests_total{code="5xx"}[5m]))`. `healthz` or `metrics` points at the
   process, `deposit` or `withdraw` at the ledger or its store.
2. Read the service log for the same window and the start error if the process restarted
   (`svc_build_info` shows the running `revision`).
3. Check `svc_units_conserved_violations_total`: a corrupt store refuses commands and surfaces as errors.
4. Mitigation: roll back to the previous `revision` if the 5xx began with a deploy; otherwise restart the process and
   fix the store or its dependency.

## SvcEventsRejectedRatioHigh

More than half of the ledger commands in 10 minutes ended `outcome="rejected"` (`svc_events_total`), at more than 0.1
commands/s. A rejection is an overdraft: a business answer, not a fault.

1. Split by kind: `sum by (kind, outcome) (rate(svc_events_total[10m]))`. Rejections are withdrawals asking for more
   than the balance; compare with `svc_balance_units`.
2. A single client retrying one bad withdrawal shows as one `4xx` route in `svc_http_requests_total{route="withdraw"}`.
3. Mitigation: none on the service. Fix or throttle the caller, or fund the account. Raise the threshold if the
   workload legitimately sits near zero balance.

## SvcUnitsConservedViolation

`svc_units_conserved_violations_total` is above 0: before applying a command the ledger found the stored state
breaking the conservation of units, refused the command and applied nothing. This is the one alert that means data
corruption, not load.

1. Stop writers to this instance and keep the evidence: `curl -s HOST:PORT/metrics`, the service log, a copy of the
   store.
2. Compare `svc_balance_units` with the event history to find the divergent entry. `svc_last_applied_unix_seconds`
   dates the last write that was applied.
3. Mitigation: repair or restore the store from the last good state, then restart the process; the counter resets to
   0 on restart, which resolves the alert. Do not restart first: it erases the signal.

## SvcTelemetryErrors

`increase(svc_telemetry_errors_total[10m]) > 0`: a telemetry call was dropped, either with a wrong number of label
values or because a series cap was hit. Must stay 0.

1. This is a code bug, not load. Find which family is misused: the typed table in `crates/app/src/telemetry.rs`
   fixes names and label keys, so look at recent changes to callers passing label values.
2. Check for label-value growth (a high-cardinality value reaching the series cap).
3. Mitigation: fix the caller and deploy. The dropped samples are lost; other metrics stay trustworthy but may undercount.

## SvcHttpHeadEvictions

The rate of `svc_http_head_evictions_total` is above 0 for 10 minutes: the registry of connections still reading
their request head is full, and the connection that received the fewest bytes is closed (no reply) to admit a newcomer.

1. Look for a slow-client flood: many connections from few sources, or an upstream proxy that holds sockets open.
   Compare with `rate(svc_http_requests_total[5m])`: real traffic dropping while evictions rise means clients are
   being starved.
2. Check the head limits in the service config (head table size and read timeouts).
3. Mitigation: block or rate-limit the offending source at the edge, lower the head read timeout, or raise the
   registry size if honest clients are slow.

## SvcMetricsAbsent

`absent(svc_build_info)` for 5 minutes: no scrape sample of the build-info gauge. The service exports it from the first
scrape, so absence means the target is down, unreachable or mis-configured, not "idle".

1. Is the process running? Check the orchestrator and the log for a start error (the service refuses to start
   without `SVC_AUTH_TOKEN`).
2. `curl -s HOST:PORT/metrics` from the scraper's network; check the scrape job target, port and network policy.
3. While this fires every other alert here is blind. Mitigation: restore the process or fix the scrape config.
