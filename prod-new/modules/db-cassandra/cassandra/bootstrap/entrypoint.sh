#!/bin/bash
# entrypoint.sh - starts Cassandra as uid 999 with the shipped cassandra.yaml, JMX remote AUTHENTICATED (never published; the
# JMX client is the exporter / nodetool inside the same network namespace, addressed as 127.0.0.1).
set -eu
umask 077
R=/run/cass; S=/run/secrets
listen=$(hostname -i | awk '{print $1}')
sed "s/@LISTEN@/$listen/g; s/@KEYSTORE_PASSWORD@/$(cat "$S/cassandra_keystore_password")/" /conf/cassandra.yaml > "$R/cassandra.yaml"
{ for u in monitor backup admin; do printf '%s ' "$u"; cat "$S/cassandra_jmx_${u}_password"; echo; done; } > "$R/jmxremote.password"
cp /conf/jmxremote.access "$R/jmxremote.access"
chmod 0400 "$R/jmxremote.password" "$R/jmxremote.access"
export LOCAL_JMX=no
export JVM_EXTRA_OPTS="-Dcassandra.config=file://$R/cassandra.yaml -Djava.rmi.server.hostname=127.0.0.1 -Dcom.sun.management.jmxremote.password.file=$R/jmxremote.password -Dcom.sun.management.jmxremote.access.file=$R/jmxremote.access"
exec /opt/cassandra/bin/cassandra -f
