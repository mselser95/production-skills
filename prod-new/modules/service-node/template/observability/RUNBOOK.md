# service runbook

The service is one Node process with an in-memory ledger; its metrics are in `observability/emitted-metrics.yaml`.
Alerts link to the headings below (`RUNBOOK.md#<heading>`). The image runs `node src/main.ts` directly: no cluster,
no worker processes, no process manager, so one container has one metrics registry and one scrape reaches all of it.
Metrics are per process: every replica counts its own commands from zero and its own ledger, and the expressions sum
the replicas by `job`. A restart resets that replica's counters (a counter reset, which `rate()` handles). If you wrap
the service in a cluster or a process manager, each worker would hold its own registry and a scrape would reach only
one of them, so these ratios would be taken from a sample; do not do that without a per-worker scrape.

## SvcCommandsRejectedRatioHigh

Meaning: for one job, over 10 minutes more than half of the ledger commands ended `outcome="rejected"` (a withdrawal
above the balance, HTTP 409 insufficient_funds, or a deposit that would push the balance over the bound, HTTP 400
amount_limit_exceeded), at more than 0.1 commands/s, for 15 minutes. Rejected is a
normal outcome, so this is pressure or a bad client, not by itself a fault.

1. `sum by (command, outcome) (rate(svc_commands_total[10m]))`: split the rejected share by `command`. `withdraw`
   rejected is an overdraft (insufficient_funds): compare with `svc_ledger_balance_minor`, a balance near zero explains
   it. `deposit` rejected is a deposit that would push the balance over the bound (amount_limit_exceeded): a balance
   near the bound explains it. The metric does not carry the cause; the HTTP status in your edge logs does (409 vs 400).
2. A burst of `invalid_amount` next to it points at a client sending bad amounts, not at the ledger.
3. Identify the caller from your edge or load-balancer logs before touching the service.

Mitigation: top up the balance if the withdrawals are legitimate; otherwise rate-limit or block the offending
client. Restarting does not help: the ledger and the counters restart from zero, and the ledger state is lost.

## SvcMetricsAbsent

Meaning: `svc_build_info` has no series for 5 minutes: the process is down, or Prometheus cannot scrape `/metrics`.
All other alerts are blind meanwhile. As shipped this is FLEET-WIDE: every service template exports `svc_build_info`,
so on a shared Prometheus it fires only when every service is gone. Put your job matcher in the expr
(`absent(svc_build_info{job="<your job>"})`); per-instance liveness is the scraper's `up`.

1. Is the process running? `curl -s localhost:PORT/healthz`, `docker ps` / `kubectl get pods`, and the log for
   a boot error (a bad environment variable is named in the error, never its value).
2. Process up, `/metrics` fine: the scrape target, network policy or service discovery changed.
3. Many revisions flapping show as several `svc_build_info{revision}` series: a crash loop, check restarts.

Mitigation: restart or roll back to the last good revision. The ledger is in memory: a restart loses its state.
