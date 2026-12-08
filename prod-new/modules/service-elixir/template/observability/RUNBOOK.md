# service runbook

The service is one Erlang VM (Elixir) with an in-memory ledger and an in-memory journal; its metrics are in `observability/emitted-metrics.yaml` and are scraped from `GET /metrics` (hand-written Prometheus text exposition).
Alerts link to the headings below (`RUNBOOK.md#<heading>`). One container is one process with one metrics registry, so one scrape reaches all of it.
Metrics are per process: every replica counts its own commands from zero and its own ledger, and the expressions sum the replicas by `job`.
A restart resets that replica's counters (a counter reset, which `rate()` and `increase()` handle). Restarting loses the in-memory ledger and journal: the template's `MemoryStore` is process-lifetime only.

## SvcCommandsRejectedRatioHigh

Meaning: for one job, over 10 minutes more than half of the ledger commands ended `outcome="rejected"` (a withdrawal above the balance, or a deposit that
would push the balance over the bound), at more than 0.1 commands/s, for 15 minutes. Rejected is a normal outcome, so this is pressure or a bad client, not by itself a fault.

1. `sum by (command, outcome) (rate(svc_commands_total[10m]))`: split the rejected share by `command`. `withdraw` rejected is an overdraft: compare with
   `svc_ledger_balance_minor`, a balance near zero explains it. `deposit` rejected is a deposit that would push the balance over the bound.
2. The metric does not carry the cause; the HTTP status in your edge logs does. Identify the caller from your edge or load-balancer logs before touching the service.

Likely causes: legitimate withdrawals above the balance, or a client retrying a refused command. Fix: top up the balance if the withdrawals are legitimate; otherwise rate-limit or block the offending client.
Do not: restart the service to clear it. Restarting loses the in-memory ledger and journal: the template's `MemoryStore` is process-lifetime only.

## SvcCommandsInvalidRatioHigh

Meaning: for one job, over 10 minutes more than half of the ledger commands ended `invalid` (an unparseable, zero or over-the-bound amount; HTTP 400), at more than 0.1 commands/s, for 15 minutes.

1. `sum by (command, outcome) (rate(svc_commands_total[10m]))`: confirm the share is `outcome="invalid"`.
2. Find the caller in your edge logs: the amount is the caller's, the service validates it and refuses it before touching the ledger.

Likely causes: a client bug (wrong unit, a float where an integer is required), a bad deploy of a caller. Fix: fix or roll back the caller. Do not: loosen the validation to make the alert go quiet.

## SvcCommandsFailedRatioHigh

Meaning: more than 5% of the ledger commands of a job ended `outcome="failed"` over 10 minutes, at more than 0.1 commands/s, for 5 minutes. `failed` means the journal append threw:
nothing was applied, the state is unchanged, and the caller got a server error (HTTP 503 `journal unavailable`).

1. `sum by (command) (rate(svc_commands_total{outcome="failed"}[10m]))`, and the log lines `request failed` and `ledger unavailable` (the answer to a failing append is HTTP 503 `journal unavailable`).
2. Look at the journal: the durable `EventStore` your service plugs in (disk full, connection lost, a lock). The template's in-memory journal cannot fail by itself.
3. A caller's retry with the same id is safe: a failed command was not applied and its id was not recorded.

Likely causes: the journal store is full, unreachable or read-only. Fix: restore the store; failed commands can be retried with the SAME id. Do not: restart in a loop or delete journal entries to free space.

## SvcJournalAppendFailing

Meaning: at least one command ended `outcome="failed"` in the last 10 minutes, for 2 minutes. This is the low-traffic twin of SvcCommandsFailedRatioHigh (the ratio alert needs 0.1 commands/s).

1. `increase(svc_commands_total{outcome="failed"}[10m])` by `command`; the log lines `request failed` and `ledger unavailable` (the answer to a failing append is HTTP 503 `journal unavailable`).
2. Same checks as SvcCommandsFailedRatioHigh: the journal store first.

Likely causes and fix: as SvcCommandsFailedRatioHigh. Do not: treat one failure as noise when the store is degraded; the next command can fail too.

## SvcNotReady

Meaning: `svc_ready` is 0 (the process answers `/readyz` 503) for 5 minutes. `svc_ready` is 1 exactly when `/readyz` is 200: the writer has recovered AND the service is not draining.
The service is not serving commands meanwhile.

1. `curl -s -i localhost:PORT/readyz` names the state in its body: `recovering` (the writer is folding the journal, or waiting on it) or `draining`.
2. `recovering` for minutes is a recovery that is slow or stuck, not a failed one: this template starts the listener first and the writer recovers behind it, so the state IS visible on the scrape. A journal read that hangs or a very long journal looks like this; the store's own metrics and logs say which.
   A corrupt journal does not look like this for long: see `Corrupt journal at boot` below.
3. `draining` is the SIGTERM window (`SVC_DRAIN_MILLIS`, at most a minute): it ends with the VM stopping, so five minutes of it means the stop is stuck.

Likely causes: a slow or unreachable journal store at boot, a very large journal. Fix: restore or speed up the store and let the recovery finish; a stuck drain: replace the instance.
Do not: force readiness on: a writer that has not finished folding the journal would answer from an empty ledger. Do not restart repeatedly: every restart folds the whole journal again from the start.

## Corrupt journal at boot

There is no alert of its own for this, and no `svc_recovery_failed` series: the service does not stay up. A journal entry the core refuses (an invalid event, an overdraft, a deposit past the cap) stops the writer with `{:journal_refused, index, id}` (the entry's 0-based position and id, never an amount).
The supervisor restarts the writer, it folds the same journal and stops again, until the restart intensity is exceeded and the whole tree and the VM stop. The service never serves a partial ledger; what you see is `svc_ready 0` for a few seconds at most, then `SvcMetricsAbsent` (the target is gone, or flapping while your orchestrator restarts it).

1. The log of the failed start: the error names `journal_refused` with the index and id.
2. Inspect that entry in the durable store.

Fix: a restart CANNOT repair a corrupt journal, it reads the same journal and stops the same way. Repair or replace the journal itself, then roll the process.
Do not: loop restarts hoping it recovers, skip the offending entry (the balance would be silently wrong), or point the service at an empty journal (it would serve a zero balance).

## SvcMetricsAbsent

Meaning: `svc_build_info` has no series for 5 minutes: the process is down, or Prometheus cannot scrape `/metrics`. All other alerts are blind meanwhile. As shipped this is FLEET-WIDE:
every service template exports `svc_build_info`, so on a shared Prometheus it fires only when every service is gone. Put your job matcher in the expr
(`absent(svc_build_info{job="<your job>"})`); per-instance liveness is the scraper's `up`.

1. Is the process running? `curl -s localhost:PORT/healthz`, `docker ps` / `kubectl get pods`, and the log for a boot error (a bad environment variable is named in the error, never its value).
2. Process up, `/metrics` fine: the scrape target, network policy or service discovery changed.
3. Several `svc_build_info{revision}` series for one job: a rollout in progress. A crash loop shows as restarts in your orchestrator and a target that flaps.
4. A corrupt journal stops the writer, then the supervision tree and the VM (see `Corrupt journal at boot` under SvcNotReady): the orchestrator restarts it in a loop and the target is absent or flapping.

Likely causes: the process crashed or was never started, a wrong port or network policy. Fix: restart or roll back to the last good revision. Restarting loses the in-memory ledger and journal: the template's `MemoryStore` is process-lifetime only.
Do not: widen the alert's matcher to silence it.
