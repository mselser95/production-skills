# RUNBOOK - Kafka unit

One `## <Alert>` section per alert in `alerts/kafka.rules.yml` (checked by `scripts/kafka-check.sh`). Tools below are the
broker image's own `kafka-*.sh`, run inside the container with `--command-config /etc/kafka/conf/client-admin.properties`.

Scrape jobs: `kafka-jmx` (javaagent, port 9404) and `kafka-exporter` (port 9308). Metric names are ours (see jmx-exporter.yml).

## Alerts

## KafkaUnderReplicatedPartitions

Signal: `kafka_server_under_replicated_partitions`.

A follower fell behind or a broker is gone. Check `kafka-topics.sh --describe --under-replicated-partitions`, broker logs and disk/network of the lagging broker. Page only if it persists.

## KafkaUnderReplicatedPartitionsPersistent

Signal: `kafka_server_under_replicated_partitions`.

Same signal for 15 minutes: redundancy is gone and one more failure loses availability or data. Restore the broker, or reassign replicas (`kafka-reassign-partitions.sh`). Do not restart brokers blindly: a rolling restart with an under-replicated partition can take it offline.

## KafkaOfflinePartitions

Signal: `kafka_controller_offline_partitions`.

Some partitions have no leader: producers and consumers of them fail. Find them with `--unavailable-partitions`, bring the replica brokers back. Never enable unclean election to get out of it without accepting data loss.

## KafkaNoSingleActiveController

Signal: `kafka_controller_active_controller_count`.

The sum over controllers is not 1: 0 means no quorum leader (lost a controller majority), 2 means a split view. Check `kafka-metadata-quorum.sh describe --status` and the controller listener TLS. With the quorum lost no metadata change is possible.

## KafkaUnderMinIsr

Signal: `kafka_server_under_min_isr_partitions`.

In-sync replicas fell below min.insync.replicas: producers using acks=all get NotEnoughReplicas. This is the durability guard working; fix the replicas, do NOT lower min.insync.replicas.

## KafkaUncleanLeaderElection

Signal: `kafka_controller_unclean_leader_elections_total`.

A replica that was not in sync became leader: committed records may be lost. unclean.leader.election.enable must be false everywhere (checked statically). Find the topic override with `kafka-configs.sh --describe`, reset it, then reconcile downstream consumers.

## KafkaConsumerLagGrowing

Signal: `kafka_consumergroup_lag`.

Lag is above 1000 and still growing for 10 minutes (placeholder numbers: derive from the topic SLO). Check the consumer is alive (`kafka-consumer-groups.sh --describe --group G`), a poison record (see the dlq topic), and handler time against max.poll.interval.ms.

## KafkaProduceLatencyHigh

Signal: `kafka_network_request_total_time_ms_p99`.

Produce p99 above 500 ms for 10 minutes (placeholder). Look at disk latency, ISR shrinks, request queue time and quotas.

## KafkaIsrShrinkWithoutExpand

Signal: `kafka_server_isr_shrinks_total`.

ISRs shrink and do not recover: a follower is slow or cut off. Same first steps as KafkaUnderReplicatedPartitions.

## KafkaBrokerDown

Signal: `up{job="kafka-jmx"}`.

The JMX target of a broker is not scraped. Check `docker logs` / pod status, the javaagent port and the log directory volume.

## KafkaExporterDown

Signal: `up{job="kafka-exporter"}`.

kafka_exporter is down: group lag and topic offsets are blind. Check its SCRAM login (user `exporter`), the CA file and that the broker is reachable.

## Procedures

### SCRAM credential rotation
`kafka-configs.sh --alter --entity-type users --entity-name svc-x --add-config 'SCRAM-SHA-512=[password=NEW]'`, roll the client, then nothing to revoke (the old password is overwritten). The first admin is created at storage format time (`--add-scram`); rotate it the same way with an existing super user.

### Topic changes
Edit `topics/topics.yaml`, let CI run the topics check, then `bootstrap/apply.sh`; `bootstrap/apply.sh drift` must print `ok`. Partitions only grow. Never create a topic by hand.

### Rolling upgrade
Upgrade one broker at a time, controllers first; finalize `metadata.version` last with `kafka-features.sh upgrade --metadata <v>` (hard to downgrade). NOT run locally.

### Backup and DR
Kafka is a replicated log, not a backup: RF 3 and min ISR 2 are the durability. Cross-region DR needs MirrorMaker 2 or tiered storage; controller-quorum loss recovery uses a copy of `__cluster_metadata`. Neither is provable in this dev stack.

### Disk full
Alert needs node_exporter/cAdvisor (not in this stack). Free space by lowering retention.ms in topics.yaml and applying, never by deleting segment files.
