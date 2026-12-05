# NATS runbook

Thresholds in `alerts/nats.rules.yml` are starting points, not vendor numbers. One section per
alert. Monitoring endpoints are on the server's loopback: use `docker exec <server> wget -qO-
http://127.0.0.1:8222/jsz` (or `/varz`, `/healthz`).

Known quirk: the exporter reports `gnatsd_varz_jetstream_config_sync_interval` as 120s even with
`sync_interval: always` (observed on 2.15.3), so it cannot prove the fsync setting. The gate checks
`conf/server.conf` instead; a running server must be restarted after changing it.

## NatsDown
`up == 0` or `/healthz` not ok for 1m. Check the container (`docker ps`, `docker logs`), disk full
on `/data`, and a bad config (`nats-server -t -c`). With `max_file_store` reached the server stays
up but rejects writes: see NatsJetStreamStorageHigh. Data lives in the `nats-data` volume; never
delete it to "fix" a crash loop; restore from a stream snapshot if a stream is lost.

## NatsSlowConsumers
A core NATS subscriber could not keep up and was disconnected (`write_deadline`). Find it in
`/connz?sort=pending_bytes`. Fix the subscriber (faster handler, queue group, or JetStream
instead of core). Raising limits hides the problem.

## NatsJetStreamStorageHigh
Stored bytes above 80% of `max_file_store` for 10m. Look at `nats stream report`: which stream is
growing, whether `max_age`/`max_bytes` fit the load, whether a consumer stalled on a work queue.
Raise `max_file_store` (restart) or lower stream limits. `discard: old` drops the oldest messages
when a stream reaches its limit: confirm that is acceptable for that stream.

## NatsConsumerLagGrowing
`num_pending` over 1000 and rising for 10m. Check the consumer's workers are alive and acking,
`ack_pending` against `max_ack_pending` (a full window stalls delivery), and handler latency
against `ack_wait`. Scale workers on the same durable pull consumer.

## NatsConsumerRedeliveries
Messages are being redelivered: handlers fail, are slower than `ack_wait`/backoff, or nack. Find
the failing subject with `nats consumer info`. After `max_deliver` attempts the message goes to
the DLQ (NatsDeadLetters).

## NatsDeadLetters
A message exhausted `max_deliver`. The DLQ stream holds the advisory (`stream`, `consumer`,
`stream_seq`). Read it with `nats stream get DLQ <seq>`, fetch the original from the source
stream by `stream_seq`, fix the cause, republish with a NEW `Nats-Msg-Id`, then purge the handled
advisories. If the DLQ stream did not exist when the failure happened the advisory is lost.

## NatsConnectionsHigh
Connections above 80% of `max_connections`. Look for leaking clients in `/connz` (many from one
IP or name). Raise the limit only after the leak is excluded.

## NatsApiErrors
JetStream API errors rising: clients using missing streams/consumers, exceeding account limits, or
hitting `max_ack_pending`. See `/jsz` and the server log around the first error.
