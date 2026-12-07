#!/bin/bash
# alter-probe.sh - what happens when the migration role goes AROUND the runner and alters the keyspace's replication with cqlsh?
# Prints ACCEPTED or REFUSED: <reason>. The live script then reads the replication back and compares it with the pinned value.
set -u
# shellcheck source=/dev/null
. /bootstrap/lib.sh
cq_prep app_migrator "$S/cassandra_migrator_password"
if cq app_migrator -e "ALTER KEYSPACE app WITH replication = {'class': 'NetworkTopologyStrategy', 'datacenter1': 2};" > "$CQD.alter.out" 2>&1; then
  echo ACCEPTED
else
  echo "REFUSED: $(tr '\n' ' ' < "$CQD.alter.out" | cut -c1-140)"
fi
