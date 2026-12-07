# service runbook

The service is one .NET process with an in-memory ledger; its metrics are in `observability/emitted-metrics.yaml`.
Alerts link to the headings below (`RUNBOOK.md#<heading>`).

## SvcCommandsRejectedRatioHigh

Meaning: for one job, over 10 minutes more than half of the ledger commands ended `outcome="rejected"` (a withdraw above the
balance, or a deposit past `MaxBalance`; HTTP 409), at more than 0.1 commands/s, for 15 minutes. Rejected is a normal outcome, so this is pressure
or a bad client, not by itself a fault.

1. `sum by (command, outcome) (rate(svc_commands_total[10m]))`: is it `withdraw` only? Compare with
   `svc_ledger_balance_minor`: a balance near zero explains every overdraft; a balance near `MaxBalance` explains rejected deposits.
2. A burst of `invalid` next to it points at a client sending bad amounts, not at the ledger.
3. Identify the caller from your edge or load-balancer logs before touching the service.

Mitigation: for rejected withdrawals, top up the balance if they are legitimate; rejected deposits mean the balance is at its `MaxBalance` limit, so topping up does not help; otherwise rate-limit or block the offending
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

Process model: the ledger and the counters live in this one process, so run ONE instance per ledger and read each
series per instance. Mitigation: restart or roll back to the last good revision. The ledger is in memory: a restart loses its state.
