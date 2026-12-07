#!/bin/sh
# healthcheck.sh - green only when the node answers over VERIFIED TLS to the monitoring client certificate with cluster status
# green or yellow (single node: yellow is normal when an index has replicas). No password anywhere.
set -eu
curl -sf --max-time 5 --cacert /run/secrets/os_ca --cert /run/secrets/os_monitor_cert --key /run/secrets/os_monitor_key \
  "https://localhost:9200/_cluster/health?local=true" | grep -Eq '"status":"(green|yellow)"'
