#!/bin/bash
# init.sh - run inside the tools container: create the superuser from its secret file, keyspaces, ledger, roles and grants,
# then DROP the default cassandra/cassandra role. Idempotent: reruns converge (CREATE IF NOT EXISTS + ALTER ROLE for rotation).
set -eu
# shellcheck source=/dev/null
. /bootstrap/lib.sh
mkdir -p /tmp/init; chmod 0700 /tmp/init
printf 'cassandra\n' > /tmp/init/default.pw; chmod 0600 /tmp/init/default.pw
cq_prep cassandra /tmp/init/default.pw
cq_prep admin
who=
for _ in $(seq 1 60); do
  if cq admin -e 'SELECT now() FROM system.local' >/dev/null 2>&1; then who='admin'; break; fi
  if cq cassandra -e 'SELECT now() FROM system.local' >/dev/null 2>&1; then who='cassandra'; break; fi
  sleep 2
done
[ -n "$who" ] || { echo "init: neither the admin role nor the default role can log in" >&2; exit 1; }
python3 -I /bootstrap/cqlclass.py render /bootstrap/10-roles.cql "$S" > /tmp/init/roles.cql
(umask 077; chmod 0600 /tmp/init/roles.cql)
cq "$who" -f /tmp/init/roles.cql
rm -f /tmp/init/roles.cql /tmp/init/default.pw
if [ "${1:-}" = --rotate ]; then
  python3 -I /bootstrap/cqlclass.py render /bootstrap/15-rotate.cql "$S" > /tmp/init/rot.cql
  cq "$who" -f /tmp/init/rot.cql; rm -f /tmp/init/rot.cql
fi
cq admin -f /bootstrap/20-drop-default.cql
agree admin
echo "init: roles and keyspaces ready"
