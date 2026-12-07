# service runbook

Alerts link to the headings below (`RUNBOOK.md#<heading>`). The rules are in `alerts/svc.rules.yml`, tested by
`alerts/svc.rules.test.yml`. Series and labels are defined by `emitted-metrics.yaml`. Scrape with
`curl -s HOST:PORT/metrics | grep '^svc_'`. The service exports three series only: `svc_commands_total{command,outcome}`,
`svc_build_info{revision}` and `svc_ledger_balance_minor`; it exports no HTTP metric, so the HTTP reply codes are not visible in Prometheus.

Process model: ONE process, one registry, a thread per connection (`ThreadingHTTPServer`, `adapters/inbound/http_server.py:197`;
`serve_forever` in a thread, `__main__.py:94`). Every metric lives in that process, and so does the ledger: the store is IN MEMORY
(`InMemoryEventStore`, `__main__.py:64`), so a restart empties the ledger and resets every counter and the gauge. A generated
service with a durable store changes the mitigations below. If you move the service behind a pre-fork server (gunicorn or uvicorn
with several workers), each worker has its OWN registry and ledger, a scrape reaches one worker at random, and the counters
jump between workers: the ratios below become noise, so keep one worker per scrape target or aggregate in the application first.

## SvcCommandsRejectedRatioHigh

More than half of the ledger commands of one scrape job, over 10 minutes, ended `outcome="rejected"` (`svc_commands_total`),
at more than 0.1 commands/s. The service counts `rejected` only for `InsufficientFunds` (a withdrawal above the balance) and
for `AmountLimitExceeded` raised while applying (a deposit that would push the balance over the bound)
(`app/ledger_service.py:78-79`). It is a business refusal; the HTTP reply is 409 for insufficient funds and 400 for the overflow
(`adapters/inbound/http_api.py:160-163`). A store failure is NOT counted as `rejected`: it raises before any counter is touched.

1. Split by command: `sum by (command) (rate(svc_commands_total{outcome="rejected"}[10m]))`. `withdraw` is overdraft pressure;
   `deposit` is the balance reaching its upper bound.
2. Compare the balance: `svc_ledger_balance_minor` near 0 explains overdrafts; a service restarted recently has an empty
   ledger (balance 0), so every withdrawal is refused until deposits arrive (`svc_build_info` shows the running `revision`).
3. Mitigation: none on the service; fund the account or fix or throttle the caller. Raise the threshold if the workload
   legitimately sits near zero balance.

## SvcCommandsInvalidRatioHigh

More than half of the ledger commands of one scrape job, over 10 minutes, ended `outcome="invalid_amount"`, at more than 0.1
commands/s. The amount could not be parsed, was zero, or was above the per-amount bound (`app/ledger_service.py:72-73`;
`Amount.parse` raises `AmountLimitExceeded` for an oversize amount, which is an `InvalidAmount`, `domain/errors.py:20`). The HTTP
reply is 400 `invalid_request`. This is the caller's input, never a fault in the ledger.

1. Split by command: `sum by (command) (rate(svc_commands_total{outcome="invalid_amount"}[10m]))`.
2. Find the caller by its request log; a deploy of a client that changed its amount format is the usual cause (`svc_build_info`
   shows the revision of THIS service, so check the client's deploys, not only ours).
3. Mitigation: fix or roll back the client, or rate-limit it at the edge. Nothing is applied by an invalid command, so no data repair is needed.

## SvcMetricsAbsent

`absent(svc_build_info)` for 5 minutes: no scraped sample of the build-info gauge from ANY instance. It is
fleet-wide as shipped: every language template exports `svc_build_info`, so on a shared Prometheus one dead service does NOT fire
it, and with several instances scraped neither does one dead instance. Put your job matcher in the expr before loading it:
`absent(svc_build_info{job="<your job>"})`; per-instance liveness is the scraper's own `up == 0`. The service sets the gauge at
start (`__main__.py:65`), so absence means every matching target is down, unreachable or mis-configured, not "idle".

1. Is the process running? Check the orchestrator and the log for a start error (the service refuses to start with a missing
   or short `SVC_API_TOKEN`, exit 2).
2. `curl -s HOST:PORT/metrics` from the scraper's network; check the scrape job target, port and network policy.
3. While this fires every other alert here is blind. Mitigation: restore the process (it starts with an empty ledger) or fix the scrape config.
