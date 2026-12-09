#!/bin/sh
# Apply streams/*.json and consumers/*.json. Idempotent: a second run changes nothing.
# POSIX sh; needs `nats` (natscli) on PATH and a natscli context for the ADMIN user (NATS_CONTEXT=<name> and a
# 0600 $XDG_CONFIG_HOME/nats/context/<name>.json holding url/user/password): the password is never in the environment or on argv. Run it as the ADMIN user: the service user cannot administer streams. Streams first (DLQ before anything that can fail), then consumers.
# Consumer files are named <STREAM>.<durable>.json.
# REPLICAS overrides num_replicas for every stream (production cluster: REPLICAS=3).
set -eu
dir=${NATS_CONFIG_DIR:-/nats}
for f in "$dir"/streams/*.json; do
  name=$(basename "$f" .json)
  src=$f
  if [ -n "${REPLICAS:-}" ]; then
    src=/tmp/$name.json
    sed "s/\"num_replicas\": *[0-9]*/\"num_replicas\": $REPLICAS/" "$f" > "$src"
  fi
  if nats stream info "$name" >/dev/null 2>&1; then
    nats stream edit "$name" --config "$src" --force >/dev/null
    echo "stream $name: updated"
  else
    nats stream add --config "$src" >/dev/null
    echo "stream $name: created"
  fi
done
for f in "$dir"/consumers/*.json; do
  base=$(basename "$f" .json)
  stream=${base%%.*}; durable=${base#*.}
  if nats consumer info "$stream" "$durable" >/dev/null 2>&1; then
    nats consumer edit "$stream" "$durable" --config "$f" --force >/dev/null
    echo "consumer $stream/$durable: updated"
  else
    nats consumer add "$stream" --config "$f" >/dev/null
    echo "consumer $stream/$durable: created"
  fi
done
