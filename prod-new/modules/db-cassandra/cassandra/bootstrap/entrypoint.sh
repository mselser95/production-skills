#!/bin/bash
# entrypoint.sh - starts Cassandra as uid 999 with the shipped cassandra.yaml, JMX remote AUTHENTICATED (never published; the
# JMX client is the exporter / nodetool inside the same network namespace, addressed as 127.0.0.1).
set -eu
umask 077
R=/run/cass; S=/run/secrets
# Heap guard: the compose default is bounded by the check, but CASSANDRA_HEAP at runtime is not. Refuse to start outside 256M..640M, or
# above half of the container memory limit (heap + memtables + off-heap must fit; 768M was OOM-killed under a 1536m limit).
heap_guard() {
  local h=${MAX_HEAP_SIZE:-} nh=${HEAP_NEWSIZE:-} n u lim lf
  # strict shape first (no sign, no leading zero, no prefix, no space, no suffix): the arithmetic below then cannot read octal or hex
  [[ $h =~ ^[1-9][0-9]{0,5}[MmGg]$ ]] || { echo "entrypoint: MAX_HEAP_SIZE='${h}' is not <number>M or <number>G (digits only, no leading zero); refusing to start" >&2; return 1; }
  [ -z "$nh" ] || [[ $nh =~ ^[1-9][0-9]{0,5}[MmGg]$ ]] || { echo "entrypoint: HEAP_NEWSIZE='${nh}' is not <number>M or <number>G; refusing to start" >&2; return 1; }
  n=${h%?}; u=${h#"$n"}; n=$((10#$n)) || return 1
  case $u in G|g) n=$((n * 1024)) || return 1;; esac
  if [ "$n" -lt 256 ] || [ "$n" -gt 640 ]; then echo "entrypoint: heap ${n}M is outside 256M..640M; refusing to start (the 1536m limit holds heap + memtables + off-heap)" >&2; return 1; fi
  lim=
  for lf in "${CASS_MEMLIMIT_FILE:-/sys/fs/cgroup/memory.max}" /sys/fs/cgroup/memory/memory.limit_in_bytes; do
    [ -r "$lf" ] || continue; lim=$(cat "$lf") || return 1; break
  done
  [ -n "$lim" ] && [ "$lim" != max ] || return 0   # no readable limit, or "max": the compose check bounds the heap
  [[ $lim =~ ^[0-9]{1,19}$ ]] || { echo "entrypoint: memory limit '${lim}' is neither a number nor max; refusing to start" >&2; return 1; }
  lim=$((10#$lim)) || return 1
  if [ $((n * 2 * 1048576)) -gt "$lim" ]; then echo "entrypoint: heap ${n}M exceeds half of the container memory limit ($((lim / 1048576))M); refusing to start" >&2; return 1; fi
}
heap_guard || exit 1
[ "${ENTRYPOINT_VALIDATE_ONLY:-}" != 1 ] || exit 0
listen=$(hostname -i | awk '{print $1}')
sed "s/@LISTEN@/$listen/g; s/@KEYSTORE_PASSWORD@/$(cat "$S/cassandra_keystore_password")/" /conf/cassandra.yaml > "$R/cassandra.yaml"
{ for u in monitor backup admin; do printf '%s ' "$u"; cat "$S/cassandra_jmx_${u}_password"; echo; done; } > "$R/jmxremote.password"
cp /conf/jmxremote.access "$R/jmxremote.access"
chmod 0400 "$R/jmxremote.password" "$R/jmxremote.access"
export LOCAL_JMX=no
export JVM_EXTRA_OPTS="-Dcassandra.config=file://$R/cassandra.yaml -Djava.rmi.server.hostname=127.0.0.1 -Dcom.sun.management.jmxremote.password.file=$R/jmxremote.password -Dcom.sun.management.jmxremote.access.file=$R/jmxremote.access"
exec /opt/cassandra/bin/cassandra -f
