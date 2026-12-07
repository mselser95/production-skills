# service runbook

One FrankenPHP worker thread per pod (`docker/Caddyfile`, `num 1`) holds every metric in memory. Alerts link to the headings
below (`RUNBOOK.md#<heading>`). Three facts shape how to read them.

- `job` and `instance` are the only labels the ratio alerts keep: the scrape job and the scraped pod. Every language template exports the same
  `svc_*` names, so the aggregation by `(job, instance)` keeps services that share a Prometheus apart. The series are per worker, never summed across pods by
  the exporter: a replica set is several `instance` values.
- The worker exits after `APP_MAX_REQUESTS` requests (default 1000), and a new worker starts with every counter at 0. The counters never
  reset per request, only per worker. `rate()` treats the drop as a counter reset, so the ratios stay right; at low traffic the
  increments between the last scrape and the exit are lost, which can hide a short burst. `increase()` over hours undercounts for the same
  reason.
- No test asserts the label VALUES. `tests/Contract/ObservabilityTest.php` compares `observability/emitted-metrics.yaml` with a real
  scrape for names, types and label NAMES only. That `status` is the full code string (`"500"`, not `5xx`) and that `outcome` is one of
  applied, duplicate, rejected, invalid come from reading `src/Shell/Observability/OtelTelemetry.php` and `src/Orchestration/Outcome.php`.
  Also unproven by any test: that `svc_build_info` survives a second scrape.

## SvcHttp5xxRatioHigh

Meaning: more than 5% of the API requests one instance answered over 5 minutes were status 500-599, with at least 0.05 API requests/s (an idle
instance never alerts). The routes `/healthz`, `/readyz` and `/metrics` are excluded (`route!~"/(healthz|readyz|metrics)"`): the route label is the
request path (`Router.php`), a scrape alone is about 0.07 requests/s, and the `/readyz` 503 while draining (`APP_DRAIN_FILE`) is expected. A 500 is
the `ErrorBoundary` turning any uncaught throwable into `{"error":"internal"}`.

1. Which statuses and routes: `sum by (route, status) (rate(svc_http_requests_total{instance="<i>",status=~"5.."}[5m]))`. A 503 on one
   route set means draining or a failed dependency; a 500 means a bug or a bad deploy.
2. The cause is in the structured log of that pod (the message and trace of the throwable are logged, never returned). Find the trace id
   in the log line and open the span in the trace backend.
3. Did a deploy go out? Compare `svc_build_info{instance="<i>"}` (label `revision`) across instances: a 5xx confined to the new revision is a bad release.

Mitigation: roll back to the previous revision. Do not delete a pod to clear it before reading the ledger's durability: the shipped
event log is `MemoryEventLog`, so a restarted pod starts with an empty ledger. If every route answers 503 the pod is draining: wait for the pre-stop hook or remove the flag file.

## SvcCommandsRejectedRatioHigh

Meaning: over 10 minutes more than half of the ledger commands (`deposit`, `withdraw`) on one instance ended `rejected`, with at least
0.05 commands/s. A rejected command is a withdraw refused for insufficient funds: callers pushing overdrafts. It is business pressure, not
a service fault, hence severity warning. `invalid` (bad amount) and `duplicate` (replayed id) are other outcomes and do not count here.

1. Split by outcome: `sum by (command, outcome) (rate(svc_commands_total{instance="<i>"}[10m]))`. Rejected on `withdraw` only is overdraft;
   a high `invalid` share would show callers sending bad input instead.
2. Compare with `svc_ledger_balance_minor` (the balance after the last admitted command): a balance near 0 explains the rejections.
3. Is one caller retrying? A burst after a worker recycle can inflate the share briefly (counters restart at 0, see above).

Mitigation: tell the owning caller; there is nothing to restart. If the balance is wrong, that is a ledger incident, not this alert.

## SvcMetricsAbsent

Meaning: `absent(svc_build_info)` held for 5 minutes: no scraped target exposes the series at all. It is FLEET-WIDE: every service built from these
templates exports the same name, so any one of them hides the outage of another. Add your job matcher (`absent(svc_build_info{job="<this service>"})`)
in your Prometheus copy of the rule; the shipped expression is unscoped so its promtool case runs. `svc_build_info` is a gauge set once when
a worker boots, so absence means no worker answered `/metrics` (or the scrape job is gone). The alert cannot name the instance.

1. Is the scrape target up: `up{job="<this service>"}`; no series means the job or target discovery is gone, 0 means the pod is down or
   unreachable (network policy, port).
2. Pods: running and ready? A crash loop on config shows the validation error in the log (config is validated once at start).
3. `curl` the pod `GET /metrics`: if it answers without `svc_build_info`, the series did not survive a scrape. No test proves it does;
   this would be a telemetry bug, report it with the SDK version.

Mitigation: restore the pod or the scrape job. Until then every other alert on this service is blind as well.
