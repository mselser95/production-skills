# Pulsar runbook

Thresholds in `alerts/pulsar.rules.yml` are starting points, not vendor numbers. One section per alert. Admin calls run
inside the broker container as the admin-step role (`docker exec <broker id> bin/pulsar-admin ...`; `conf/client.conf`
carries its token). Metrics: `printf 'header = "Authorization: Bearer %s"\n' "$(cat <token file>)" | curl -K - http://127.0.0.1:8080/metrics/` (the token on curl's stdin, never on argv) (trailing slash).

Known behaviours measured on 4.2.5: the metrics endpoint is unauthenticated by default and this module turns that off
(`authenticateMetricsEndpoint=true`); the broker refuses a backlog size quota above the namespace retention size.

## PulsarDown
`up == 0` for 1m: the broker is down, or the scrape token is rejected (expired token: HTTP 401 in the Prometheus target
page). Check `docker ps`, `docker logs <id>`, disk on the data volume, and the token expiry (`pulsar tokens` subjects
carry `--expiry-time`: admin and broker tokens are 30 days, app tokens 90 days, see `bootstrap/init.sh`). Data lives in
the data volume (a tmpfs in dev): never delete it to "fix" a crash loop.

## PulsarBacklogGrowing
A subscription holds over 1000 unacknowledged-or-undelivered messages and the backlog keeps rising for 10m. Look at
`pulsar-admin topics stats <topic>` (per-subscription `msgBacklog`, `unackedMessages`, `msgRateOut`): consumers dead,
slow, or fewer than partitions. Fix the consumer (scale it, speed up its handler). The namespace backlog quota
(`producer_exception` on shop/orders) will make producers FAIL once it is hit: that is the safety, not the cure.

## PulsarUnackedHigh
Messages were delivered and neither acked nor nacked, or the subscription is blocked on unacked messages
(`blockedSubscriptionOnUnackedMsgs`). A consumer that never acks stalls its subscription at the receiver-queue limit.
Find the consumer (`topics stats` -> `consumers`), look for handler hangs. Nack with a delay or `reconsumeLater` instead
of silently dropping; `pulsar-admin topics skip` / `clear-backlog` is data loss: confirm with the owner first.

## PulsarStorageHigh
A namespace stores over 3 GiB. Retention keeps ACKED messages for the namespace's time/size
(`pulsar-admin namespaces get-retention <ns>`), the backlog holds UNACKED ones (`get-backlog-quotas`). Which one
grows? A stalled subscription pins ledgers; an over-large retention hoards them. Lower retention in
`namespaces/namespaces.json` and re-run `bootstrap/apply.sh`, or fix the stalled consumer. Add bookie disk before the
volume is full: a full bookie turns the broker read-only for writes.

## PulsarDeadLetters
Messages exhausted `max_redeliver_count` (3) and went to `events-dlq`. Read them: `pulsar-admin topics peek-messages
persistent://shop/orders/events-dlq --count 5 --subscription dlq-audit`. Fix the cause (a poison payload, a bug), then
replay by re-producing from the DLQ to the source topic with the app's tooling. Never purge the DLQ before the cause is
understood. The retry topic (`events-retry`) carries `reconsumeLater` deliveries: a growing retry backlog means the
downstream is failing before the DLQ threshold.
