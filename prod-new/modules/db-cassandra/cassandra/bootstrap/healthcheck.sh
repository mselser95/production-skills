#!/bin/bash
# healthcheck.sh - the native transport is up (nodetool over authenticated JMX; the password comes from a file, never argv).
set -eu
umask 077
printf 'monitor %s\n' "$(cat /run/secrets/cassandra_jmx_monitor_password)" > /tmp/hc.pw
nodetool -u monitor -pwf /tmp/hc.pw statusbinary | grep -qx running
