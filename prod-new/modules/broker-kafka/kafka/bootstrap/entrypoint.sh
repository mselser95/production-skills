#!/bin/sh
# entrypoint.sh - format KRaft storage on first start (with the SCRAM users admin and exporter) then start Kafka.
# Passwords come from docker secrets. `--add-scram` puts them on this process's command line for the
# one-shot format only; the server process never sees them. DEV only (single node, --standalone).
set -eu
conf=/etc/kafka/conf/server.dev.properties   # fixed: no env or argument may name another file
if [ ! -f /var/lib/kafka/data/meta.properties ]; then
  /opt/kafka/bin/kafka-storage.sh format --config "$conf" --cluster-id "${CLUSTER_ID:?}" --standalone \
    --add-scram "SCRAM-SHA-512=[name=admin,password=$(cat /run/secrets/kafka_admin_password)]" \
    --add-scram "SCRAM-SHA-512=[name=exporter,password=$(cat /run/secrets/kafka_exporter_password)]"
fi
exec /opt/kafka/bin/kafka-server-start.sh "$conf"
