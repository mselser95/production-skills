#!/bin/sh
# secadmin.sh - runs in the one-shot `securityadmin` service: loads the security configuration (bootstrap/security/*.yml plus the
# generated internal_users.yml) into the security index with the admin client certificate. Waits for the node (TLS answers).
set -eu
mkdir -p /tmp/sec; cp /bootstrap/security/*.yml /tmp/sec/; cp /run/secrets/os_internal_users /tmp/sec/internal_users.yml
# a WALL-CLOCK deadline: a node that never answers TLS (security switched off, say) must fail in bounded time, not after N slow attempts
end=$(( $(date +%s) + 150 ))
while [ "$(date +%s)" -lt "$end" ]; do
  if timeout 40 /usr/share/opensearch/plugins/opensearch-security/tools/securityadmin.sh -cd /tmp/sec -icl \
      -cacert /run/secrets/os_ca -cert /run/secrets/os_secadmin_cert -key /run/secrets/os_secadmin_key -h opensearch -p 9200 >/tmp/sa.log 2>&1; then
    tail -n 3 /tmp/sa.log; exit 0
  fi
  sleep 2
done
cat /tmp/sa.log >&2; exit 1
