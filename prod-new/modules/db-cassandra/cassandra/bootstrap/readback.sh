#!/bin/bash
# readback.sh settings|grants|roles|replication - print what the live node holds, for scripts/cassandra-live.sh to compare with conf/*.table.
set -eu
# shellcheck source=/dev/null
. /bootstrap/lib.sh
cq_prep admin
case ${1:?} in
  settings) cq admin -e 'SELECT name, value FROM system_views.settings' | awk -F'|' 'NF==2{gsub(/^ +| +$/,"",$1); gsub(/^ +| +$/,"",$2); print $1 "|" $2}';;
  grants) cq admin -e 'SELECT role, resource, permissions FROM system_auth.role_permissions' | awk -F'|' 'NF==3{gsub(/^ +| +$/,"",$1); gsub(/^ +| +$/,"",$2); gsub(/[{}'"'"' ]/,"",$3); print $1 "|" $2 "|" $3}';;
  roles) cq admin -e 'SELECT role, can_login, is_superuser FROM system_auth.roles' | awk -F'|' 'NF==3{gsub(/ /,"",$0); print}';;
  replication) cq admin -e 'SELECT keyspace_name, replication FROM system_schema.keyspaces' | grep -E "^ *(app|app_ledger) " | sed -E "s/^ *([a-z_]+) *\\|.*'datacenter1': '([0-9]+)'.*/\\1 \\2/";;
  *) exit 2;;
esac
