# RabbitMQ runbook

Thresholds in `alerts/rabbitmq.rules.yml` are starting points, not vendor numbers. One section per
alert. The broker has no plaintext listener: use `docker exec <broker> rabbitmqctl ...` and
`rabbitmq-diagnostics ...` (they talk to the node, not to AMQP). The metrics endpoint is
`http://127.0.0.1:15692/metrics` INSIDE the broker container (`docker exec <broker> wget -qO- ...`);
per-queue series come from `/metrics/detailed?family=queue_coarse_metrics`.

## RabbitDown
`up == 0` for 1m on the `rabbitmq` or `rabbitmq-detailed` job. Check the container (`docker ps`,
`docker logs`), then `rabbitmq-diagnostics check_running`. Causes: crash loop on a bad
`conf/rabbitmq.conf` or `definitions.json` (the log names the key), a full disk, a memory kill (container
`mem_limit` vs `vm_memory_high_watermark.absolute`). Data lives in the `rabbitmq-data` volume: never delete it to
"fix" a crash loop. A quorum queue on a single node has no second copy.

## RabbitMemoryAlarm
`rabbitmq_alarms_memory_used_watermark == 1`: the node crossed `vm_memory_high_watermark.absolute` and
EVERY publishing connection is blocked (consumers keep working, which is how it drains). Look at
`rabbitmq-diagnostics memory_breakdown`: a deep queue backlog is the usual cause. Fix the consumers, not the
watermark; raising it to the container limit risks an OOM kill. Publishers see `connection.blocked`.

## RabbitDiskAlarm
`rabbitmq_alarms_free_disk_space_watermark == 1`: free disk fell below `disk_free_limit.absolute` and every
publisher is blocked. Free space (queue backlog, quorum WAL under `/var/lib/rabbitmq`) or grow the volume.
Do not lower the limit: the WAL needs several times its size free during compaction.

## RabbitFileDescriptorsHigh
Open file descriptors above 80% of `rabbitmq_process_max_fds`: connection churn or a leak. Check
`rabbitmqctl list_connections` per client; fix the client's pooling (one connection, many channels).

## RabbitReadyBacklogGrowing
Ready messages in a queue above 1000 and still growing for 10m: consumers are too slow, down, or blocked.
`rabbitmqctl list_consumers -p app`; check `RabbitUnackedStuck` and `RabbitRedeliveries` first. The queue is
bounded by `max-length` with `overflow: reject-publish`, so a full queue makes publishers see a nack,
never a silent loss.

## RabbitUnackedStuck
More than 100 unacknowledged messages while the ack rate is 0 OR the ack series is absent, for 10m (`unless` on presence, so a missing series cannot hide a stuck consumer): consumers hold deliveries and do
not ack. After `consumer_timeout` (600000 ms) the broker closes the channel (PRECONDITION_FAILED) and the
messages return to the queue. Find the stuck handler (a deadlock, a long call without a timeout).

## RabbitRedeliveries
Redelivered messages (`rabbitmq_global_messages_redelivered_total`, which survives channel closes, unlike the `rabbitmq_channel_*_total` sums) in the last 10m, sustained 5m: a consumer rejected, crashed before acking, or hit
`consumer_timeout`. Redelivery is normal at-least-once behaviour but a steady rate means a poison message
or a flapping consumer; after `delivery-limit` (5) redeliveries the message goes to `orders.dead`.

## RabbitDeadLetters
Severity ticket, after 5m (a poison message is parked, not lost; the page-worthy case is the queue filling, below). `orders.dead` is not empty: a message exhausted `delivery-limit` on `orders.work`. Inspect it as admin
(never as the app user, which cannot read it): the `x-first-death-reason` header says `delivery_limit` and
`x-first-death-queue` names the origin. Fix the consumer bug, then republish the message or discard it by
hand. Do not auto-requeue: that recreates the loop the limit exists to stop.
Watch the size too: with at-least-once dead-lettering the broker keeps a dead letter in the SOURCE queue
(`orders.work`) until `orders.dead` has confirmed it, so a full or unconsumed `orders.dead` (max-length 100000,
`reject-publish`) leaves its messages occupying `orders.work`, counting against its length limits and able to
block it: drain or redrive `orders.dead` before it fills, and treat a growing `RabbitReadyBacklogGrowing` on
`orders.work` together with a non-empty `orders.dead` as this case.

## RabbitPublishConfirmsStuck
More than 100 published messages wait for a publisher confirm for 10m: the broker is slow (disk, quorum
replication), or a memory/disk alarm blocks publishing (see those alerts). A publisher that does not wait
for confirms never sees this: use confirms and treat an unconfirmed message as not sent.

## RabbitRaftElections
More than 3 Raft elections in 15m in a `ra_system` (`coordination` = metadata store, `quorum_queues` =
queue replicas): leadership is flapping. On a single node this means restarts; on a cluster look for network
partitions or overloaded nodes (`rabbitmq-diagnostics check_if_node_is_quorum_critical`).
